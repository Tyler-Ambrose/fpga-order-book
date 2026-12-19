`timescale 1ns / 1ps
module tb_quote_engine;
    logic [31:0] best_bid_price;
    logic [31:0] best_ask_price;
    logic [31:0] mid_price;
    logic [31:0] bid_quote_price;
    logic [31:0] ask_quote_price;
    logic        quote_valid;

    localparam int SPREAD = 10;

    quote_engine #(.SPREAD_CENTS(SPREAD)) dut (
        .best_bid_price(best_bid_price),
        .best_ask_price(best_ask_price),
        .mid_price(mid_price),
        .bid_quote_price(bid_quote_price),
        .ask_quote_price(ask_quote_price),
        .quote_valid(quote_valid)
    );

    int pass_cnt = 0, fail_cnt = 0;

    task check(string test_name, logic [31:0] actual, logic [31:0] expected);
        if (actual !== expected) begin
            $display("FAIL: %s - expected %0d, got %0d", test_name, expected, actual);
            fail_cnt++;
        end else begin
            $display("PASS: %s", test_name);
            pass_cnt++;
        end
    endtask

    // quote_engine is purely combinational: apply inputs, let them settle, check.
    task apply(input logic [31:0] bid, input logic [31:0] ask);
        best_bid_price = bid;
        best_ask_price = ask;
        #1;
    endtask

    initial begin
        // 1. Both sides present, even sum
        apply(22000, 22100);
        check("two-sided: quote_valid", quote_valid, 1'b1);
        check("two-sided: mid", mid_price, 22050);
        check("two-sided: bid quote", bid_quote_price, 22050 - SPREAD);
        check("two-sided: ask quote", ask_quote_price, 22050 + SPREAD);

        // 2. Odd sum: mid rounds down (truncating shift)
        apply(22000, 22001);
        check("odd sum: mid truncates", mid_price, 22000);
        check("odd sum: bid quote", bid_quote_price, 22000 - SPREAD);
        check("odd sum: ask quote", ask_quote_price, 22000 + SPREAD);

        // 3. No bid (sentinel 0)
        apply(32'h0, 22100);
        check("no bid: quote_valid", quote_valid, 1'b0);
        check("no bid: mid zeroed", mid_price, 0);
        check("no bid: bid quote zeroed", bid_quote_price, 0);
        check("no bid: ask quote zeroed", ask_quote_price, 0);

        // 4. No ask (sentinel all ones)
        apply(22000, 32'hFFFFFFFF);
        check("no ask: quote_valid", quote_valid, 1'b0);
        check("no ask: mid zeroed", mid_price, 0);

        // 5. Empty book
        apply(32'h0, 32'hFFFFFFFF);
        check("empty book: quote_valid", quote_valid, 1'b0);

        // 6. Top of the supported price range ($289.99) - no overflow in the sum
        apply(28998, 28999);
        check("range top: quote_valid", quote_valid, 1'b1);
        check("range top: mid", mid_price, 28998);

        // 7. Recovers after a side reappears
        apply(18000, 18020);
        check("recover: quote_valid", quote_valid, 1'b1);
        check("recover: mid", mid_price, 18010);
        check("recover: bid quote", bid_quote_price, 18010 - SPREAD);
        check("recover: ask quote", ask_quote_price, 18010 + SPREAD);

        $display("RESULT: %0d passed, %0d failed", pass_cnt, fail_cnt);
        $finish;
    end
endmodule
