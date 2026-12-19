// ============================================================
// ENCODING REFERENCE
// ============================================================
// side (1 bit):
//   0 = BID (buy order)
//   1 = ASK (sell order)
//
// order_type (2 bits):
//   00 = NEW      (implemented)
//   01 = CANCEL   (implemented)
//   10 = EXEC     (NOT implemented - no-op)
//   11 = MULTI    (NOT implemented - no-op)
//
// status_output (2 bits):
//   00 = NEW order accepted, resting untouched (never crossed)
//   01 = NEW order partially filled (remainder resting)
//   10 = NEW order fully filled
//   11 = CANCEL processed
//
// price: 32-bit, in cents. price_index = price - BASE_PRICE
// BASE_PRICE = 18000 ($180.00), BOOK_DEPTH = 11000 (covers $180.00-$289.99).
// Orders priced outside that range are rejected (order_rejected pulse,
// book and status_output untouched).
//
// ============================================================
// DESIGN NOTES
// ============================================================
// Books: bid_book/ask_book hold the resting quantity per price level in BRAM
// with a registered read port (bid_book_read/ask_book_read follow book_idx
// one cycle later), hence the FETCH state before MATCH.
//
// Next-best level: each side keeps an occupancy bitmap, one bit per price
// level, stored as 172 x 64-bit words in distributed RAM, plus a 172-bit
// summary register (bit w = word w non-empty). When the best level empties
// (fully matched or cancelled), SCAN finds the next resting level:
//   SCAN : look in the emptied level's own word (masked to the far side of
//          it); if empty, priority-encode the summary to find the nearest
//          non-empty word
//   SCAN2: priority-encode that word
// so the next best price is found in 1-2 cycles regardless of distance.
//
// Matching sweeps multiple levels: MATCH -> (SCAN) -> MATCH_CHECK -> FETCH ->
// MATCH ... until the order is filled or no longer crosses; any remainder
// rests in UPDATE.
//
// Handshake: ready is high in IDLE; the order fields are captured on the
// cycle new_order && ready. order_done pulses when the order's results
// (status_output, best_bid/best_ask) are final, or with order_rejected.
//
// History: 7/14 - 15 testcases written, all passed; status_output added.
// BRAM inference fixed by the registered read port + FETCH state. Level scan,
// multi-level sweeps and the price range check added 12/19.
// ============================================================


