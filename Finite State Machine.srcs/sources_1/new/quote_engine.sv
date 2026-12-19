`timescale 1ns / 1ps
module quote_engine #(
    parameter int SPREAD_CENTS = 10  // half-spread quoted either side of mid, in cents
) (
    input  logic [31:0] best_bid_price,
    input  logic [31:0] best_ask_price,
    output logic [31:0] mid_price,
    output logic [31:0] bid_quote_price,
    output logic [31:0] ask_quote_price,
    output logic        quote_valid
);

    localparam logic[31:0] NO_BID_SENTINEL = 32'h0;
    localparam logic[31:0] NO_ASK_SENTINEL = 32'hFFFFFFFF;

    always_comb begin
        if (best_bid_price == NO_BID_SENTINEL || best_ask_price == NO_ASK_SENTINEL) begin
            mid_price = 32'h0;
            bid_quote_price = 32'h0;
            ask_quote_price = 32'h0;
            quote_valid = 1'b0;
        end else begin
            mid_price = (best_bid_price + best_ask_price) >> 1;
            bid_quote_price = mid_price - SPREAD_CENTS;
            ask_quote_price = mid_price + SPREAD_CENTS;
            quote_valid = 1'b1;
        end
    end
endmodule

