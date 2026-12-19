`timescale 1ns / 1ps

module tb_udp_parser;

    logic clk;
    logic rst;
    
    logic ip_valid;
    logic [7:0] ip_byte;
    logic ip_first;
    logic ip_last;
    logic ip_crc_valid;
    logic udp_valid;
    logic [7:0] udp_byte;
    logic udp_first;
    logic udp_last;
    logic udp_crc_valid;


    

    udp_parser dut (
        .clk(clk),
        .rst(rst),
        .ip_valid(ip_valid),
        .ip_byte(ip_byte),
        .ip_first(ip_first),
        .ip_last(ip_last),
        .ip_crc_valid(ip_crc_valid),
        .udp_valid(udp_valid),
        .udp_byte(udp_byte),
        .udp_first(udp_first),
        .udp_last(udp_last),
        .udp_crc_valid(udp_crc_valid)
    );

    initial clk = 0;
    always #5 clk = ~clk;

    int first_count;
    int last_count;
    int valid_count;
    int crc_count;
    logic [7:0] first_byte_seen;
    logic [7:0] last_byte_seen;
    // src port AAAA, dst port 303A (12346), length, checksum, 6 payload bytes
    logic [7:0] frame [0:13] = {8'hAA, 8'hAA, 8'h30, 8'h3A, 8'hCC, 8'hCC, 8'hDD, 8'hDD, 8'h01, 8'h02, 8'h03, 8'h04, 8'h05, 8'h06};

    always_ff @(posedge clk) begin
        if (udp_first) first_count <= first_count + 1;
        if (udp_last) last_count <= last_count + 1;
        if (udp_valid) valid_count <= valid_count + 1;
        if (udp_first) first_byte_seen <= udp_byte;
        if (udp_last) last_byte_seen <= udp_byte;
        if (udp_crc_valid) crc_count <= crc_count + 1;
    end

    task reset_monitor();
        first_count = 0;
        last_count = 0;
        valid_count = 0;
        crc_count = 0;
        first_byte_seen = 8'd0;
    endtask

    task check(string test_name, logic [31:0] actual, logic [31:0] expected);
        if (actual !== expected)
            $display("FAIL: %s - expected %0d, got %0d", test_name, expected, actual);
        else
            $display("PASS: %s", test_name);
    endtask
    task send_byte(input logic [7:0] data, input logic is_first, input logic is_last);
        ip_byte <= data;
        ip_valid <= 1'b1;
        ip_first <= is_first;
        ip_last <= is_last;
        @(posedge clk);
        ip_valid <= 1'b0;
        ip_first <= 1'b0;
        ip_last <= 1'b0;
        @(posedge clk);
    endtask

    task send_frame(input int length, input logic crc);
        for (int i = 0; i < length; i++) begin
            send_byte(frame[i], i == 0, i == length - 1);
        end
        ip_crc_valid <= crc;
        @(posedge clk);
        ip_crc_valid <= 1'b0;
        @(posedge clk);
    endtask

    initial begin
        rst = 1;
        ip_valid = 0;
        ip_byte = 0;
        ip_first = 0;
        ip_last = 0;
        ip_crc_valid = 0;

        @(posedge clk);
        rst = 0;

        repeat (5) @(posedge clk);

        reset_monitor();
        //1. Happy path test - send a valid frame
        send_frame(14, 1'b1);

        check("Happy: first_count", first_count, 1);
        check("Happy: last_count", last_count, 1);
        check("Happy: valid_count", valid_count, 6);
        check("Happy: first_byte_seen", first_byte_seen, 8'h01);
        check("Happy: crc_count", crc_count, 1);
        check("Happy: last_byte_seen", last_byte_seen, 8'h06);

        //2. Bad CRC
        reset_monitor();
        send_frame(14, 1'b0);
        check("Bad CRC: first_count", first_count, 1);
        check("Bad CRC: last_count", last_count, 1);
        check("Bad CRC: valid_count", valid_count, 6);
        check("Bad CRC: crc_count", crc_count, 0);

        //3. Truncated header
        reset_monitor();
        send_frame(5, 1'b1);
        check("Truncated: first_count", first_count, 0);
        check("Truncated: last_count", last_count, 0);
        check("Truncated: valid_count", valid_count, 0);

        // 4. Back-to_back
        reset_monitor();
        send_frame(14, 1'b1);
        send_frame(14, 1'b1);
        check("Back-to-back: first_count", first_count, 2);
        check("Back-to-back: last_count", last_count, 2);
        check("Back-to-back: valid_count", valid_count, 12);

        // 5. Wrong destination port (mDNS 5353 = 0x14E9): datagram dropped
        reset_monitor();
        frame[2] = 8'h14; frame[3] = 8'hE9;
        send_frame(14, 1'b1);
        check("Wrong port: first_count", first_count, 0);
        check("Wrong port: last_count", last_count, 0);
        check("Wrong port: valid_count", valid_count, 0);
        check("Wrong port: crc_count", crc_count, 0);

        // 6. Port differs only in the low byte
        reset_monitor();
        frame[2] = 8'h30; frame[3] = 8'h3B;
        send_frame(14, 1'b1);
        check("Near-miss port: valid_count", valid_count, 0);

        // 7. Right port again right after a rejected datagram
        reset_monitor();
        frame[3] = 8'h3A;
        send_frame(14, 1'b1);
        check("Recover: first_count", first_count, 1);
        check("Recover: valid_count", valid_count, 6);
        check("Recover: crc_count", crc_count, 1);

        $finish;
    end


endmodule
