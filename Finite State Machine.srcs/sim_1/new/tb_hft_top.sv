`timescale 1ns / 1ps
// End-to-end test: real Ethernet/IPv4/UDP frames, driven nibble-by-nibble over
// MII, through the whole pipeline to the order book and quote outputs.
module tb_hft_top;

    logic        clk;
    logic        rst;
    logic        RX_DV;
    logic [3:0]  RXD;
    logic        RX_ER;

    logic [31:0] best_bid_price, best_ask_price;
    logic [1:0]  status_output;
    logic [31:0] mid_price, bid_quote_price, ask_quote_price;
    logic        quote_valid, requote, new_order, frame_error;
    logic        order_done, order_rejected, order_dropped;
    int          dropped_count = 0;
    always @(posedge clk) if (order_dropped) dropped_count++;

    localparam int SPREAD = 10;

    hft_top #(.SPREAD_CENTS(SPREAD)) dut (
        .clk             (clk),
        .rst             (rst),
        .RX_DV           (RX_DV),
        .RXD             (RXD),
        .RX_ER           (RX_ER),
        .best_bid_price  (best_bid_price),
        .best_ask_price  (best_ask_price),
        .status_output   (status_output),
        .mid_price       (mid_price),
        .bid_quote_price (bid_quote_price),
        .ask_quote_price (ask_quote_price),
        .quote_valid     (quote_valid),
        .requote         (requote),
        .new_order       (new_order),
        .frame_error     (frame_error),
        .order_done      (order_done),
        .order_rejected  (order_rejected),
        .order_dropped   (order_dropped)
    );

    initial clk = 0;
    always #20 clk = ~clk;   // 25 MHz MII RX_CLK

    // ---------------- scoreboard ----------------
    int pass_cnt = 0, fail_cnt = 0;
    int new_order_count, requote_count, frame_error_count;

    always @(posedge clk) begin
        if (new_order)   new_order_count   <= new_order_count + 1;
        if (requote)     requote_count     <= requote_count + 1;
        if (frame_error) frame_error_count <= frame_error_count + 1;
    end

    // Latency: last nibble of the frame on MII (RX_DV falling) -> order_done
    int lat_cycles = -1;
    logic dv_prev = 0;
    always @(posedge clk) begin
        if (dv_prev && !RX_DV) lat_cycles = 1;          // first edge with RX_DV low
        else if (lat_cycles > 0) lat_cycles++;
        if (order_done && lat_cycles > 0) begin
            $display("LATENCY: %0d RX_CLK cycles from end of frame to order_done (status %0d)", lat_cycles, status_output);
            lat_cycles = -1;
        end
        dv_prev = RX_DV;
    end

    task reset_monitor();
        new_order_count = 0; requote_count = 0; frame_error_count = 0;
    endtask

    task check(string test_name, logic [31:0] actual, logic [31:0] expected);
        if (actual !== expected) begin
            $display("FAIL: %s - expected %0d, got %0d", test_name, expected, actual);
            fail_cnt++;
        end else begin
            $display("PASS: %s", test_name);
            pass_cnt++;
        end
    endtask

    // ---------------- frame builder ----------------
    function automatic logic [31:0] crc32_next(input logic [31:0] crc_in, input logic [7:0] data);
        logic [31:0] c;
        c = crc_in ^ {24'h00, data};
        for (int j = 0; j < 8; j++) c = c[0] ? ((c >> 1) ^ 32'hEDB88320) : (c >> 1);
        return c;
    endfunction

    byte unsigned frame[$];

    // Build dst/src MAC, EtherType, 20-byte IPv4 header, 8-byte UDP header, the
    // 10-byte order payload, pad to 60 bytes, then append the FCS (LSB first).
    task automatic build_order_frame(input logic side, input logic [1:0] otype,
                                     input logic [31:0] px, input logic [31:0] qty,
                                     input logic [7:0] ip_proto = 8'h11,
                                     input logic corrupt_fcs = 1'b0,
                                     input logic [15:0] dst_port = 16'd12346);
        logic [31:0] crc;
        frame.delete();
        repeat (6) frame.push_back(8'hFF);                         // dst MAC
        frame.push_back(8'h02); repeat (5) frame.push_back(8'h11); // src MAC
        frame.push_back(8'h08); frame.push_back(8'h00);            // EtherType IPv4
        // IPv4 header (IHL=5): ver/ihl, tos, total_len(38), id, flags/frag, ttl, proto, csum, src, dst
        frame.push_back(8'h45); frame.push_back(8'h00);
        frame.push_back(8'h00); frame.push_back(8'd38);
        frame.push_back(8'h00); frame.push_back(8'h01);
        frame.push_back(8'h40); frame.push_back(8'h00);
        frame.push_back(8'h40); frame.push_back(ip_proto);
        frame.push_back(8'h00); frame.push_back(8'h00);
        frame.push_back(8'd10); frame.push_back(8'd0); frame.push_back(8'd0); frame.push_back(8'd1);
        frame.push_back(8'd10); frame.push_back(8'd0); frame.push_back(8'd0); frame.push_back(8'd2);
        // UDP header: src port, dst port, length(18), checksum(0)
        frame.push_back(8'h30); frame.push_back(8'h39);
        frame.push_back(dst_port[15:8]); frame.push_back(dst_port[7:0]);
        frame.push_back(8'h00); frame.push_back(8'd18);
        frame.push_back(8'h00); frame.push_back(8'h00);
        // order payload
        frame.push_back({7'd0, side});
        frame.push_back({6'd0, otype});
        for (int i = 3; i >= 0; i--) frame.push_back(px[i*8 +: 8]);
        for (int i = 3; i >= 0; i--) frame.push_back(qty[i*8 +: 8]);
        // pad to the 60-byte Ethernet minimum (excluding FCS)
        while (frame.size() < 60) frame.push_back(8'h00);
        // FCS
        crc = 32'hFFFFFFFF;
        foreach (frame[i]) crc = crc32_next(crc, frame[i]);
        crc = ~crc;
        if (corrupt_fcs) crc ^= 32'h1;
        for (int i = 0; i < 4; i++) frame.push_back(crc[i*8 +: 8]);
    endtask

    task automatic send_mii_byte(input logic [7:0] data);
        RXD <= data[3:0]; @(posedge clk);
        RXD <= data[7:4]; @(posedge clk);
    endtask

    // Preamble + SFD + frame, then the 12-byte inter-frame gap.
    task automatic send_frame();
        RX_DV <= 1'b1;
        repeat (7) send_mii_byte(8'h55);
        send_mii_byte(8'hD5);
        foreach (frame[i]) send_mii_byte(frame[i]);
        RX_DV <= 1'b0;
        RXD   <= 4'h0;
        repeat (24) @(posedge clk);
    endtask

    task automatic send_order(input logic side, input logic [1:0] otype,
                              input logic [31:0] px, input logic [31:0] qty);
        build_order_frame(side, otype, px, qty);
        send_frame();
    endtask

    // ---------------- stimulus ----------------
    localparam logic BID = 1'b0, ASK = 1'b1;
    localparam logic [1:0] NEW = 2'b00, CANCEL = 2'b01;

    initial begin
        rst = 1; RX_DV = 0; RXD = 0; RX_ER = 0;
        repeat (4) @(posedge clk);
        rst <= 0;
        repeat (4) @(posedge clk);
        reset_monitor();

        check("reset: no quote on empty book", quote_valid, 1'b0);

        // 1. One-sided book: resting BID $220.00 x100 -> no quote yet
        reset_monitor();
        send_order(BID, NEW, 22000, 100);
        check("bid rests: one order accepted", new_order_count, 1);
        check("bid rests: best_bid", best_bid_price, 22000);
        check("bid rests: best_ask empty", best_ask_price, 32'hFFFFFFFF);
        check("bid rests: status = resting", status_output, 2'b00);
        check("bid rests: quote_valid low (one-sided)", quote_valid, 1'b0);
        check("bid rests: requote fired", requote_count, 1);

        // 2. Two-sided book: ASK $221.00 x50 -> quotes around mid $220.50
        reset_monitor();
        send_order(ASK, NEW, 22100, 50);
        check("two-sided: best_ask", best_ask_price, 22100);
        check("two-sided: quote_valid", quote_valid, 1'b1);
        check("two-sided: mid", mid_price, 22050);
        check("two-sided: bid quote", bid_quote_price, 22050 - SPREAD);
        check("two-sided: ask quote", ask_quote_price, 22050 + SPREAD);
        check("two-sided: requote fired", requote_count, 1);

        // 3. Corrupted FCS: frame is dropped, book unchanged
        reset_monitor();
        build_order_frame(ASK, NEW, 21000, 10, 8'h11, 1'b1);
        send_frame();
        check("bad FCS: no order accepted", new_order_count, 0);
        check("bad FCS: best_ask unchanged", best_ask_price, 22100);
        check("bad FCS: no requote", requote_count, 0);

        // 4. Non-UDP (TCP) frame: parser flags it, nothing reaches the book
        reset_monitor();
        build_order_frame(ASK, NEW, 21000, 10, 8'h06);
        send_frame();
        check("TCP frame: frame_error", frame_error_count, 1);
        check("TCP frame: no order accepted", new_order_count, 0);
        check("TCP frame: best_ask unchanged", best_ask_price, 22100);

        // 4b. UDP to another port (mDNS 5353): host chatter is ignored, no error
        reset_monitor();
        build_order_frame(ASK, NEW, 21000, 10, 8'h11, 1'b0, 16'd5353);
        send_frame();
        check("wrong port: no order accepted", new_order_count, 0);
        check("wrong port: no frame_error", frame_error_count, 0);
        check("wrong port: best_ask unchanged", best_ask_price, 22100);

        // 5. RX_ER mid-frame aborts the frame
        reset_monitor();
        build_order_frame(ASK, NEW, 21000, 10);
        RX_DV <= 1'b1;
        repeat (7) send_mii_byte(8'h55);
        send_mii_byte(8'hD5);
        for (int i = 0; i < 20; i++) send_mii_byte(frame[i]);
        RX_ER <= 1'b1; @(posedge clk); RX_ER <= 1'b0;
        RX_DV <= 1'b0;
        repeat (24) @(posedge clk);
        check("RX_ER abort: no order accepted", new_order_count, 0);
        check("RX_ER abort: best_ask unchanged", best_ask_price, 22100);

        // 6. Crossing BID $221.00 x50 fully fills the resting ask
        reset_monitor();
        send_order(BID, NEW, 22100, 50);
        check("cross: order accepted", new_order_count, 1);
        check("cross: status = fully filled", status_output, 2'b10);
        check("cross: best_ask consumed", best_ask_price, 32'hFFFFFFFF);
        check("cross: best_bid unchanged", best_bid_price, 22000);
        check("cross: quote pulled", quote_valid, 1'b0);
        check("cross: ask level emptied", dut.u_order_book.ask_book[4100], 0);

        // 7. Cancel the whole resting bid
        reset_monitor();
        send_order(BID, CANCEL, 22000, 100);
        check("cancel: status = cancel processed", status_output, 2'b11);
        check("cancel: best_bid invalidated", best_bid_price, 0);
        check("cancel: bid level emptied", dut.u_order_book.bid_book[4000], 0);

        // 8. Back-to-back frames at minimum inter-frame gap
        reset_monitor();
        send_order(ASK, NEW, 22500, 10);
        send_order(BID, NEW, 22400, 10);
        check("back-to-back: both orders accepted", new_order_count, 2);
        check("back-to-back: best_bid", best_bid_price, 22400);
        check("back-to-back: best_ask", best_ask_price, 22500);
        check("back-to-back: mid", mid_price, 22450);
        check("back-to-back: quote_valid", quote_valid, 1'b1);

        // 9. Multi-level sweep through the full pipeline, frames back-to-back
        reset_monitor();
        send_order(ASK, NEW, 22510, 5);
        send_order(ASK, NEW, 22520, 5);
        send_order(BID, NEW, 22520, 20);    // takes 10 @225.00, 5 @225.10, 5 @225.20
        check("sweep: three orders accepted", new_order_count, 3);
        check("sweep: status = fully filled", status_output, 2'b10);
        check("sweep: ask side empty", best_ask_price, 32'hFFFFFFFF);
        check("sweep: best_bid unchanged", best_bid_price, 22400);
        check("sweep: quote pulled", quote_valid, 1'b0);

        // 10. Fill moves the best bid to the next level
        reset_monitor();
        send_order(BID, NEW, 22300, 7);
        send_order(ASK, NEW, 22400, 10);    // consumes the 22400 bid level exactly
        check("next level: best_bid = 223.00", best_bid_price, 22300);
        check("next level: status = fully filled", status_output, 2'b10);

        // 11. Out-of-range price: decoded but rejected by the book
        reset_monitor();
        send_order(BID, NEW, 30000, 1);
        check("out of range: decoded", new_order_count, 1);
        check("out of range: best_bid unchanged", best_bid_price, 22300);
        check("no order was dropped by the queue", dropped_count, 0);

        $display("RESULT: %0d passed, %0d failed", pass_cnt, fail_cnt);
        $finish;
    end

endmodule