`timescale 1ns / 1ps

module order_book_fsm(
            input logic clk,
            input logic rst_n,
            input logic new_order,
            input logic [31:0] price,
            input logic [31:0] quant,
            input logic side,
            input logic [1:0] order_type,
            output logic [1:0] status_output,
            output logic [31:0] best_bid_price,
            output logic [31:0] best_ask_price,
            output logic ready,           // FSM idle: new_order will be accepted
            output logic order_done,      // pulse: results of the last order are final
            output logic order_rejected   // pulse (with order_done): price out of range
        );

    typedef enum logic [3:0] {
        IDLE,
        PROCESS,
        MATCH_CHECK,
        FETCH,
        MATCH,
        UPDATE,
        SCAN,
        SCAN2,
        OUT
    } state_t;

    localparam logic [1:0] T_NEW = 2'b00, T_CANCEL = 2'b01;
    localparam logic       BID = 1'b0, ASK = 1'b1;

    // Order book memory - price indexed in cents, offset from base $180.00
    // Index 0 = $180.00, Index 10999 = $289.99
    localparam int BASE_PRICE = 18000;  // $180.00 in cents
    localparam int BOOK_DEPTH = 11000;
    localparam int WORDS      = (BOOK_DEPTH + 63) / 64;   // 172 occupancy words
    localparam logic [31:0] NO_BID = 32'h0;
    localparam logic [31:0] NO_ASK = 32'hFFFFFFFF;

    (* ram_style = "block" *) logic [31:0] bid_book [0:BOOK_DEPTH-1];
    (* ram_style = "block" *) logic [31:0] ask_book [0:BOOK_DEPTH-1];
    (* ram_style = "distributed" *) logic [63:0] bid_occ [0:WORDS-1];
    (* ram_style = "distributed" *) logic [63:0] ask_occ [0:WORDS-1];
    logic [WORDS-1:0] bid_sum = '0, ask_sum = '0;   // summary: word w non-empty

    initial begin
        for (int j = 0; j < BOOK_DEPTH; j++) begin
            bid_book[j] = 32'd0;
            ask_book[j] = 32'd0;
        end
        for (int j = 0; j < WORDS; j++) begin
            bid_occ[j] = 64'd0;
            ask_occ[j] = 64'd0;
        end
    end

    // Internal registers
    logic [31:0] price_reg;
    logic [31:0] quant_reg;
    logic        side_reg;
    logic [1:0]  order_type_reg;
    logic [13:0] price_index;
    logic        matched_reg;
    logic [31:0] bid_book_read;
    logic [31:0] ask_book_read;
    logic [13:0] book_idx;

    // level scan context
    logic        scan_bid;        // 1: searching bids downward, 0: asks upward
    logic [13:0] scan_start;      // emptied level (search starts here, inclusive)
    logic [7:0]  scan_w;          // word found by SCAN, decoded in SCAN2
    state_t      scan_ret;        // where to continue after the scan

    state_t current_state, next_state;

    // ---------------- priority encoders / masks ----------------
    function automatic logic [5:0] msb64(input logic [63:0] v);
        msb64 = 0;
        for (int i = 0; i < 64; i++) if (v[i]) msb64 = 6'(i);
    endfunction
    function automatic logic [5:0] lsb64(input logic [63:0] v);
        lsb64 = 0;
        for (int i = 63; i >= 0; i--) if (v[i]) lsb64 = 6'(i);
    endfunction
    function automatic logic [7:0] msb_w(input logic [WORDS-1:0] v);
        msb_w = 0;
        for (int i = 0; i < WORDS; i++) if (v[i]) msb_w = 8'(i);
    endfunction
    function automatic logic [7:0] lsb_w(input logic [WORDS-1:0] v);
        lsb_w = 0;
        for (int i = WORDS-1; i >= 0; i--) if (v[i]) lsb_w = 8'(i);
    endfunction

    // ---------------- level scan (combinational) ----------------
    wire [7:0]  sw = scan_start[13:6];
    wire [5:0]  sb = scan_start[5:0];
    wire [63:0] near_word = scan_bid ? (bid_occ[sw] & ({64{1'b1}} >> (6'd63 - sb)))   // bits <= sb
                                     : (ask_occ[sw] & ({64{1'b1}} << sb));            // bits >= sb
    logic [WORDS-1:0] below_mask, above_mask;
    always_comb begin
        for (int i = 0; i < WORDS; i++) begin
            below_mask[i] = (i < sw);
            above_mask[i] = (i > sw);
        end
    end
    wire [WORDS-1:0] far_words = scan_bid ? (bid_sum & below_mask) : (ask_sum & above_mask);
    wire        scan_hit_near = (near_word != 0);
    wire        scan_hit_far  = (far_words != 0);
    wire [13:0] near_idx      = {sw, scan_bid ? msb64(near_word) : lsb64(near_word)};
    wire [7:0]  far_w         = scan_bid ? msb_w(far_words) : lsb_w(far_words);
    wire [63:0] scan2_word    = scan_bid ? bid_occ[scan_w] : ask_occ[scan_w];
    wire [13:0] scan2_idx     = {scan_w, scan_bid ? msb64(scan2_word) : lsb64(scan2_word)};

    // ---------------- derived conditions ----------------
    wire in_range       = (price_reg >= BASE_PRICE) && (price_reg < BASE_PRICE + BOOK_DEPTH);
    wire [31:0] contra_read = (side_reg == BID) ? ask_book_read : bid_book_read;
    wire [31:0] own_read    = (side_reg == BID) ? bid_book_read : ask_book_read;
    wire contra_emptied = (quant_reg >= contra_read);         // MATCH consumes the whole level
    wire own_emptied    = (quant_reg >= own_read);            // CANCEL empties the level
    wire [31:0] own_best = (side_reg == BID) ? best_bid_price : best_ask_price;
    wire crosses = (order_type_reg == T_NEW) &&
                   (((side_reg == BID) && (price_reg >= best_ask_price)) ||
                    ((side_reg == ASK) && (price_reg <= best_bid_price)));
    wire cancel_empties_best = (order_type_reg == T_CANCEL) && own_emptied && (price_reg == own_best);

    // ---------------- current_state ----------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) current_state <= IDLE;
        else        current_state <= next_state;
    end

    assign ready = (current_state == IDLE);

    // ---------------- next state ----------------
    always_comb begin
        next_state = current_state;
        case (current_state)
            IDLE:        if (new_order) next_state = PROCESS;
            PROCESS:     next_state = in_range ? MATCH_CHECK : IDLE;
            MATCH_CHECK: begin
                if (quant_reg != 0 && crosses) next_state = FETCH;
                else                           next_state = UPDATE;
            end
            FETCH:       next_state = MATCH;
            MATCH:       next_state = contra_emptied ? SCAN : MATCH_CHECK;
            UPDATE:      next_state = cancel_empties_best ? SCAN : OUT;
            SCAN:        next_state = (!scan_hit_near && scan_hit_far) ? SCAN2 : scan_ret;
            SCAN2:       next_state = scan_ret;
            OUT:         next_state = IDLE;
            default:     next_state = IDLE;
        endcase
    end

    // ---------------- order capture / working registers ----------------
    always_ff @(posedge clk) begin
        if (current_state == IDLE && new_order) begin
            price_reg      <= price;
            quant_reg      <= quant;
            side_reg       <= side;
            order_type_reg <= order_type;
        end
        if (current_state == PROCESS) begin
            price_index <= price_reg - BASE_PRICE;
        end
        if (current_state == MATCH) begin
            quant_reg <= contra_emptied ? (quant_reg - contra_read) : 32'd0;
        end
        // scan setup
        if (current_state == MATCH && contra_emptied) begin
            scan_bid   <= (side_reg == ASK);      // an ASK consumed a bid level
            scan_start <= book_idx;
            scan_ret   <= MATCH_CHECK;
        end else if (current_state == UPDATE && cancel_empties_best) begin
            scan_bid   <= (side_reg == BID);
            scan_start <= price_index;
            scan_ret   <= OUT;
        end
        if (current_state == SCAN) scan_w <= far_w;
    end

    // ---------------- best bid / best ask ----------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            best_bid_price <= NO_BID;
            best_ask_price <= NO_ASK;
        end else begin
            case (current_state)
                UPDATE: if (order_type_reg == T_NEW && quant_reg != 0) begin
                    if (side_reg == BID && price_reg > best_bid_price) best_bid_price <= price_reg;
                    if (side_reg == ASK && price_reg < best_ask_price) best_ask_price <= price_reg;
                end
                SCAN: begin
                    if (scan_bid) begin
                        if (scan_hit_near)      best_bid_price <= BASE_PRICE + near_idx;
                        else if (!scan_hit_far) best_bid_price <= NO_BID;
                    end else begin
                        if (scan_hit_near)      best_ask_price <= BASE_PRICE + near_idx;
                        else if (!scan_hit_far) best_ask_price <= NO_ASK;
                    end
                end
                SCAN2: begin
                    if (scan_bid) best_bid_price <= BASE_PRICE + scan2_idx;
                    else          best_ask_price <= BASE_PRICE + scan2_idx;
                end
                default: ;
            endcase
        end
    end

    // ---------------- status / done ----------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            matched_reg    <= 1'b0;
            status_output  <= 2'b00;
            order_done     <= 1'b0;
            order_rejected <= 1'b0;
        end else begin
            order_done     <= 1'b0;
            order_rejected <= 1'b0;
            if (current_state == PROCESS) begin
                matched_reg <= 1'b0;
                if (!in_range) begin
                    order_done     <= 1'b1;
                    order_rejected <= 1'b1;
                end
            end
            if (current_state == MATCH) matched_reg <= 1'b1;
            if (current_state == OUT) begin
                order_done <= 1'b1;
                if (order_type_reg == T_CANCEL)  status_output <= 2'b11; // cancel processed
                else if (!matched_reg)           status_output <= 2'b00; // rested untouched
                else if (quant_reg > 0)          status_output <= 2'b01; // partially filled
                else                             status_output <= 2'b10; // fully filled
            end
        end
    end

    // ---------------- book address ----------------
    always_comb begin
        if (current_state == FETCH || current_state == MATCH)
            book_idx = (side_reg == BID) ? (best_ask_price - BASE_PRICE)    // BID crosses: best ask level
                                         : (best_bid_price - BASE_PRICE);   // ASK crosses: best bid level
        else
            book_idx = price_index;                                         // the order's own level
    end

    // ---------------- book writes ----------------
    logic        bid_we, ask_we;
    logic [31:0] bid_wdata, ask_wdata;
    always_comb begin
        bid_we = 1'b0; ask_we = 1'b0;
        bid_wdata = 32'd0; ask_wdata = 32'd0;
        if (current_state == MATCH) begin
            if (side_reg == BID) begin
                ask_we    = 1'b1;
                ask_wdata = contra_emptied ? 32'd0 : (ask_book_read - quant_reg);
            end else begin
                bid_we    = 1'b1;
                bid_wdata = contra_emptied ? 32'd0 : (bid_book_read - quant_reg);
            end
        end else if (current_state == UPDATE) begin
            if (order_type_reg == T_NEW && quant_reg != 0) begin
                if (side_reg == BID) begin bid_we = 1'b1; bid_wdata = bid_book_read + quant_reg; end
                else                 begin ask_we = 1'b1; ask_wdata = ask_book_read + quant_reg; end
            end else if (order_type_reg == T_CANCEL) begin
                if (side_reg == BID) begin bid_we = 1'b1; bid_wdata = own_emptied ? 32'd0 : (bid_book_read - quant_reg); end
                else                 begin ask_we = 1'b1; ask_wdata = own_emptied ? 32'd0 : (ask_book_read - quant_reg); end
            end
        end
    end

    // BRAM: write + unconditional registered read (Vivado BRAM template)
    always_ff @(posedge clk) begin
        if (bid_we) bid_book[book_idx] <= bid_wdata;
        bid_book_read <= bid_book[book_idx];
    end
    always_ff @(posedge clk) begin
        if (ask_we) ask_book[book_idx] <= ask_wdata;
        ask_book_read <= ask_book[book_idx];
    end

    // Occupancy bitmaps follow every book write
    wire [7:0] ow = book_idx[13:6];
    wire [5:0] ob = book_idx[5:0];
    logic [63:0] bid_occ_new, ask_occ_new;
    always_comb begin
        bid_occ_new = bid_occ[ow];
        bid_occ_new[ob] = (bid_wdata != 0);
        ask_occ_new = ask_occ[ow];
        ask_occ_new[ob] = (ask_wdata != 0);
    end
    always_ff @(posedge clk) begin
        if (bid_we) begin
            bid_occ[ow] <= bid_occ_new;
            bid_sum[ow] <= (bid_occ_new != 0);
        end
        if (ask_we) begin
            ask_occ[ow] <= ask_occ_new;
            ask_sum[ow] <= (ask_occ_new != 0);
        end
    end

endmodule
