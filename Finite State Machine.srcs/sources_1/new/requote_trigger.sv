`timescale 1ns / 1ps
module requote_trigger(
    input logic clk,
    input logic rst,
    input logic [31:0] best_bid_price,
    input logic [31:0] best_ask_price,
    output logic requote
);

    logic [31:0] prev_bid;
    logic [31:0] prev_ask;

    always_ff @(posedge clk) begin
        if (rst) begin
            prev_bid <= 32'h0;
            prev_ask <= 32'hFFFFFFFF;
            requote <= 1'b0;
        end else begin
            requote <= (best_bid_price != prev_bid) || (best_ask_price != prev_ask);
            prev_bid <= best_bid_price;
            prev_ask <= best_ask_price;
        end
    end
endmodule