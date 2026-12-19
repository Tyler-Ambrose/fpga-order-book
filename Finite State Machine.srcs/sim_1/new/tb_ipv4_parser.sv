`timescale 1ns / 1ps

module tb_ipv4_parser;

    logic clk;
    logic rst;
    //eth_mac outputs, ipv4_parser inputs
    logic rx_valid;
    logic [7:0] rx_byte;
    logic rx_first;
    logic rx_last;
    logic rx_crc_valid;
    //ipv4 outputs, udp_parser inpus
    logic ip_valid;
    logic [7:0] ip_byte;
    logic ip_first;
    logic ip_last;
    logic ip_crc_valid;
    logic frame_error;

    logic [7:0] last_byte_seen;

    ipv4_parser dut (
        .clk(clk),
        .rst(rst),
        .rx_valid(rx_valid),
        .rx_byte(rx_byte),
        .rx_first(rx_first),
        .rx_last(rx_last),
        .rx_crc_valid(rx_crc_valid),
        .ip_valid(ip_valid),
        .ip_byte(ip_byte),
        .ip_first(ip_first),
        .ip_last(ip_last),
        .ip_crc_valid(ip_crc_valid),
        .frame_error(frame_error)
    );

    initial clk = 0;
    always #5 clk = ~clk;

    int first_count;
    int last_count;
    int error_count;
    int valid_count;
    int crc_count;
    logic [7:0] first_byte_seen;
    logic [7:0] frame [0:39] = {8'hAA, 8'hAA, 8'hAA, 8'hAA, 8'hAA, 8'hAA, 8'hBB, 8'hBB, 8'hBB, 8'hBB,
                                    8'hBB, 8'hBB, 8'h08, 8'h00, 8'h45, 8'hCC, 8'hCC, 8'hCC, 8'hCC, 8'hCC,
                                    8'hCC, 8'hCC, 8'hCC, 8'h11, 8'hDD, 8'hDD, 8'hDD, 8'hDD, 8'hDD, 8'hDD,
                                    8'hDD, 8'hDD, 8'hDD, 8'hDD, 8'h01, 8'h02, 8'h03, 8'h04, 8'h05, 8'h06};

    always_ff @(posedge clk) begin
        if (ip_first) first_count <= first_count + 1;
        if (ip_last) last_count <= last_count + 1;
        if (frame_error) error_count <= error_count + 1;
        if (ip_valid) valid_count <= valid_count + 1;
        if (ip_first) first_byte_seen <= ip_byte;
        if (ip_crc_valid) crc_count <= crc_count + 1;
        if (ip_last) last_byte_seen <= ip_byte;
        
    end

    task reset_monitor();
        first_count = 0;
        last_count = 0;
        error_count = 0;
        valid_count = 0;
        first_byte_seen = 8'd0;
        crc_count = 0;
        last_byte_seen = 8'd0;
    endtask

    task check(string test_name, logic [31:0] actual, logic [31:0] expected);
        if (actual !== expected)
            $display("FAIL: %s - expected %0d, got %0d", test_name, expected, actual);
        else
            $display("PASS: %s", test_name);
    endtask

    task send_byte(input logic [7:0] data, input logic is_first, input logic is_last);
        rx_byte <= data;
        rx_valid <= 1'b1;
        rx_first <= is_first;
        rx_last <= is_last;
        @(posedge clk);
        rx_valid <= 1'b0;
        rx_first <= 1'b0;
        rx_last <= 1'b0;
        @(posedge clk);
    endtask

    task send_frame(input int length, input logic crc);
        for (int i = 0; i < length; i++) begin
            send_byte(frame[i], i == 0, i == length - 1);
        end
        rx_crc_valid <= crc;
        @(posedge clk);
        rx_crc_valid <= 1'b0;
        @(posedge clk);
    endtask

    initial begin
        rst = 1;
        rx_valid = 0;
        rx_byte = 0;
        rx_first = 0;
        rx_last = 0;
        rx_crc_valid = 0;
        

        @(posedge clk);
        rst = 0;

        // Wait for a few clock cycles before starting the tests
        repeat (5) @(posedge clk);

        //reset before tests
        reset_monitor();


        // 1: Happy path Test: Send a valid IPv4 packet and check that the parser outputs the correct signals.
        send_frame(40, 1'b1);

        check("happy: one ip_first",      first_count,     1);
        check("happy: one ip_last",       last_count,      1);
        check("happy: no frame_error",    error_count,     0);
        check("happy: payload count",     valid_count,     6);
        check("happy: first payload byte", first_byte_seen, 8'h01);
        check("happy: crc count",         crc_count,       1);
        check("happy: last payload byte", last_byte_seen,  8'h06);

        // 2: Bad EtherType Test: Send a packet with an unsupported EtherType and check that the parser sets frame_error.
        frame[13] = 8'hFF; // unsupported EtherType value
        reset_monitor();
        send_frame(40, 1'b1);

        check("bad ethertype: one frame_error", error_count, 1);
        check("bad ethertype: no ip_first", first_count, 0);
        check("bad ethertype: no ip_last", last_count, 0);
        check("bad ethertype: no payload", valid_count, 0);
        check("bad ethertype: no crc", crc_count, 0);

        // 2b. Non-IPv4 frame whose byte 23 also isn't UDP (e.g. IPv6/ARP): one error, not two
        frame[23] = 8'h3A;
        reset_monitor();
        send_frame(40, 1'b1);
        check("bad ethertype + other byte 23: exactly one frame_error", error_count, 1);
        frame[23] = 8'h11;

        frame[13] = 8'h00; // restore EtherType
        // 3. Bad Protocol Test: Send a packet with an unsupported protocol and check that the parser sets frame_error.
        frame[23] = 8'h06; // unsupported protocol value (TCP)
        reset_monitor();
        send_frame(40, 1'b1);
        
        check("bad protocol: one frame_error", error_count, 1);
        check("bad protocol: no ip_first", first_count, 0);
        check("bad protocol: no ip_last", last_count, 0);
        check("bad protocol: no payload", valid_count, 0);
        check("bad protocol: no crc", crc_count, 0);
        frame[23] = 8'h11; // restore protocol
        // 4. Incomplete Header Test: Send a packet that is too short to contain a full IPv4 header and check that the parser sets frame_error.
        reset_monitor();
        send_frame(20, 1'b1);
        check("incomplete header: one frame_error", error_count, 1);
        check("incomplete header: no ip_first", first_count, 0);
        check("incomplete header: no ip_last", last_count, 0);
        check("incomplete header: no payload", valid_count, 0);
        check("incomplete header: no crc", crc_count, 0);  
        // 5. Boundary Test: Exactly 34 bytes of data, which is the minimum length for an IPv4 packet. Check that the parser correctly identifies the end of the packet.
        reset_monitor();
        send_frame(34, 1'b1);
        check("boundary: no ip_first", first_count, 0);
        check("boundary: no ip_last", last_count, 0);
        check("boundary: no payload", valid_count, 0);
        check("boundary: one crc", crc_count, 1);
        check("boundary: no frame_error", error_count, 0);
        // 6. Bad CRC Test: Send a packet with an incorrect CRC and check that the parser sets frame_error.
        reset_monitor();
        send_frame(40, 1'b0);
        check("bad crc: no frame_error", error_count, 0);
        check("bad crc: one ip_first", first_count, 1);
        check("bad crc: one ip_last", last_count, 1);
        check("bad crc: payload forwarded", valid_count, 6);
        check("bad crc: no crc", crc_count, 0);
        // 7. Back-to-back Frames Test: Send two valid IPv4 packets back-to-back and check that the parser correctly processes both.
        reset_monitor();
        send_frame(40, 1'b1);
        send_frame(40, 1'b1);
        check("back-to-back: two ip_first", first_count, 2);
        check("back-to-back: two ip_last", last_count, 2);
        check("back-to-back: two payloads", valid_count, 12);
        check("back-to-back: two crc", crc_count, 2);
            $finish;
        end


endmodule
