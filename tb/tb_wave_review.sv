`timescale 1ns/1ps
`default_nettype none

// SV-class scoreboard classes, in tb/SV_based (the interfaces are in fifo_if.sv)
`include "transaction.sv"
`include "monitor.sv"
`include "scoreboard.sv"

// Waveform-review testbench: one short run with both injected bugs turned on,
// so the log and wave_review.fsdb show
//   Part 1 (FIFO):        DPI checker and SV scoreboard mismatches (a dropped write)
//   Part 2 (interleaver): assertion A7 failing (a dropped rd_valid)
// It takes no plusargs (+LOG=<n> still works) and is expected to FAIL.
module tb_wave_review;

    localparam WIDTH = 8;
    localparam DEPTH = 16;

    reg wr_clk = 0, rd_clk = 0;
    reg rst_n = 0;

    integer part = 0;                       // 1 or 2 while that part runs; a waveform marker

    always #5.0 wr_clk = ~wr_clk;           // 10 ns write clock
    always #8.5 rd_clk = ~rd_clk;           // 17 ns read clock

    // ---------------- Part 1: asynchronous FIFO with both checkers ----------------

    fifo_wr_if wr_if_inst(wr_clk, rst_n);
    fifo_rd_if rd_if_inst(rd_clk, rst_n);

    async_fifo_top #(
        .WIDTH(WIDTH),
        .DEPTH(DEPTH)
    ) u_fifo (
        .wr_clk(wr_clk),
        .rd_clk(rd_clk),
        .rst_n(rst_n),
        .wr_en(wr_if_inst.wr_en),
        .wr_data(wr_if_inst.wr_data),
        .full(wr_if_inst.full),
        .almost_full(wr_if_inst.almost_full),
        .rd_en(rd_if_inst.rd_en),
        .rd_data(rd_if_inst.rd_data),
        .empty(rd_if_inst.empty),
        .almost_empty(rd_if_inst.almost_empty)
    );

    // DPI-C checker (tb/DPI_based): signals to watch are exp_full, exp_empty, rd_expect, errors
    fifo_checker #(
        .WIDTH(WIDTH),
        .DEPTH(DEPTH)
    ) u_checker (
        .wr_clk(wr_clk),
        .rd_clk(rd_clk),
        .rst_n(rst_n),
        .wr_en(wr_if_inst.wr_en),
        .wr_data(wr_if_inst.wr_data),
        .full(wr_if_inst.full),
        .rd_en(rd_if_inst.rd_en),
        .rd_data(rd_if_inst.rd_data),
        .empty(rd_if_inst.empty)
    );

    // SV-class scoreboard (tb/SV_based)
    mailbox #(transaction) txn_mail;
    monitor mon;
    scoreboard sb;

    initial begin
        mon = new(wr_if_inst, rd_if_inst);
        sb = new(DEPTH);
        txn_mail = new();
        mon.txn_mail = txn_mail;
        sb.txn_mail = txn_mail;
        fork
            mon.run();
            sb.run();
        join
    end

    final if (sb != null) sb.report();

    // ---------------- Part 2: even/odd interleaver with the assertions ----------------

    reg              il_wr_en   = 0;
    reg              il_rd_en   = 0;
    reg  [WIDTH-1:0] il_wr_data = 0;
    wire [WIDTH-1:0] il_rd_data;
    wire             il_rd_valid;

    even_odd_interleaver_top #(
        .WIDTH(WIDTH)
    ) u_intl (
        .wr_clk(wr_clk),
        .rd_clk(rd_clk),
        .rst_n(rst_n),
        .wr_en(il_wr_en),
        .rd_en(il_rd_en),
        .wr_data(il_wr_data),
        .rd_data(il_rd_data),
        .rd_valid(il_rd_valid)
    );

    even_odd_sva_if sva_if_inst (
        .wr_clk          (wr_clk),
        .rd_clk          (rd_clk),
        .rst_n_wr        (u_intl.rst_n_wr),
        .rst_n_rd        (u_intl.rst_n_rd),
        .wr_en           (il_wr_en),
        .wr_data_lsb     (il_wr_data[0]),
        .even_wr_en      (u_intl.even_if.wr_en),
        .odd_wr_en       (u_intl.odd_if.wr_en),
        .rd_en           (il_rd_en),
        .even_empty      (u_intl.even_if.empty),
        .odd_empty       (u_intl.odd_if.empty),
        .even_rd_en      (u_intl.even_if.rd_en),
        .odd_rd_en       (u_intl.odd_if.rd_en),
        .issue_read      (u_intl.issue_read),
        .next_is_even    (u_intl.next_is_even),
        .pending         (u_intl.pending),
        .pending_is_even (u_intl.pending_is_even),
        .rd_data         (il_rd_data),
        .rd_valid        (il_rd_valid)
    );

    // ---------------- Stimulus ----------------

    // Wait for pointers to cross both clock domains
    task settle;
        fork
            repeat (4) @(posedge wr_clk);
            repeat (4) @(posedge rd_clk);
        join
    endtask

    initial begin : main
        integer i;

        $fsdbDumpfile("wave_review.fsdb");
        $fsdbDumpvars(0, tb_wave_review);
        $fsdbDumpSVA;

        wr_if_inst.wr_en   = 0;
        wr_if_inst.wr_data = 0;
        rd_if_inst.rd_en   = 0;

        // Reset both DUTs
        repeat (4) @(posedge wr_clk);
        repeat (4) @(posedge rd_clk);
        @(negedge wr_clk);
        rst_n = 1;
        settle;

        // Part 1: write A0..A5 with the FIFO bug on. The 5th write (A4) is dropped,
        // so reads 1-4 match, read 5 returns A5 instead of A4, and the FIFO goes
        // empty one word before the models do.
        part = 1;
        u_fifo.inject_bug = 1;
        $display("=== Part 1: FIFO, injected bug drops the 5th write (0xA4) ===");

        for (i = 0; i < 6; i = i + 1) begin
            @(negedge wr_clk);
            wr_if_inst.wr_data = 8'hA0 + i;
            wr_if_inst.wr_en   = 1;
        end
        @(negedge wr_clk);
        wr_if_inst.wr_en = 0;
        settle;

        @(negedge rd_clk);
        rd_if_inst.rd_en = 1;
        repeat (6) @(negedge rd_clk);
        rd_if_inst.rd_en = 0;
        repeat (8) @(posedge rd_clk);       // long enough for the empty-flag mismatch to be reported

        u_fifo.inject_bug = 0;

        // Part 2: write 1..42 and read continuously with the SVA bug on.
        // rd_valid is dropped for the 40th accepted read, so A7 fails once.
        part = 2;
        u_intl.inject_sva_bug = 1;
        $display("=== Part 2: interleaver, injected bug drops rd_valid for the 40th read ===");

        fork
            begin
                for (i = 1; i <= 42; i = i + 1) begin
                    @(negedge wr_clk);
                    il_wr_data = i;
                    il_wr_en   = 1;
                end
                @(negedge wr_clk);
                il_wr_en = 0;
            end
            begin
                @(negedge rd_clk);
                il_rd_en = 1;
                repeat (48) @(negedge rd_clk);
                il_rd_en = 0;
            end
        join
        repeat (4) @(posedge rd_clk);

        part = 0;
        $display("=== Review run complete: the errors above are expected ===");
        $finish;
    end

endmodule

`default_nettype wire
