`timescale 1ns / 1ps
module tb_requote_trigger;
    logic        clk;
    logic        rst;
    logic [31:0] best_bid_price;
    logic [31:0] best_ask_price;
    logic        requote;

    requote_trigger dut (
        .clk(clk),
        .rst(rst),
        .best_bid_price(best_bid_price),
        .best_ask_price(best_ask_price),
        .requote(requote)
    );

    initial clk = 0;
    always #5 clk = ~clk;

    int pass_cnt = 0, fail_cnt = 0;
    int requote_count;

    always @(posedge clk) if (requote) requote_count <= requote_count + 1;

    task check(string test_name, logic [31:0] actual, logic [31:0] expected);
        if (actual !== expected) begin
            $display("FAIL: %s - expected %0d, got %0d", test_name, expected, actual);
            fail_cnt++;
        end else begin
            $display("PASS: %s", test_name);
            pass_cnt++;
        end
    endtask

    // Drive new top-of-book values, then give the trigger time to react.
    task set_book(input logic [31:0] bid, input logic [31:0] ask);
        best_bid_price <= bid;
        best_ask_price <= ask;
        repeat (4) @(posedge clk);
    endtask

    initial begin
        rst = 1;
        best_bid_price = 32'h0;          // empty-book sentinels, matching order_book_fsm reset
        best_ask_price = 32'hFFFFFFFF;
        repeat (2) @(posedge clk);
        rst <= 0;
        requote_count = 0;
        repeat (4) @(posedge clk);

        // 1. No change from reset values -> no requote
        check("idle after reset: no requote", requote_count, 0);

        // 2. Bid changes -> exactly one pulse
        requote_count = 0;
        set_book(22000, 32'hFFFFFFFF);
        check("bid change: one requote pulse", requote_count, 1);

        // 3. Ask changes -> exactly one pulse
        requote_count = 0;
        set_book(22000, 22100);
        check("ask change: one requote pulse", requote_count, 1);

        // 4. Both change on the same cycle -> still one pulse
        requote_count = 0;
        set_book(22050, 22080);
        check("both change: one requote pulse", requote_count, 1);

        // 5. Held steady -> no pulses
        requote_count = 0;
        repeat (10) @(posedge clk);
        check("steady book: no requote", requote_count, 0);

        // 6. Two changes on consecutive cycles -> two pulses
        requote_count = 0;
        best_bid_price <= 22060;
        @(posedge clk);
        best_bid_price <= 22070;
        repeat (4) @(posedge clk);
        check("back-to-back changes: two requote pulses", requote_count, 2);

        // 7. Reset clears history and output
        rst <= 1;
        @(posedge clk);
        #1;
        check("reset: requote low", requote, 1'b0);
        rst <= 0;

        $display("RESULT: %0d passed, %0d failed", pass_cnt, fail_cnt);
        $finish;
    end
endmodule
