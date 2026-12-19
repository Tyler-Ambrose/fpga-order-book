`timescale 1ns / 1ps
// ============================================================
// status_uart - prints pipeline status lines over the USB-UART
// ============================================================
// Runs in the system clock domain. The status fields come from the MII
// RX_CLK domain and are held stable by the sender for many cycles around
// each toggle of snap_toggle, so they are sampled only after the toggle
// has been synchronised (a toggle/hold handshake, not a multi-bit sync).
//
// One ASCII line per event, all numbers hex:
//   T NNNN S BBBBBBBB AAAAAAAA MMMMMMMM Q DDDD FFFF CCCC EEEE\r\n
//   T = B (boot) | O (order processed) | H (heartbeat)
//   N = orders accepted   S = status_output   B/A = best bid/ask
//   M = mid price         Q = quote_valid
//   D = RX_DV bursts seen F = MAC frames      C = frames with good FCS
//   E = parser frame_errors
// ============================================================
module status_uart #(
    parameter int CLKS_PER_BIT = 108,
    parameter int FIFO_DEPTH   = 16
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        snap_toggle,  // from RX domain, async
    input  logic [1:0]  ev_type,      // 0 = heartbeat, 1 = order
    input  logic [15:0] orders,
    input  logic [1:0]  status,
    input  logic [31:0] bid,
    input  logic [31:0] ask,
    input  logic [31:0] mid,
    input  logic        quote_valid,
    input  logic [15:0] dv_bursts,
    input  logic [15:0] frames,
    input  logic [15:0] crc_ok,
    input  logic [15:0] frame_errors,

    output logic        tx
);

    // ---------------- capture ----------------
    typedef struct packed {
        logic [1:0]  ev_type;
        logic [15:0] orders;
        logic [1:0]  status;
        logic [31:0] bid, ask, mid;
        logic        quote_valid;
        logic [15:0] dv_bursts, frames, crc_ok, frame_errors;
    } entry_t;

    (* ASYNC_REG = "TRUE" *) logic [2:0] tog_sync;
    always_ff @(posedge clk) begin
        if (rst) tog_sync <= '0;
        else     tog_sync <= {tog_sync[1:0], snap_toggle};
    end
    wire ev_seen = tog_sync[2] ^ tog_sync[1];

    logic boot_pending;

    // ---------------- FIFO ----------------
    localparam int AW = $clog2(FIFO_DEPTH);
    entry_t fifo [0:FIFO_DEPTH-1];
    logic [AW:0] wr_ptr, rd_ptr;
    wire fifo_empty = (wr_ptr == rd_ptr);
    wire fifo_full  = (wr_ptr[AW-1:0] == rd_ptr[AW-1:0]) && (wr_ptr[AW] != rd_ptr[AW]);

    entry_t new_entry;
    always_comb begin
        new_entry.ev_type      = boot_pending ? 2'd2 : ev_type;
        new_entry.orders       = orders;
        new_entry.status       = status;
        new_entry.bid          = bid;
        new_entry.ask          = ask;
        new_entry.mid          = mid;
        new_entry.quote_valid  = quote_valid;
        new_entry.dv_bursts    = dv_bursts;
        new_entry.frames       = frames;
        new_entry.crc_ok       = crc_ok;
        new_entry.frame_errors = frame_errors;
    end

    wire push = (ev_seen || boot_pending) && !fifo_full;
    logic pop;

    always_ff @(posedge clk) begin
        if (rst) begin
            wr_ptr       <= '0;
            boot_pending <= 1'b1;
        end else if (push) begin
            fifo[wr_ptr[AW-1:0]] <= new_entry;
            wr_ptr               <= wr_ptr + 1;
            if (!ev_seen) boot_pending <= 1'b0;  // boot line goes first unless an event collides
        end
    end

    // ---------------- formatter ----------------
    function automatic logic [7:0] hx(input logic [3:0] n);
        return (n < 4'd10) ? (8'h30 + n) : (8'h37 + n);
    endfunction
    function automatic logic [31:0] hex16(input logic [15:0] v);
        return {hx(v[15:12]), hx(v[11:8]), hx(v[7:4]), hx(v[3:0])};
    endfunction
    function automatic logic [63:0] hex32(input logic [31:0] v);
        return {hex16(v[31:16]), hex16(v[15:0])};
    endfunction

    localparam logic [7:0] SP = 8'h20;
    entry_t e;
    assign e = fifo[rd_ptr[AW-1:0]];
    wire [7:0] type_ch = (e.ev_type == 2'd2) ? "B" : (e.ev_type == 2'd1) ? "O" : "H";

    wire [60*8-1:0] line = {
        type_ch, SP, hex16(e.orders), SP, hx({2'b00, e.status}), SP,
        hex32(e.bid), SP, hex32(e.ask), SP, hex32(e.mid), SP,
        hx({3'b000, e.quote_valid}), SP, hex16(e.dv_bursts), SP, hex16(e.frames), SP,
        hex16(e.crc_ok), SP, hex16(e.frame_errors), 8'h0D, 8'h0A
    };
    localparam int LEN = 60;

    logic [LEN*8-1:0] sh;
    logic [6:0]       chars_left;
    logic             start;
    logic [7:0]       data;
    logic             busy;

    assign pop = (chars_left == 0) && !fifo_empty;

    always_ff @(posedge clk) begin
        if (rst) begin
            rd_ptr     <= '0;
            chars_left <= '0;
            start      <= 1'b0;
        end else begin
            start <= 1'b0;
            if (pop) begin
                sh         <= line;
                chars_left <= LEN[6:0];
                rd_ptr     <= rd_ptr + 1;
            end else if (chars_left != 0 && !busy && !start) begin
                data       <= sh[LEN*8-1 -: 8];
                sh         <= sh << 8;
                start      <= 1'b1;
                chars_left <= chars_left - 1;
            end
        end
    end

    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk(clk), .rst(rst), .start(start), .data(data), .busy(busy), .tx(tx)
    );

endmodule
