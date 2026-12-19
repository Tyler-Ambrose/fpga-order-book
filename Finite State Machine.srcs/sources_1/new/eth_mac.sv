`timescale 1ns / 1ps

module eth_mac(
        output logic rx_valid,
        output logic [7:0] rx_byte,
        output logic rx_first,
        output logic rx_last,
        output logic rx_crc_valid,

        input logic ready,

        input logic RX_CLK,
        input logic RX_DV,
        input logic [3:0] RXD,
        input logic RX_ER,

        input logic rst
    );


    // Preamble/SFD are detected at nibble level: the MAC accepts any run of
    // >= 2 preamble nibbles (0x5) followed by the SFD's upper nibble (0xD), and
    // byte assembly is aligned to the SFD. This tolerates PHYs that shorten the
    // preamble or deliver an odd number of preamble nibbles.
    typedef enum logic [2:0] {
        IDLE,
        PREAMBLE,
        RECEIVE,
        CRC,
        DROP        // bad preamble/SFD or RX_ER: ignore until RX_DV drops
    } state_t;

    logic [7:0] current_byte;
    logic nibble_phase;
    logic [31:0] crc_reg;
    logic [2:0] preamble_count;
    logic [15:0] byte_count;
    logic new_byte;
    logic [7:0] byte_buffer [0:3];
    logic [2:0] buffer_count;
    logic        staged_valid;
    logic [7:0] staged_byte;
    logic        staged_first;
    logic       staged_valid_prev;

    state_t current_state;

    // Nibble -> byte assembly, only inside a frame body. nibble_phase restarts at
    // 0 on the nibble right after the SFD, so alignment never carries over
    // between frames.
    always_ff @(posedge RX_CLK) begin
        if (rst || RX_ER || !RX_DV || current_state != RECEIVE) begin
            new_byte <= 1'b0;
            nibble_phase <= 1'b0;
        end
        else begin
            if (nibble_phase == 1'b0) begin
                current_byte[3:0] <= RXD;
                nibble_phase <= 1'b1;
                new_byte <= 1'b0;
            end else begin
                current_byte[7:4] <= RXD;
                nibble_phase <= 1'b0;
                new_byte <= 1'b1;
            end
        end
    end
    
    always_ff @(posedge RX_CLK) begin
        if (rst) begin
            rx_valid <= 1'b0;
            rx_last  <= 1'b0;
            rx_first <= 1'b0;
            rx_crc_valid <= 1'b0;
            staged_valid <= 1'b0;
            staged_valid_prev <= 1'b0;
            preamble_count <= 0;
            current_state <= IDLE;
        end
        else begin
            // --- Stage 2: actually drive outputs, one cycle behind staging ---
            rx_valid <= staged_valid;
            staged_valid_prev <= staged_valid;
            rx_byte  <= staged_byte;
            rx_first <= staged_first;
            // rx_last / rx_crc_valid are one-cycle pulses, aligned with the
            // final rx_valid byte (set directly in RECEIVE at end of frame) so
            // downstream parsers can qualify the last byte with the CRC result.
            rx_last      <= 1'b0;
            rx_crc_valid <= 1'b0;

            staged_valid <= 1'b0;  // default; overridden below when a new candidate exists
            if (RX_ER) begin
                current_state  <= RX_DV ? DROP : IDLE;
                preamble_count <= 0;
            end else begin
                case (current_state)
                    IDLE: begin
                        if (RX_DV) begin
                            if (RXD == 4'h5) begin
                                current_state  <= PREAMBLE;
                                preamble_count <= 3'd1;
                            end else begin
                                current_state  <= DROP;   // frame didn't start with preamble
                            end
                        end
                    end

                    PREAMBLE: begin
                        if (!RX_DV) begin
                            current_state  <= IDLE;
                            preamble_count <= 0;
                        end else if (RXD == 4'h5) begin
                            if (preamble_count != 3'd7) preamble_count <= preamble_count + 1;
                        end else if (RXD == 4'hD && preamble_count >= 3'd2) begin
                            // SFD (0xD5: nibble 5 then D) found; next nibble is data
                            byte_count     <= 0;
                            buffer_count   <= 0;
                            crc_reg        <= 32'hFFFFFFFF;
                            preamble_count <= 0;
                            current_state  <= RECEIVE;
                        end else begin
                            current_state  <= DROP;
                            preamble_count <= 0;
                        end
                    end

                    DROP: begin
                        if (!RX_DV) current_state <= IDLE;
                    end

                    RECEIVE: begin
                        if (new_byte) begin
                            if (buffer_count == 4) begin
                                staged_byte  <= byte_buffer[0];
                                staged_valid <= 1'b1;
                                staged_first <= (byte_count == 0);
                                byte_count   <= byte_count + 1;
                                crc_reg      <= crc_next(crc_reg, byte_buffer[0]);
                            end else begin
                                buffer_count <= buffer_count + 1;
                            end
                            byte_buffer[0] <= byte_buffer[1];
                            byte_buffer[1] <= byte_buffer[2];
                            byte_buffer[2] <= byte_buffer[3];
                            byte_buffer[3] <= current_byte;
                        end
                        else if (RX_DV == 1'b0) begin
                            // End of frame: the last payload byte was staged on the
                            // previous cycle and appears on rx_valid next cycle, so
                            // drive rx_last / rx_crc_valid now to land on that same cycle.
                            // byte_buffer holds the FCS (sent LSB first).
                            current_state <= CRC;
                            rx_last       <= (byte_count != 0);
                            rx_crc_valid  <= (byte_count != 0) &&
                                             (~crc_reg == {byte_buffer[3], byte_buffer[2], byte_buffer[1], byte_buffer[0]});
                        end
                    end

                    CRC: begin
                        if (RX_DV == 1'b0) begin
                            current_state <= IDLE;
                        end
                    end
                endcase
            end
        end
    end
    function automatic logic [31:0] crc_next(input logic [31:0] crc_in,input logic [7:0] data);
        logic [31:0] c;
        c = crc_in ^ {24'h00, data};
        for (int j = 0; j < 8; j++) begin
            if (c[0])
                c = (c >> 1) ^ 32'hEDB88320;
            else
                c = c >> 1;
        end
        return c;
    endfunction
endmodule
