`timescale 1ns / 1ps
// ============================================================
// hft_top - full receive-to-quote pipeline
// ============================================================
//
//   MII PHY -> eth_mac -> ipv4_parser -> udp_parser -> order_decoder
//           -> order_book_fsm -> quote_engine / requote_trigger
//
// Single clock domain: clk is the PHY's MII RX_CLK, and every stage runs
// on it. The design is constrained at 100 MHz (TimingClosure.xdc), which
// over-constrains a 25 MHz MII clock. Running the book on a faster
// system clock would need a CDC FIFO between order_decoder and order_book_fsm.
//
// Throughput: a minimum-size frame is 84 bytes on the wire incl. preamble and
// inter-frame gap (168 RX_CLK cycles at 100 Mb/s). A simple order takes ~8
// cycles in the book and each extra level swept ~5, so a 16-deep order queue
// absorbs bursts of large sweeps; order_dropped flags an overflow.
//
// Wire format of the UDP payload (10 bytes, big-endian, see order_decoder):
//   [0] side  [1] order_type  [2..5] price (cents)  [6..9] quantity
// ============================================================
module hft_top #(
    parameter int          SPREAD_CENTS = 10,
    parameter logic [15:0] UDP_PORT     = 16'd12346  // order feed destination port
) (
    input  logic        clk,      // MII RX_CLK
    input  logic        rst,      // active-high, synchronous to clk

    // MII receive interface
    input  logic        RX_DV,
    input  logic [3:0]  RXD,
    input  logic        RX_ER,

    // Top of book
    output logic [31:0] best_bid_price,
    output logic [31:0] best_ask_price,
    output logic [1:0]  status_output,

    // Quotes
    output logic [31:0] mid_price,
    output logic [31:0] bid_quote_price,
    output logic [31:0] ask_quote_price,
    output logic        quote_valid,
    output logic        requote,

    // Diagnostics
    output logic        new_order,     // one pulse per order decoded from the wire
    output logic        order_done,    // one pulse per order processed by the book
    output logic        order_rejected,// with order_done: price out of range
    output logic        order_dropped, // order queue overflowed (order lost)
    output logic        frame_error,   // non-IPv4/UDP or truncated frame
    output logic        rx_frame_end,  // MAC: end of any received frame
    output logic        rx_frame_crc_ok // MAC: that frame's FCS was good
);


    // eth_mac -> ipv4_parser
    logic       rx_valid, rx_first, rx_last, rx_crc_valid;
    logic [7:0] rx_byte;
    // ipv4_parser -> udp_parser
    logic       ip_valid, ip_first, ip_last, ip_crc_valid;
    logic [7:0] ip_byte;
    // udp_parser -> order_decoder
    logic       udp_valid, udp_first, udp_last, udp_crc_valid;
    logic [7:0] udp_byte;
    // order_decoder -> order_book_fsm
    logic [31:0] price, quant;
    logic        side;
    logic [1:0]  order_type;

    assign rx_frame_end    = rx_last;
    assign rx_frame_crc_ok = rx_crc_valid;

    eth_mac u_eth_mac (
        .rx_valid     (rx_valid),
        .rx_byte      (rx_byte),
        .rx_first     (rx_first),
        .rx_last      (rx_last),
        .rx_crc_valid (rx_crc_valid),
        .ready        (1'b1),
        .RX_CLK       (clk),
        .RX_DV        (RX_DV),
        .RXD          (RXD),
        .RX_ER        (RX_ER),
        .rst          (rst)
    );

    ipv4_parser u_ipv4_parser (
        .clk          (clk),
        .rst          (rst),
        .rx_valid     (rx_valid),
        .rx_byte      (rx_byte),
        .rx_first     (rx_first),
        .rx_last      (rx_last),
        .rx_crc_valid (rx_crc_valid),
        .ip_valid     (ip_valid),
        .ip_byte      (ip_byte),
        .ip_first     (ip_first),
        .ip_last      (ip_last),
        .ip_crc_valid (ip_crc_valid),
        .frame_error  (frame_error)
    );

    udp_parser #(.DST_PORT(UDP_PORT)) u_udp_parser (
        .clk           (clk),
        .rst           (rst),
        .ip_valid      (ip_valid),
        .ip_byte       (ip_byte),
        .ip_first      (ip_first),
        .ip_last       (ip_last),
        .ip_crc_valid  (ip_crc_valid),
        .udp_valid     (udp_valid),
        .udp_byte      (udp_byte),
        .udp_first     (udp_first),
        .udp_last      (udp_last),
        .udp_crc_valid (udp_crc_valid)
    );

    order_decoder u_order_decoder (
        .clk           (clk),
        .rst           (rst),
        .udp_valid     (udp_valid),
        .udp_byte      (udp_byte),
        .udp_first     (udp_first),
        .udp_last      (udp_last),
        .udp_crc_valid (udp_crc_valid),
        .new_order     (new_order),
        .price         (price),
        .quant         (quant),
        .side          (side),
        .order_type    (order_type)
    );

    // ---------------- order queue ----------------
    // A multi-level sweep can take longer than one minimum-size frame, so
    // decoded orders are queued and handed to the book whenever it is idle.
    localparam int QDEPTH = 16;
    localparam int QAW    = $clog2(QDEPTH);
    typedef struct packed {
        logic        side;
        logic [1:0]  order_type;
        logic [31:0] price;
        logic [31:0] quant;
    } order_t;

    order_t      q_mem [0:QDEPTH-1];
    logic [QAW:0] q_wr, q_rd;
    wire  q_empty = (q_wr == q_rd);
    wire  q_full  = (q_wr[QAW-1:0] == q_rd[QAW-1:0]) && (q_wr[QAW] != q_rd[QAW]);
    order_t q_head;
    assign q_head = q_mem[q_rd[QAW-1:0]];

    logic book_ready;
    wire  book_take = !q_empty && book_ready;

    always_ff @(posedge clk) begin
        if (rst) begin
            q_wr          <= '0;
            q_rd          <= '0;
            order_dropped <= 1'b0;
        end else begin
            order_dropped <= new_order && q_full;
            if (new_order && !q_full) begin
                q_mem[q_wr[QAW-1:0]] <= '{side: side, order_type: order_type, price: price, quant: quant};
                q_wr <= q_wr + 1;
            end
            if (book_take) q_rd <= q_rd + 1;
        end
    end

    order_book_fsm u_order_book (
        .clk            (clk),
        .rst_n          (~rst),
        .new_order      (book_take),
        .price          (q_head.price),
        .quant          (q_head.quant),
        .side           (q_head.side),
        .order_type     (q_head.order_type),
        .status_output  (status_output),
        .best_bid_price (best_bid_price),
        .best_ask_price (best_ask_price),
        .ready          (book_ready),
        .order_done     (order_done),
        .order_rejected (order_rejected)
    );

    quote_engine #(.SPREAD_CENTS(SPREAD_CENTS)) u_quote_engine (
        .best_bid_price  (best_bid_price),
        .best_ask_price  (best_ask_price),
        .mid_price       (mid_price),
        .bid_quote_price (bid_quote_price),
        .ask_quote_price (ask_quote_price),
        .quote_valid     (quote_valid)
    );

    requote_trigger u_requote_trigger (
        .clk            (clk),
        .rst            (rst),
        .best_bid_price (best_bid_price),
        .best_ask_price (best_ask_price),
        .requote        (requote)
    );

endmodule
