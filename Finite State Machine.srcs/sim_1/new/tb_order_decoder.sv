`timescale 1ns / 1ps

module tb_order_decoder;

    logic clk;
    logic rst;

    logic udp_valid;
    logic [7:0] udp_byte;
    logic udp_first;
    logic udp_last;
    logic udp_crc_valid;

    logic new_order;
    logic [31:0] price;
    logic [31:0] quant;
    logic side;
    logic [1:0] order_type;

    order_decoder dut (
        .clk(clk),
        .rst(rst),
        .udp_valid(udp_valid),
        .udp_byte(udp_byte),
        .udp_first(udp_first),
        .udp_last(udp_last),
        .udp_crc_valid(udp_crc_valid),
        .new_order(new_order),
        .price(price),
        .quant(quant),
        .side(side),
        .order_type(order_type)
    );

    initial clk = 0;
    always #5 clk = ~clk;

    // --- monitor: record what happened, don't check live signals after the fact ---
    int new_order_count;
    logic [31:0] price_seen;
    logic [31:0] quant_seen;
    logic        side_seen;
    logic [1:0]  order_type_seen;

    always_ff @(posedge clk) begin
        if (new_order) begin
            new_order_count <= new_order_count + 1;
            price_seen      <= price;
            quant_seen      <= quant;
            side_seen       <= side;
            order_type_seen <= order_type;
        end
    end

    task reset_monitor();
        new_order_count = 0;
        price_seen = 0;
        quant_seen = 0;
        side_seen = 0;
        order_type_seen = 0;
    endtask

    task check(string test_name, logic [31:0] actual, logic [31:0] expected);
        if (actual !== expected)
            $display("FAIL: %s - expected %0d, got %0d", test_name, expected, actual);
        else
            $display("PASS: %s", test_name);
    endtask

    // --- stimulus ---
    // 10-byte frame: side(1), order_type(1), price(4, BE), quant(4, BE)
    logic [7:0] frame [0:17]; // 10-byte order + up to 8 bytes of Ethernet min-size padding

    task send_byte(input logic [7:0] data, input logic is_first, input logic is_last, input logic crc_now);
        udp_byte <= data;
        udp_valid <= 1'b1;
        udp_first <= is_first;
        udp_last <= is_last;
        udp_crc_valid <= crc_now;
        @(posedge clk);
        udp_valid <= 1'b0;
        udp_first <= 1'b0;
        udp_last <= 1'b0;
        udp_crc_valid <= 1'b0;
        @(posedge clk);
    endtask

    task send_frame(input int len, input logic crc_good);
        for (int i = 0; i < len; i++) begin
            send_byte(frame[i], i == 0, i == len - 1, (i == len - 1) ? crc_good : 1'b0);
        end
        repeat (2) @(posedge clk);
    endtask

    initial begin
        rst = 1;
        udp_valid = 0; udp_byte = 0; udp_first = 0; udp_last = 0; udp_crc_valid = 0;

        @(posedge clk);
        rst = 0;
        repeat (5) @(posedge clk);
        frame[0] = 8'h01; // side
        frame[1] = 8'h01; // order_type
        frame[2] = 8'h00; // price[31:24]
        frame[3] = 8'h00; // price[23:16]
        frame[4] = 8'h56; // price[15:8]
        frame[5] = 8'h47; // price[7:0]
        frame[6] = 8'h00; // quant[31:24]
        frame[7] = 8'h00; // quant[23:16]
        frame[8] = 8'h00; // quant[15:8]
        frame[9] = 8'h06; // quant[7:0]

        reset_monitor();

        // 1. Happy path
        send_frame(10, 1'b1);
        check("new_order_count", new_order_count, 1);
        check("price_seen", price_seen, 22087);
        check("quant_seen", quant_seen, 6);
        check("side_seen", side_seen, 1);
        check("order_type_seen", order_type_seen, 1);

        // 2. Bad CRC — fields would decode, but new_order must NOT fire
        reset_monitor();
        send_frame(10, 1'b0);
        check("Bad CRC: new_order_count", new_order_count, 0);

        // 3. Back-to-back — no leakage between frames
        reset_monitor();
        frame[0] = 8'h00; // side
        send_frame(10, 1'b1);
        frame [0] = 8'h01; // side
        send_frame(10, 1'b1);
        check("Back-to-back: new_order_count", new_order_count, 2);
        check("Back-to-back: last side_seen", side_seen, 1);
        
        // 4. Truncated Payload: 6 bytes SHOULD NOT COMMIT
        reset_monitor();
        send_frame(6, 1'b1);
        check("Truncated: new_order_count", new_order_count, 0);

        // 5. Padded payload: 10-byte order + 8 bytes of padding (min-size Ethernet frame)
        reset_monitor();
        frame[5] = 8'h48; // price = 22088
        for (int i = 10; i < 18; i++) frame[i] = 8'hEE; // padding must not clobber fields
        send_frame(18, 1'b1);
        check("Padded: new_order_count", new_order_count, 1);
        check("Padded: price_seen", price_seen, 22088);
        check("Padded: quant_seen", quant_seen, 6);

        // 6. Padded payload with bad CRC must not commit
        reset_monitor();
        send_frame(18, 1'b0);
        check("Padded bad CRC: new_order_count", new_order_count, 0);
        $finish;
    end

endmodule