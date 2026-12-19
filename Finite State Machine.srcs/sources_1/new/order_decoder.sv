`timescale 1ns / 1ps

module order_decoder(
    input logic clk,
    input logic rst,
    input logic udp_valid,
    input logic [7:0] udp_byte,
    input logic udp_first,
    input logic udp_last,
    input logic udp_crc_valid,
    output logic new_order,
    output logic [31:0] price,
    output logic [31:0] quant,
    output logic side,
    output logic [1:0] order_type
);

    localparam int SIDE_IDX = 0;
    localparam int ORDER_TYPE_IDX = 1;
    localparam int PRICE_IDX = 2;
    localparam int QUANT_IDX = 6;
    localparam int ORDER_LEN = 10;

    logic [15:0] byte_idx_reg;
    logic [15:0] current_byte_idx;
    assign current_byte_idx = udp_first ? 16'd0 : byte_idx_reg;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            byte_idx_reg <= 16'd0;
        end else if (udp_valid) begin
            byte_idx_reg <= udp_first ? 16'd1 : (byte_idx_reg + 16'd1);
        end
    end



    // Minimum-size Ethernet frames are padded to 60 bytes, so the 10-byte order
    // is usually followed by padding. Track whether all ORDER_LEN bytes have been
    // captured, and commit on the frame's last byte (where the CRC verdict lands).
    logic have_full_order;
    logic order_complete;
    assign order_complete = have_full_order || (current_byte_idx == ORDER_LEN-1);

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            have_full_order <= 1'b0;
        end else if (udp_valid) begin
            if (udp_last)
                have_full_order <= 1'b0;
            else if (udp_first)
                have_full_order <= 1'b0;
            else if (current_byte_idx == ORDER_LEN-1)
                have_full_order <= 1'b1;
        end
    end

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            price      <= 32'd0;
            quant      <= 32'd0;
            side       <= 1'b0;
            order_type <= 2'b00;
            new_order  <= 1'b0;
        end else begin
            new_order <= 1'b0; // default: one-shot, clears unless set below

            if (udp_valid) begin
                case (current_byte_idx)
                    SIDE_IDX:       side             <= udp_byte[0];
                    ORDER_TYPE_IDX: order_type       <= udp_byte[1:0];
                    PRICE_IDX:      price[31:24]     <= udp_byte;
                    PRICE_IDX+1:    price[23:16]     <= udp_byte;
                    PRICE_IDX+2:    price[15:8]      <= udp_byte;
                    PRICE_IDX+3:    price[7:0]       <= udp_byte;
                    QUANT_IDX:      quant[31:24]     <= udp_byte;
                    QUANT_IDX+1:    quant[23:16]     <= udp_byte;
                    QUANT_IDX+2:    quant[15:8]      <= udp_byte;
                    QUANT_IDX+3:    quant[7:0]        <= udp_byte;
                endcase

                if (order_complete && udp_last) begin
                    new_order <= udp_crc_valid;
                end
            end 
        end
    end

endmodule