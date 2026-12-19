`timescale 1ns / 1ps

module udp_parser #(
    // Only datagrams addressed to this UDP destination port are forwarded.
    // Everything else (mDNS, LLMNR, SSDP, NetBIOS, DHCP... any host chatter
    // on the link) is dropped so it can never be decoded as an order.
    parameter logic [15:0] DST_PORT = 16'd12346
) (
    input logic clk,
    input logic rst,

    input logic ip_valid,
    input logic [7:0] ip_byte,
    input logic ip_first,
    input logic ip_last,
    input logic ip_crc_valid,
    output logic udp_valid,
    output logic [7:0] udp_byte,
    output logic udp_first,
    output logic udp_last,
    output logic udp_crc_valid
    );

    localparam int UDP_HEADER_LEN = 8;
    localparam int DST_PORT_HI_IDX = 2;
    localparam int DST_PORT_LO_IDX = 3;

    logic [15:0] byte_idx_reg;
    logic [15:0] current_byte_idx;
    assign current_byte_idx = ip_first? 16'd0 : byte_idx_reg;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            byte_idx_reg <= 16'd0;
        end else if (ip_valid) begin
            byte_idx_reg <= ip_first ? 16'd1 : (byte_idx_reg + 16'd1);
        end
    end

    // Destination-port filter: port_ok is decided at header byte 3, well before
    // the first payload byte (byte 8), and held until the next datagram starts.
    logic [7:0] dst_port_hi;
    logic       port_ok;
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            dst_port_hi <= 8'd0;
            port_ok     <= 1'b0;
        end else if (ip_valid) begin
            if (ip_first)
                port_ok <= 1'b0;
            else if (current_byte_idx == DST_PORT_HI_IDX)
                dst_port_hi <= ip_byte;
            else if (current_byte_idx == DST_PORT_LO_IDX)
                port_ok <= ({dst_port_hi, ip_byte} == DST_PORT);
        end
    end

    assign udp_valid = ip_valid && port_ok && (current_byte_idx >= UDP_HEADER_LEN);
    assign udp_byte = ip_byte;
    assign udp_first = udp_valid && (current_byte_idx == UDP_HEADER_LEN);
    assign udp_last = udp_valid && ip_last;
    assign udp_crc_valid = ip_crc_valid && port_ok;

endmodule
