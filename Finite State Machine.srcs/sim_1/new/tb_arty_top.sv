`timescale 1ns / 1ps
// Board-level test of arty_top: MMCM, PHY reset sequencing, MII input,
// RX->system clock crossing and the UART status lines, decoded as a PC would.
// Needs the UNISIM library: xelab -L unisims_ver tb_arty_top glbl
module tb_arty_top;

    logic       CLK100MHZ = 0;
    logic       ck_rst;
    logic       eth_ref_clk, eth_rstn;
    logic       eth_rx_clk = 0;
    logic       eth_rx_dv;
    logic [3:0] eth_rxd;
    logic       eth_rxerr;
    logic       uart_rxd_out;
    logic [3:0] led;

    arty_top #(.PHY_RST_BITS(6)) dut (.*);

    always #5  CLK100MHZ  = ~CLK100MHZ;   // 100 MHz board clock
    always #20 eth_rx_clk = ~eth_rx_clk;  // 25 MHz PHY RX_CLK (independent of the MMCM)

    int pass_cnt = 0, fail_cnt = 0;
    task check_str(string name, string actual, string expected);
        if (actual != expected) begin
            $display("FAIL: %s\n      expected \"%s\"\n      got      \"%s\"", name, expected, actual);
            fail_cnt++;
        end else begin
            $display("PASS: %s", name);
            pass_cnt++;
        end
    endtask

    // ---------------- UART receiver (921600 baud = 1085 ns/bit; DUT uses 1080) ----------------
    localparam real BIT_NS = 1080.0;
    string lines[$];
    string cur = "";
    initial begin
        forever begin
            logic [7:0] ch;
            @(negedge uart_rxd_out);
            #(BIT_NS * 1.5);
            for (int i = 0; i < 8; i++) begin
                ch[i] = uart_rxd_out;
                #(BIT_NS);
            end
            if (ch == 8'h0A) begin
                $display("%0t UART: %s", $time, cur);
                lines.push_back(cur);
                cur = "";
            end else if (ch != 8'h0D) begin
                cur = {cur, string'(ch)};
            end
        end
    end

    // ---------------- frame builder (same as tb_hft_top) ----------------
    function automatic logic [31:0] crc32_next(input logic [31:0] crc_in, input logic [7:0] data);
        logic [31:0] c;
        c = crc_in ^ {24'h00, data};
        for (int j = 0; j < 8; j++) c = c[0] ? ((c >> 1) ^ 32'hEDB88320) : (c >> 1);
        return c;
    endfunction

    byte unsigned frame[$];

    task automatic build_order_frame(input logic side, input logic [1:0] otype,
                                     input logic [31:0] px, input logic [31:0] qty,
                                     input logic [15:0] dst_port = 16'd12346);
        logic [31:0] crc;
        frame.delete();
        repeat (6) frame.push_back(8'hFF);
        frame.push_back(8'h02); repeat (5) frame.push_back(8'h11);
        frame.push_back(8'h08); frame.push_back(8'h00);
        frame.push_back(8'h45); frame.push_back(8'h00); frame.push_back(8'h00); frame.push_back(8'd38);
        frame.push_back(8'h00); frame.push_back(8'h01); frame.push_back(8'h40); frame.push_back(8'h00);
        frame.push_back(8'h40); frame.push_back(8'h11); frame.push_back(8'h00); frame.push_back(8'h00);
        repeat (2) begin frame.push_back(8'd169); frame.push_back(8'd254); frame.push_back(8'd1); frame.push_back(8'd2); end
        frame.push_back(8'h30); frame.push_back(8'h39);
        frame.push_back(dst_port[15:8]); frame.push_back(dst_port[7:0]);
        frame.push_back(8'h00); frame.push_back(8'd18); frame.push_back(8'h00); frame.push_back(8'h00);
        frame.push_back({7'd0, side});
        frame.push_back({6'd0, otype});
        for (int i = 3; i >= 0; i--) frame.push_back(px[i*8 +: 8]);
        for (int i = 3; i >= 0; i--) frame.push_back(qty[i*8 +: 8]);
        while (frame.size() < 60) frame.push_back(8'h00);
        crc = 32'hFFFFFFFF;
        foreach (frame[i]) crc = crc32_next(crc, frame[i]);
        crc = ~crc;
        for (int i = 0; i < 4; i++) frame.push_back(crc[i*8 +: 8]);
    endtask

    // PHY drives MII outputs shortly after RX_CLK rising edge
    task automatic send_mii_byte(input logic [7:0] data);
        @(posedge eth_rx_clk); #12 eth_rx_dv = 1'b1; eth_rxd = data[3:0];  // RX_DV rises with the first nibble
        @(posedge eth_rx_clk); #12 eth_rxd = data[7:4];
    endtask

    task automatic send_frame();
        repeat (7) send_mii_byte(8'h55);
        send_mii_byte(8'hD5);
        foreach (frame[i]) send_mii_byte(frame[i]);
        @(posedge eth_rx_clk); #12 eth_rx_dv = 1'b0; eth_rxd = 4'h0;
        repeat (24) @(posedge eth_rx_clk);
    endtask

    task automatic wait_lines(input int n);
        fork
            wait (lines.size() >= n);
            begin #2ms; $display("FAIL: timeout waiting for UART line %0d", n); fail_cnt++; end
        join_any
        disable fork;
    endtask

    initial begin
        ck_rst = 0; eth_rx_dv = 0; eth_rxd = 0; eth_rxerr = 0;
        #200 ck_rst = 1;

        wait (eth_rstn === 1'b1);
        $display("%0t PHY reset released", $time);
        repeat (10) @(posedge eth_rx_clk);

        wait_lines(1);
        check_str("boot line", lines[0], "B 0000 0 00000000 00000000 00000000 0 0000 0000 0000 0000");

        build_order_frame(1'b0, 2'b00, 22000, 100);        // BID 220.00 x100
        send_frame();
        wait_lines(2);
        check_str("order 1 line", lines[1], "O 0001 0 000055F0 FFFFFFFF 00000000 0 0001 0001 0001 0000");

        build_order_frame(1'b1, 2'b00, 21000, 5, 16'd5353); // wrong port: ignored
        send_frame();
        build_order_frame(1'b1, 2'b00, 22100, 50);         // ASK 221.00 x50, sent back-to-back
        send_frame();
        build_order_frame(1'b0, 2'b00, 22100, 50);         // crossing BID: fills the ask
        send_frame();
        wait_lines(4);
        check_str("order 2 line (two-sided quote)", lines[2], "O 0002 0 000055F0 00005654 00005622 1 0003 0003 0003 0000");
        check_str("order 3 line (fill)",            lines[3], "O 0003 2 000055F0 FFFFFFFF 00000000 0 0004 0004 0004 0000");
        if (led[3] !== 1'b0) begin $display("FAIL: LD7 should be off with no quote"); fail_cnt++; end

        $display("RESULT: %0d passed, %0d failed", pass_cnt, fail_cnt);
        $finish;
    end
endmodule
