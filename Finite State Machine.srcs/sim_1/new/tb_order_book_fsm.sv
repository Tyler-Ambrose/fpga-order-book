`timescale 1ns / 1ps

module tb_order_book_fsm;

    logic clk;
    logic rst_n;
    logic new_order;
    logic [31:0] price;
    logic [31:0] quant;
    logic side;
    logic [1:0] order_type;
    logic [1:0] status_output;
    logic [31:0] best_bid_price;
    logic [31:0] best_ask_price;
    logic ready, order_done, order_rejected;


    order_book_fsm dut (
        .clk(clk),
        .rst_n(rst_n),
        .new_order(new_order),
        .price(price),
        .quant(quant),
        .side(side),
        .order_type(order_type),
        .status_output(status_output),
        .best_bid_price(best_bid_price),
        .best_ask_price(best_ask_price),
        .ready(ready),
        .order_done(order_done),
        .order_rejected(order_rejected)
    );

    initial clk = 0;
    always #5 clk = ~clk;

    // simple pass/fail helper - call this for every check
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

    // Wait until the book reports the order finished (order_done), with a timeout.
    int done_timeouts = 0;
    int rej_cnt = 0;
    always @(posedge clk) if (order_rejected) rej_cnt++;

    task send(input int p, input int q, input logic s, input logic [1:0] t);
        price = p; quant = q; side = s; order_type = t;
        new_order = 1; #10; new_order = 0;
        wait_done();
    endtask

    task wait_done();
        // sample on the falling edge (no race with the registered pulse) and
        // return mid-cycle so the next new_order pulse is cleanly captured
        int i;
        for (i = 0; i < 500; i++) begin
            @(negedge clk);
            if (order_done) break;
        end
        if (i == 500) begin done_timeouts++; $display("FAIL: order_done timeout at %0t", $time); end
        @(negedge clk);
    endtask
    initial begin
        // 1. reset sequence
        rst_n = 0;
        new_order = 0;
        price = 0;
        quant = 0;
        side = 0;
        order_type = 0;
        #20;
        rst_n = 1;
        #10;

        // 2. NEW BID $220.00 x100
        price = 22000;
        quant = 100;
        side = 0;
        order_type = 2'b00;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();

        // 3. NEW ASK $221.00 x50
        price = 22100;
        quant = 50;
        side = 1;
        order_type = 2'b00;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();


        // 4. exact-match crossing BID $221.00 x50
        price = 22100;
        quant = 50;
        side = 0;
        order_type = 2'b00;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();

        // ---- checks for exact-match test ----
        check("exact match: ask book emptied", dut.ask_book[4100], 0);
        check("exact match: best_ask invalidated", dut.best_ask_price, 32'hFFFFFFFF);
        check("exact match: best_bid unchanged", dut.best_bid_price, 22000);
        check("exact match: status = fully filled", dut.status_output, 2'b10);



        // 5. PARTIAL FILL TEST - case A: incoming order bigger than resting
        // Rebuild a resting ASK at $221.00, then send a BID bigger than it.
        price = 22100;
        quant = 100;
        side = 1; // ASK
        order_type = 2'b00;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();

        price = 22100;
        quant = 110;
        side = 0; // BID
        order_type = 2'b00;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();

        // ---- checks for partial fill test ----
        check("partial fill A: ask book emptied", dut.ask_book[4100], 0);
        check("partial fill A: leftover rests on bid book", dut.bid_book[4100], 10);
        check("partial fill A: best_bid updated to new price", dut.best_bid_price, 22100);
        check("partial fill A: best_ask invalidated", dut.best_ask_price, 32'hFFFFFFFF);
        check("partial fill A: status = partially filled", dut.status_output, 2'b01);

        //6. PARTIAL FILL TEST - case B: incoming order smaller than resting
        // Rebuild a resting BID at $220.00, then send an ASK smaller than it.
        price = 22200;
        quant = 100;
        side = 0; // BID
        order_type = 2'b00;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();

        price = 22200;
        quant = 50;
        side = 1; // ASK
        order_type = 2'b00;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();

        // ---- checks for partial fill test ----
        check("partial fill B: bid book decremented", dut.bid_book[4200], 50);
        check("partial fill B: best_bid unchanged", dut.best_bid_price, 22200);
        check("partial fill B: best_ask still invalid", dut.best_ask_price, 32'hFFFFFFFF);



        // 7. CANCEL TEST - case A: cancel less than resting
        price = 22000; // resting bid still has 100 shares here
        quant = 50;
        side = 0;
        order_type = 2'b01; // CANCEL
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();

        check("cancel partial: bid book decremented", dut.bid_book[4000], 50);
        check("cancel partial: best_bid untouched", dut.best_bid_price, 22200);
        check("cancel partial: status = cancel processed", dut.status_output, 2'b11);


        // 8. CANCEL TEST - case B: cancel more than or equal to resting
        price = 22000;
        quant = 60;
        side = 0;
        order_type = 2'b01;
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();
        check("cancel overshoot: bid book clamped to zero", dut.bid_book[4000], 0);


        // 9. Untouched-order test
        price = 22300;
        quant = 100;
        side = 0;
        order_type = 2'b00; // NEW
        new_order = 1;
        #10;
        new_order = 0;
        wait_done();
        check("untouched order: bid book updated", dut.bid_book[4300], 100);
        check("untouched order: status = resting untouched", dut.status_output, 2'b00);

        

                // 10. PRICE-IMPROVING CROSS: resting ASK 22500, incoming BID 22600 (above it)
        price = 22500; quant = 50; side = 1; order_type = 2'b00;
        new_order = 1; #10; new_order = 0; wait_done();

        price = 22600; quant = 50; side = 0; order_type = 2'b00;
        new_order = 1; #10; new_order = 0; wait_done();

        check("improving cross: resting ask consumed", dut.ask_book[4500], 0);
        check("improving cross: nothing rested at incoming price", dut.bid_book[4600], 0);
        check("improving cross: best_ask invalidated", dut.best_ask_price, 32'hFFFFFFFF);
        check("improving cross: best_bid unchanged", dut.best_bid_price, 22300);
        check("improving cross: status = fully filled", dut.status_output, 2'b10);

        // 11. CANCEL OF THE BEST LEVEL (best_bid is 22300 x100 from test 9)
        price = 22300; quant = 40; side = 0; order_type = 2'b01;   // partial cancel
        new_order = 1; #10; new_order = 0; wait_done();
        check("cancel best partial: level decremented", dut.bid_book[4300], 60);
        check("cancel best partial: best_bid still valid", dut.best_bid_price, 22300);

        price = 22300; quant = 60; side = 0; order_type = 2'b01;   // empties the level
        new_order = 1; #10; new_order = 0; wait_done();
        check("cancel best empty: level cleared", dut.bid_book[4300], 0);
        check("cancel best empty: best_bid falls back to next level (222.00 x50)", dut.best_bid_price, 22200);

        // 12. EXEC must be a no-op even when it would cross
        price = 22700; quant = 30; side = 1; order_type = 2'b00;   // rest ASK 22700x30
        new_order = 1; #10; new_order = 0; wait_done();
        price = 22800; quant = 30; side = 0; order_type = 2'b10;   // EXEC BID above it
        new_order = 1; #10; new_order = 0; wait_done();
        check("exec no-op: resting ask untouched", dut.ask_book[4700], 30);
        check("exec no-op: best_ask unchanged", dut.best_ask_price, 22700);
        check("exec no-op: nothing rested at exec price", dut.bid_book[4800], 0);

        // Book now: bids 22100x10, 22200x50 (best 22200); asks 22700x30 (best 22700)

        // 13. MULTI-LEVEL SWEEP across occupancy words (4700, 4710 in word 73; 4800 in word 75)
        send(22710, 20, 1, 2'b00);   // ASK 227.10 x20
        send(22800, 40, 1, 2'b00);   // ASK 228.00 x40
        send(22800, 70, 0, 2'b00);   // BID 228.00 x70: takes 30 + 20 + 20 of 40
        check("sweep: 227.00 level consumed", dut.ask_book[4700], 0);
        check("sweep: 227.10 level consumed", dut.ask_book[4710], 0);
        check("sweep: 228.00 level partly left", dut.ask_book[4800], 20);
        check("sweep: best_ask moved to 228.00", dut.best_ask_price, 22800);
        check("sweep: status = fully filled", dut.status_output, 2'b10);
        check("sweep: nothing rested on bid side", dut.bid_book[4800], 0);
        check("sweep: best_bid unchanged", dut.best_bid_price, 22200);

        // 14. Sweep the whole ask side, remainder rests and becomes best bid
        send(22900, 50, 0, 2'b00);   // BID 229.00 x50: takes the 20 left, 30 rest
        check("sweep+rest: ask side empty", dut.best_ask_price, 32'hFFFFFFFF);
        check("sweep+rest: remainder rests", dut.bid_book[4900], 30);
        check("sweep+rest: best_bid = 229.00", dut.best_bid_price, 22900);
        check("sweep+rest: status = partially filled", dut.status_output, 2'b01);

        // 15. Fill empties the best bid: next best found 11 words away (4900 -> 4200)
        send(22900, 30, 1, 2'b00);   // ASK 229.00 x30
        check("next-level after fill: bid level consumed", dut.bid_book[4900], 0);
        check("next-level after fill: best_bid back to 222.00", dut.best_bid_price, 22200);
        check("next-level after fill: status = fully filled", dut.status_output, 2'b10);

        // 16. Cancel the best ask: next level at the very top of the book (index 10999)
        send(25000, 5, 1, 2'b00);    // ASK 250.00 x5
        send(28999, 7, 1, 2'b00);    // ASK 289.99 x7 (last level)
        check("top level: best_ask = 250.00", dut.best_ask_price, 25000);
        send(25000, 5, 1, 2'b01);    // CANCEL ASK 250.00 x5
        check("cancel best ask: best_ask = 289.99", dut.best_ask_price, 28999);
        check("cancel best ask: status = cancel processed", dut.status_output, 2'b11);

        // 17. Out-of-range prices are rejected without touching the book
        rej_cnt = 0;
        send(17999, 10, 0, 2'b00);   // below $180.00
        send(29000, 10, 1, 2'b00);   // above $289.99
        check("reject: two order_rejected pulses", rej_cnt, 2);
        check("reject: best_bid unchanged", dut.best_bid_price, 22200);
        check("reject: best_ask unchanged", dut.best_ask_price, 28999);
        check("reject: status unchanged", dut.status_output, 2'b11);

        // 18. Bottom of the book (index 0) and emptying the bid side completely
        send(18000, 3, 0, 2'b00);    // BID 180.00 x3
        send(22200, 50, 0, 2'b01);   // CANCEL 222.00 x50 -> best 221.00
        check("bottom: best_bid = 221.00", dut.best_bid_price, 22100);
        send(22100, 10, 0, 2'b01);   // CANCEL 221.00 x10 -> best 180.00 (64+ words down)
        check("bottom: best_bid = 180.00", dut.best_bid_price, 18000);
        send(18000, 3, 1, 2'b00);    // ASK 180.00 x3 consumes the last bid
        check("bottom: bid side empty", dut.best_bid_price, 0);
        check("bottom: level 0 consumed", dut.bid_book[0], 0);
        check("bottom: status = fully filled", dut.status_output, 2'b10);
        check("no order_done timeouts", done_timeouts, 0);

        $display("RESULT: %0d passed, %0d failed", pass_cnt, fail_cnt);
        $display("Current State = %s", dut.current_state.name);
        $finish;
    end

endmodule