`timescale 1ns / 1ps
// 8N1 UART transmitter.
module uart_tx #(
    parameter int CLKS_PER_BIT = 108   // 100 MHz / 921600 baud
) (
    input  logic       clk,
    input  logic       rst,
    input  logic       start,   // pulse with data when !busy
    input  logic [7:0] data,
    output logic       busy,
    output logic       tx
);
    logic [9:0]  shreg;      // {stop, data[7:0], start}
    logic [3:0]  bits_left;
    logic [$clog2(CLKS_PER_BIT)-1:0] baud_cnt;

    assign busy = (bits_left != 0);

    always_ff @(posedge clk) begin
        if (rst) begin
            tx        <= 1'b1;
            shreg     <= '1;
            bits_left <= 0;
            baud_cnt  <= 0;
        end else if (!busy) begin
            tx <= 1'b1;
            if (start) begin
                shreg     <= {1'b1, data, 1'b0};
                bits_left <= 4'd10;
                baud_cnt  <= 0;
            end
        end else begin
            tx <= shreg[0];
            if (baud_cnt == CLKS_PER_BIT-1) begin
                baud_cnt  <= 0;
                shreg     <= {1'b1, shreg[9:1]};
                bits_left <= bits_left - 1;
            end else begin
                baud_cnt <= baud_cnt + 1;
            end
        end
    end
endmodule
