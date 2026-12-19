`timescale 1ns / 1ps

module ipv4_parser(
    input logic clk,
    input logic rst,
    //eth_mac outputs, ipv4_parser inputs
    input logic rx_valid,
    input logic [7:0] rx_byte,
    input logic rx_first,
    input logic rx_last,
    input logic rx_crc_valid,
    //ipv4 outputs, udp_parser inpus
    output logic ip_valid,
    output logic [7:0] ip_byte,
    output logic ip_first,
    output logic ip_last,
    output logic ip_crc_valid,
    output logic frame_error
);

    localparam int ETHERTYPE_HI_IDX = 12;
    localparam int ETHERTYPE_LO_IDX = 13;
    localparam int PROTOCOL_IDX = 23;
    localparam int ETH_IPV4_HEADER_LEN = 34;


    logic [15:0] byte_idx_reg;
    logic [15:0] current_byte_idx;
    assign current_byte_idx = rx_first? 16'd0 : byte_idx_reg;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            byte_idx_reg <= 16'd0;
        end else if (rx_valid) begin
            byte_idx_reg <= rx_first ? 16'd1 : (byte_idx_reg + 16'd1);
        end
    end 

    logic [7:0] ethertype_hi;
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            ethertype_hi <= 8'd0;
        end else if (rx_valid && current_byte_idx == ETHERTYPE_HI_IDX) begin
            ethertype_hi <= rx_byte;
        end
    end

    logic frame_ok;
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            frame_ok <= 1'b0;
            frame_error <= 1'b0;
        end else begin
            frame_error <= 1'b0;


            if (rx_valid) begin
                if (rx_first) begin
                    frame_ok <= 1'b1;
                end else if (current_byte_idx == ETHERTYPE_LO_IDX) begin
                    if ({ethertype_hi, rx_byte} != 16'h0800) begin
                        frame_ok <= 1'b0;
                        frame_error <= 1'b1;
                    end
                end else if (current_byte_idx == PROTOCOL_IDX) begin
                    // only judge the protocol of frames still considered IPv4,
                    // so a non-IPv4 frame raises frame_error exactly once
                    if (frame_ok && rx_byte != 8'h11) begin
                        frame_ok <= 1'b0;
                        frame_error <= 1'b1;
                    end
                end else if (rx_last && (current_byte_idx < (ETH_IPV4_HEADER_LEN - 1))) begin
                    if (frame_ok) begin
                        frame_ok <= 1'b0;
                        frame_error <= 1'b1;
                    end
                end
            end
        end
    end



    assign ip_valid = rx_valid && frame_ok && (current_byte_idx >= ETH_IPV4_HEADER_LEN);
    assign ip_byte = rx_byte;
    assign ip_first = ip_valid && (current_byte_idx == ETH_IPV4_HEADER_LEN);
    assign ip_last = ip_valid && rx_last;
    assign ip_crc_valid = rx_crc_valid && frame_ok;

endmodule