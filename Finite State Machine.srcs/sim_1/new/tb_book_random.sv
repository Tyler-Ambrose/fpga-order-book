`timescale 1ns / 1ps
// Drives order_book_fsm with a recorded order stream and writes its results,
// for comparison against the Python reference (bench/compare.py), and records
// the cycles each order takes (new_order accepted -> order_done).
//
//   +ORDERS=<orders_N.hex>  +RESULTS=<fpga_N.txt>  (defaults: orders.hex / fpga.txt in the run directory)
//   Result line: "status best_bid best_ask rejected cycles" (hex, cycles decimal)
module tb_book_random;
    logic clk = 0, rst_n = 0;
    logic new_order = 0;
    logic [31:0] price = 0, quant = 0;
    logic side = 0;
    logic [1:0] order_type = 0;
    logic [1:0] status_output;
    logic [31:0] best_bid_price, best_ask_price;
    logic ready, order_done, order_rejected;

    order_book_fsm dut (.*);

    always #5 clk = ~clk;   // cycle counts are clock-independent

    initial begin
        string ofile, rfile;
        int fo, fr, n, cycles, s, t;
        logic [31:0] p, q;
        if (!$value$plusargs("ORDERS=%s", ofile))  ofile = "orders.hex";   // default: run directory
        if (!$value$plusargs("RESULTS=%s", rfile)) rfile = "fpga.txt";
        fo = $fopen(ofile, "r");
        fr = $fopen(rfile, "w");
        if (fo == 0 || fr == 0) $fatal(1, "cannot open files");

        repeat (3) @(negedge clk);
        rst_n = 1;
        repeat (2) @(negedge clk);

        n = 0;
        while ($fscanf(fo, "%h %h %h %h\n", s, t, p, q) == 4) begin
            side = s[0]; order_type = t[1:0]; price = p; quant = q;
            new_order = 1;
            @(negedge clk);           // captured on the rising edge in between
            new_order = 0;
            cycles = 1;
            while (!order_done) begin
                @(negedge clk);
                cycles++;
                if (cycles > 100000) $fatal(1, "order %0d never finished", n);
            end
            $fwrite(fr, "%h %h %h %h %0d\n", status_output, best_bid_price, best_ask_price, order_rejected, cycles);
            n++;
            @(negedge clk);
        end
        $fclose(fo); $fclose(fr);
        $display("DONE: %0d orders", n);
        $finish;
    end
endmodule
