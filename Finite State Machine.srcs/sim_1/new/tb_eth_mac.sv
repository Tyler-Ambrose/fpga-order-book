`timescale 1ns / 1ps

module tb_eth_mac;
    logic rx_valid;
    logic [7:0] rx_byte;
    logic rx_first;
    logic rx_last;
    logic rx_crc_valid;
    logic ready;
    logic RX_CLK;
    logic RX_DV;
    logic [3:0] RXD;
    logic RX_ER;
    logic rst;
    logic [31:0] crc;
    logic [7:0] test_data[9];
        

    eth_mac dut (
        .rx_valid(rx_valid),
        .rx_byte(rx_byte),
        .rx_first(rx_first),
        .rx_last(rx_last),
        .rx_crc_valid(rx_crc_valid),
        .ready(ready),
        .RX_CLK(RX_CLK),
        .RX_DV(RX_DV),
        .RXD(RXD),
        .RX_ER(RX_ER),
        .rst(rst)
    );
    
    initial RX_CLK = 0;
    always #5 RX_CLK = ~RX_CLK;

    function automatic logic [31:0] crc32_next(input logic [31:0] crc_in,input logic [7:0] data);
        logic [31:0] c;
        c = crc_in ^ {24'h00, data};
        for (int j = 0; j < 8; j++) begin
            if (c[0])
                c = (c >> 1) ^ 32'hEDB88320;
            else
                c = c >> 1;
        end
        return c;
    endfunction

    task check(string test_name, logic [31:0] actual, logic [31:0] expected);
        if (actual !== expected)
            $display("FAIL: %s - expected %0d, got %0d", test_name, expected, actual);
        else
            $display("PASS: %s", test_name);
    endtask

    task send_byte(input logic [7:0] data);
        RXD <= data[3:0];
        @(posedge RX_CLK);
        RXD <= data[7:4];
        @(posedge RX_CLK);
    endtask

    task send_nibble(input logic [3:0] n);
        RXD <= n;
        @(posedge RX_CLK);
    endtask

    // SFD + AA BB CC DD + valid FCS, then RX_DV low and a few idle cycles
    task send_good_body();
        send_byte(8'hD5);
        send_byte(8'hAA); send_byte(8'hBB); send_byte(8'hCC); send_byte(8'hDD);
        send_byte(8'hA7); send_byte(8'h01); send_byte(8'hB4); send_byte(8'h55);
        RX_DV <= 0;
        repeat (9) @(posedge RX_CLK);
    endtask

    initial begin
        forever begin
            @(posedge rx_last);
            $display("%0t: rx_last pulsed", $time);
        end
    end

    initial begin
        forever begin
            @(posedge rx_crc_valid);
            $display("%0t: rx_crc_valid pulsed", $time);
        end
    end

    // Sticky monitors: rx_last / rx_crc_valid are one-cycle pulses that must
    // coincide with the final rx_valid byte of the frame.
    logic crc_seen, last_seen, last_aligned;
    int   valid_count;
    logic [7:0] last_byte_seen;
    task reset_monitor();
        crc_seen = 0; last_seen = 0; last_aligned = 0; valid_count = 0; last_byte_seen = 0;
    endtask
    always @(posedge RX_CLK) begin
        if (rx_crc_valid) crc_seen <= 1'b1;
        if (rx_valid) valid_count <= valid_count + 1;
        if (rx_last) begin
            last_seen      <= 1'b1;
            last_aligned   <= rx_valid;
            last_byte_seen <= rx_byte;
        end
    end

    initial begin
        // 1. reset sequence
        rst = 1;
        ready = 0;
        RX_DV = 0;
        RXD = 0;
        RX_ER = 0;
        #20;
        rst = 0;
        #10;
        reset_monitor();

        // 2. Happy Path:7 preamble bytes, 1 SFD byte, 4 data bytes, 4 CRC bytes
        RX_DV <= 1;
        
        for (int i = 0; i < 7; i++) send_byte(8'h55); 
        send_byte(8'hD5);
        send_byte(8'hAA);
        send_byte(8'hBB);
        send_byte(8'hCC);
        send_byte(8'hDD);

        send_byte(8'hA7);
        send_byte(8'h01);
        send_byte(8'hB4);
        send_byte(8'h55);

        RX_DV <= 0;
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);

        $display("Current State = %s", dut.current_state.name);


        //3. crc check
        test_data[0] = 8'h31;
        test_data[1] = 8'h32;
        test_data[2] = 8'h33;
        test_data[3] = 8'h34;
        test_data[4] = 8'h35;
        test_data[5] = 8'h36;
        test_data[6] = 8'h37;
        test_data[7] = 8'h38;
        test_data[8] = 8'h39;

        crc = 32'hFFFFFFFF;

        for (int i = 0; i < 9; i++) begin
            crc = crc32_next(crc, test_data[i]);
        end

        crc = ~crc;

        check("CRC32 of '123456789'", crc, 32'hCBF43926);
        check("rx_crc_valid pulsed", crc_seen, 1'b1);
        check("rx_last pulsed", last_seen, 1'b1);
        check("rx_last aligned with final rx_valid", last_aligned, 1'b1);
        check("payload bytes (FCS stripped)", valid_count, 4);
        check("last byte = 0xDD", last_byte_seen, 8'hDD);
        check("rx_crc_valid is a pulse (low after frame)", dut.rx_crc_valid, 1'b0);

        // 4. Negative Test: 7 preamble bytes, 1 SFD byte, 4 data bytes, 4 CRC bytes with error
        reset_monitor();
        RX_DV <= 1;
        for (int i = 0; i < 7; i++) send_byte(8'h55);
        send_byte(8'hD5);
        send_byte(8'hAA);
        send_byte(8'hBB);
        send_byte(8'hCC);
        send_byte(8'hDD);
        send_byte(8'hA7);
        send_byte(8'h01);
        send_byte(8'hB4);
        send_byte(8'h56); // corrupted: real value is 0x55
        RX_DV <= 0;
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        $display("Current State (frame 2) = %s", dut.current_state.name);
        check("frame 2: state returns to IDLE", dut.current_state, dut.IDLE);
        check("frame 2: rx_crc_valid never pulsed (corrupted CRC detected)", crc_seen, 1'b0);
        check("frame 2: rx_last still pulsed", last_seen, 1'b1);


        // 5. Bad Preamble Test: 3 good preamble bytes, 1 bad preamble byte
        RX_DV <= 1;
        for (int i = 0; i < 3; i++) send_byte(8'h55);
        send_byte(8'hAB); // bad preamble byte
        RX_DV <= 0;
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        check("bad preamble: state returns to IDLE", dut.current_state, dut.IDLE);
        check("bad preamble: preamble_count reset to 0", dut.preamble_count, 3'd0);

        // 6. Bad SFD Test: 7 good preamble bytes, 1 bad SFD byte
        RX_DV <= 1;
        for (int i = 0; i < 7; i++) send_byte(8'h55);
        send_byte(8'hAB); // bad SFD byte
        RX_DV <= 0;
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        check("bad SFD: state returns to IDLE", dut.current_state, dut.IDLE);

        //7 RX_ER Mid-Frame Test: valid frame start, then error during injected RECIEVE
        RX_DV <= 1;
        for (int i = 0; i < 7; i++) send_byte(8'h55);
        send_byte(8'hD5);
        send_byte(8'hAA);
        send_byte(8'hBB);

        RX_ER <= 1; // error injected mid-frame
        @(posedge RX_CLK);
        RX_ER <= 0;
        RX_DV <= 0;
        @(posedge RX_CLK);
        @(posedge RX_CLK);
        check("mid-frame RX_ER: state returns to IDLE", dut.current_state, dut.IDLE);

        // 8. Short preamble (3 bytes) - real PHYs may shorten the preamble
        reset_monitor();
        RX_DV <= 1;
        for (int i = 0; i < 3; i++) send_byte(8'h55);
        send_good_body();
        check("short preamble: rx_crc_valid", crc_seen, 1'b1);
        check("short preamble: 4 payload bytes", valid_count, 4);

        // 9. Odd number of preamble nibbles: byte alignment must follow the SFD
        reset_monitor();
        RX_DV <= 1;
        send_nibble(4'h5);
        for (int i = 0; i < 7; i++) send_byte(8'h55);
        send_good_body();
        check("odd-nibble preamble: rx_crc_valid", crc_seen, 1'b1);
        check("odd-nibble preamble: last byte = 0xDD", last_byte_seen, 8'hDD);

        // 10. Odd-length junk burst, then a normal frame: no misalignment carried over
        reset_monitor();
        RX_DV <= 1;
        for (int i = 0; i < 5; i++) send_nibble(4'hA);
        RX_DV <= 0;
        repeat (4) @(posedge RX_CLK);
        RX_DV <= 1;
        for (int i = 0; i < 7; i++) send_byte(8'h55);
        send_good_body();
        check("after junk burst: rx_crc_valid", crc_seen, 1'b1);
        check("after junk burst: 4 payload bytes", valid_count, 4);

        $finish;
    end

endmodule
