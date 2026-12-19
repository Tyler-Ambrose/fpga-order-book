`timescale 1ns / 1ps
// ============================================================
// arty_top - Digilent Arty A7-100T board wrapper for hft_top
// ============================================================
// - 100 MHz board clock -> MMCM -> 100 MHz system clock + 25 MHz PHY reference
//   clock (the DP83848 PHY's clock is sourced by the FPGA on eth_ref_clk).
// - Holds the PHY in reset ~10 ms after configuration / RESET button, then
//   releases it; the PHY auto-negotiates (10/100) with the link partner.
// - hft_top runs entirely on the PHY's MII RX_CLK.
// - Status lines are printed on the USB-UART (921600 8N1) by status_uart:
//   a boot line, one line per processed order, and a ~1.3 s heartbeat.
//
// LEDs: LD4 = system clock alive (blink)   LD5 = RX_CLK alive (blink)
//       LD6 = toggles on every order       LD7 = quote_valid
//
// Note: the RESET button resets the pipeline and best-price registers, but not
// the order book RAM contents. Reprogram the FPGA for a completely empty book.
// ============================================================
module arty_top #(
    parameter int PHY_RST_BITS = 20   // PHY reset hold = 2^PHY_RST_BITS sys clocks (~10.5 ms)
) (
    input  logic       CLK100MHZ,
    input  logic       ck_rst,        // RESET button, active low

    // Ethernet PHY (TI DP83848, MII)
    output logic       eth_ref_clk,
    output logic       eth_rstn,
    input  logic       eth_rx_clk,
    input  logic       eth_rx_dv,
    input  logic [3:0] eth_rxd,
    input  logic       eth_rxerr,

    // USB-UART (FPGA -> PC)
    output logic       uart_rxd_out,

    output logic [3:0] led
);

    // ---------------- clocking ----------------
    logic clkfb, clk25_mmcm, clk100_mmcm, locked;
    logic clk25, clk_sys, clk_rx;

    MMCME2_BASE #(
        .CLKIN1_PERIOD    (10.0),
        .CLKFBOUT_MULT_F  (10.0),   // VCO = 1000 MHz
        .DIVCLK_DIVIDE    (1),
        .CLKOUT0_DIVIDE_F (40.0),   // 25 MHz PHY reference
        .CLKOUT1_DIVIDE   (10)      // 100 MHz system clock
    ) u_mmcm (
        .CLKIN1   (CLK100MHZ),
        .CLKFBIN  (clkfb),
        .CLKFBOUT (clkfb),
        .CLKOUT0  (clk25_mmcm),
        .CLKOUT1  (clk100_mmcm),
        .LOCKED   (locked),
        .PWRDWN   (1'b0),
        .RST      (1'b0),
        .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
    );

    BUFG u_bufg_25  (.I(clk25_mmcm),  .O(clk25));
    BUFG u_bufg_sys (.I(clk100_mmcm), .O(clk_sys));
    BUFG u_bufg_rx  (.I(eth_rx_clk),  .O(clk_rx));

    // Forward the 25 MHz reference clock to the PHY through an ODDR.
    ODDR #(.DDR_CLK_EDGE("OPPOSITE_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) u_ref_oddr (
        .Q(eth_ref_clk), .C(clk25), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0)
    );

    // ---------------- system-domain reset & PHY reset ----------------
    wire arst_sys = !locked || !ck_rst;
    (* ASYNC_REG = "TRUE" *) logic [2:0] rst_sys_sync;
    always_ff @(posedge clk_sys or posedge arst_sys) begin
        if (arst_sys) rst_sys_sync <= 3'b111;
        else          rst_sys_sync <= {rst_sys_sync[1:0], 1'b0};
    end
    wire rst_sys = rst_sys_sync[2];

    logic [PHY_RST_BITS:0] phy_rst_cnt;
    logic        phy_ready;
    always_ff @(posedge clk_sys) begin
        if (rst_sys) begin
            phy_rst_cnt <= '0;
            eth_rstn    <= 1'b0;
            phy_ready   <= 1'b0;
        end else if (!phy_rst_cnt[PHY_RST_BITS]) begin
            phy_rst_cnt <= phy_rst_cnt + 1;
        end else begin
            eth_rstn  <= 1'b1;
            phy_ready <= 1'b1;
        end
    end

    // ---------------- RX-domain reset ----------------
    wire arst_rx = !phy_ready;
    (* ASYNC_REG = "TRUE" *) logic [2:0] rst_rx_sync;
    always_ff @(posedge clk_rx or posedge arst_rx) begin
        if (arst_rx) rst_rx_sync <= 3'b111;
        else         rst_rx_sync <= {rst_rx_sync[1:0], 1'b0};
    end
    wire rst_rx = rst_rx_sync[2];

    // ---------------- MII input registers (packed into IOBs) ----------------
    (* IOB = "TRUE" *) logic       rx_dv_q, rx_er_q;
    (* IOB = "TRUE" *) logic [3:0] rxd_q;
    always_ff @(posedge clk_rx) begin
        rx_dv_q <= eth_rx_dv;
        rx_er_q <= eth_rxerr;
        rxd_q   <= eth_rxd;
    end

    // ---------------- the pipeline ----------------
    logic [31:0] best_bid, best_ask, mid, bid_q, ask_q;
    logic [1:0]  status;
    logic        quote_valid, requote, new_order, frame_error;
    logic        order_done, order_rejected, order_dropped;
    logic        frame_end, frame_crc_ok;

    hft_top u_hft (
        .clk             (clk_rx),
        .rst             (rst_rx),
        .RX_DV           (rx_dv_q),
        .RXD             (rxd_q),
        .RX_ER           (rx_er_q),
        .best_bid_price  (best_bid),
        .best_ask_price  (best_ask),
        .status_output   (status),
        .mid_price       (mid),
        .bid_quote_price (bid_q),
        .ask_quote_price (ask_q),
        .quote_valid     (quote_valid),
        .requote         (requote),
        .new_order       (new_order),
        .order_done      (order_done),
        .order_rejected  (order_rejected),
        .order_dropped   (order_dropped),
        .frame_error     (frame_error),
        .rx_frame_end    (frame_end),
        .rx_frame_crc_ok (frame_crc_ok)
    );

    // ---------------- RX-domain counters & status events ----------------
    logic [15:0] dv_bursts, frames, crc_ok, frame_errors, orders;
    logic        rx_dv_prev;
    logic [24:0] hb_cnt;         // 2^25 / 25 MHz ~= 1.34 s
    logic [4:0]  order_pending;  // orders finished but not yet reported
    logic [5:0]  hold_cnt;       // keeps the snapshot stable while it crosses domains
    logic        order_led;

    // Snapshot registers start at zero so the boot line is well defined.
    logic        snap_toggle;
    logic [1:0]  snap_type = '0;
    logic [15:0] s_orders = '0, s_dv = '0, s_frames = '0, s_crc = '0, s_err = '0;
    logic [1:0]  s_status = '0;
    logic [31:0] s_bid = '0, s_ask = '0, s_mid = '0;
    logic        s_qv = 1'b0;

    wire hb_tick   = (hb_cnt == '1);
    wire can_fire  = (hold_cnt == 0);
    wire fire_ord  = (order_pending != 0) && can_fire;
    wire fire_hb   = hb_tick && can_fire && (order_pending == 0);

    always_ff @(posedge clk_rx) begin
        if (rst_rx) begin
            dv_bursts <= '0; frames <= '0; crc_ok <= '0; frame_errors <= '0; orders <= '0;
            rx_dv_prev <= 1'b0; hb_cnt <= '0; order_pending <= '0;
            hold_cnt <= '0; snap_toggle <= 1'b0; order_led <= 1'b0;
        end else begin
            rx_dv_prev <= rx_dv_q;
            hb_cnt     <= hb_cnt + 1;
            if (rx_dv_q && !rx_dv_prev) dv_bursts <= dv_bursts + 1;
            if (frame_end)              frames <= frames + 1;
            if (frame_crc_ok)           crc_ok <= crc_ok + 1;
            if (frame_error)            frame_errors <= frame_errors + 1;

            // Report each order once the book has finished it (results final).
            if (order_done) begin
                orders        <= orders + 1;
                order_led     <= ~order_led;
            end

            if (hold_cnt != 0) hold_cnt <= hold_cnt - 1;
            order_pending <= order_pending + (order_done ? 5'd1 : 5'd0) - (fire_ord ? 5'd1 : 5'd0);

            if (fire_ord || fire_hb) begin
                snap_type   <= fire_ord ? 2'd1 : 2'd0;
                s_orders    <= orders;
                s_status    <= status;
                s_bid       <= best_bid;
                s_ask       <= best_ask;
                s_mid       <= mid;
                s_qv        <= quote_valid;
                s_dv        <= dv_bursts;
                s_frames    <= frames;
                s_crc       <= crc_ok;
                s_err       <= frame_errors;
                snap_toggle <= ~snap_toggle;
                hold_cnt    <= 6'd7;   // >> the ~1 RX_CLK the status_uart sync needs

            end
        end
    end

    // ---------------- UART status reporter (system domain) ----------------
    status_uart #(.CLKS_PER_BIT(108)) u_status (
        .clk          (clk_sys),
        .rst          (rst_sys),
        .snap_toggle  (snap_toggle),
        .ev_type      (snap_type),
        .orders       (s_orders),
        .status       (s_status),
        .bid          (s_bid),
        .ask          (s_ask),
        .mid          (s_mid),
        .quote_valid  (s_qv),
        .dv_bursts    (s_dv),
        .frames       (s_frames),
        .crc_ok       (s_crc),
        .frame_errors (s_err),
        .tx           (uart_rxd_out)
    );

    // ---------------- LEDs ----------------
    logic [26:0] sys_blink;
    always_ff @(posedge clk_sys) sys_blink <= sys_blink + 1;

    assign led[0] = sys_blink[26];
    assign led[1] = hb_cnt[24];
    assign led[2] = order_led;
    assign led[3] = quote_valid;

endmodule
