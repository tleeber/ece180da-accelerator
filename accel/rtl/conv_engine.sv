// =============================================================================
// conv_engine.sv -- one convolution layer (instantiated twice: conv1, conv2)
//
// Task:       For every output (row, col, channel): read K*K*IN_C pixels and
//             weights, accumulate with mac_lane, then add bias, shift right,
//             ReLU, clamp to 255 (requant_unit) and write one byte to the
//             destination buffer. Pulses done_o after the last output.
// Parameters: IN_W, IN_C, OUT_W, OUT_C, K, WGT_BASE, BIAS_WORD, SHIFT_WORD
//             conv1: 28,1,24,3,5, 0x00, 4, 2     conv2: 12,3,8,3,5, 0x80, 7, 3
// Key ports:  start_i/done_o (1-cycle pulses), src/wgt/par read ports,
//             dst_addr_o/dst_wdata_o/dst_we_o write port
// Depends on: mac_lane, requant_unit
// Used by:    accelerator_top
// Tested by:  tb/tb_conv1.sv (vs golden_a1), tb/tb_conv2.sv (vs golden_a2)
// Status:     v1 done (untested) by Yash
// See also:   accel/DESIGN.md sections 5, 6, 8
// =============================================================================

module conv_engine # (
    parameter int unsigned IN_W = 28,
    parameter int unsigned IN_C = 1,
    parameter int unsigned OUT_W = 24,
    parameter int unsigned OUT_C = 3,
    parameter int unsigned K = 5,
    parameter int unsigned WGT_BASE = 'h00,
    parameter int unsigned BIAS_WORD = 4,
    parameter int unsigned SHIFT_WORD = 2
) (
    input logic clk_i,
    input logic rst_ni,
    input logic start_i,
    output logic done_o,
    output logic busy_o,

    output logic [10:0] src_addr_o,
    input logic [7:0] src_rdata_i,

    output logic [9:0] wgt_addr_o,
    input logic [7:0] wgt_rdata_i,

    output logic [4:0] par_addr_o,
    input logic [31:0] par_rdata_i,

    output logic [10:0] dst_addr_o,
    output logic [7:0] dst_wdata_o,
    output logic dst_we_o
);

    localparam int OUT_W_BITS = (OUT_W > 1) ? $clog2(OUT_W) : 1;
    localparam int OUT_C_BITS = (OUT_C > 1) ? $clog2(OUT_C) : 1;
    localparam int K_BITS = (K > 1) ? $clog2(K) : 1;
    localparam int IN_C_BITS = (IN_C > 1) ? $clog2(IN_C) : 1;
    localparam int OUTPUT_BITS = $clog2(OUT_W * OUT_W * OUT_C + 1);

    logic [OUT_W_BITS-1:0] oy_q;
    logic [OUT_W_BITS-1:0] ox_q;
    logic [OUT_C_BITS-1:0] oc_q;
    logic [OUT_W_BITS-1:0] wr_oy_q;
    logic [OUT_W_BITS-1:0] wr_ox_q;
    logic [OUT_C_BITS-1:0] wr_oc_q;
    logic [K_BITS-1:0] ky_q;
    logic [K_BITS-1:0] kx_q;
    logic [IN_C_BITS-1:0] ic_q;

    logic signed [31:0] bias_q [OUT_C];
    logic [OUT_C_BITS-1:0] bias_idx_q;
    logic [4:0] shift_q;

    logic [OUTPUT_BITS-1:0] pending_q;

    logic mac_valid;
    logic mac_first;
    logic mac_last;
    logic signed [31:0] mac_sum;
    logic mac_sum_valid;

    logic [7:0] requant_byte;

    typedef enum logic [2:0] {  
        S_IDLE,
        S_LOAD_SHIFT,
        S_LOAD_BIAS,
        S_MAC,
        S_DRAIN,
        S_DONE
    } state_t;
    state_t state;

    mac_lane mac (
        .clk_i(clk_i),
        .rst_ni(rst_ni),
        .valid_i(mac_valid),
        .first_i(mac_first),
        .last_i(mac_last),
        .pix_i(src_rdata_i),
        .wgt_i(wgt_rdata_i),
        .acc_o(mac_sum),
        .sum_valid_o(mac_sum_valid)
    );

    requant_unit req(
        .sum_i(mac_sum),
        .bias_i(bias_q[wr_oc_q]),
        .shift_i(shift_q),
        .byte_o(requant_byte)
    );

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if(!rst_ni) begin
            state <= S_IDLE;
            oy_q <= '0;
            ox_q <= '0;
            oc_q <= '0;

            wr_oy_q <= '0;
            wr_ox_q <= '0;
            wr_oc_q <= '0;

            ky_q <= '0;
            kx_q <= '0;
            ic_q <= '0;

            pending_q <= '0;

            bias_q  <= '{default: '0};
            bias_idx_q  <= '0;
            shift_q <= '0;
        end
        else begin
            case (state)
                S_IDLE: begin
                    if(start_i) begin
                        oy_q <= '0;
                        ox_q <= '0;
                        oc_q <= '0;

                        wr_oy_q <= '0;
                        wr_ox_q <= '0;
                        wr_oc_q <= '0;

                        ky_q <= '0;
                        kx_q <= '0;
                        ic_q <= '0;

                        pending_q <= '0;

                        bias_q  <= '{default: '0};
                        bias_idx_q  <= '0;
                        shift_q <= '0;

                        state <= S_LOAD_SHIFT;
                    end
                end
                S_LOAD_SHIFT: begin
                    shift_q <= par_rdata_i[4:0];
                    state <= S_LOAD_BIAS;
                end
                S_LOAD_BIAS: begin
                    bias_q[bias_idx_q] <= par_rdata_i[31:0];
                    if(bias_idx_q < OUT_C_BITS'(OUT_C - 1)) bias_idx_q <= bias_idx_q + 1'b1;
                    else state <= S_MAC;
                end
                S_MAC: begin
                    if(mac_last) begin
                        ky_q <= '0;
                        kx_q <= '0;
                        ic_q <= '0;
                        if(oc_q == OUT_C_BITS'(OUT_C - 1) && ox_q == OUT_W_BITS'(OUT_W - 1) && oy_q == OUT_W_BITS'(OUT_W - 1)) state <= S_DRAIN;
                        else if (oc_q < OUT_C_BITS'(OUT_C - 1)) begin
                            oc_q <= oc_q + 1'b1;
                        end
                        else if (ox_q < OUT_W_BITS'(OUT_W - 1)) begin
                            ox_q <= ox_q + 1'b1;
                            oc_q <= '0;
                        end
                        else if (oy_q < OUT_W_BITS'(OUT_W - 1)) begin
                            oy_q <= oy_q + 1'b1;
                            ox_q <= '0;
                            oc_q <= '0;
                        end
                    end
                    else if (IN_C > 1 && int'(ic_q) < IN_C - 1) ic_q <= ic_q + 1'b1;
                    else if (kx_q < K_BITS'(K - 1)) begin
                        kx_q <= kx_q + 1'b1;
                        ic_q <= '0;
                    end
                    else if (ky_q < K_BITS'(K - 1)) begin
                        ky_q <= ky_q + 1'b1;
                        kx_q <= '0;
                        ic_q <= '0;
                    end
                end
                S_DRAIN: begin
                    if(pending_q == '0) begin 
                        state <= S_DONE;
                    end
                end
                S_DONE: state <= S_IDLE;
                default: state <= S_IDLE;
            endcase

            if(dst_we_o) begin
                if (wr_oc_q < OUT_C_BITS'(OUT_C - 1)) begin
                    wr_oc_q <= wr_oc_q + 1'b1;
                end
                else if (wr_ox_q < OUT_W_BITS'(OUT_W - 1)) begin
                    wr_ox_q <= wr_ox_q + 1'b1;
                    wr_oc_q <= '0;
                end
                else if (wr_oy_q < OUT_W_BITS'(OUT_W - 1)) begin
                    wr_oy_q <= wr_oy_q + 1'b1;
                    wr_ox_q <= '0;
                    wr_oc_q <= '0;
                end
            end

            if(mac_last && !dst_we_o) pending_q <= pending_q + 1'b1;
            else if(!mac_last && dst_we_o) pending_q <= pending_q - 1'b1;

        end
    end

    assign src_addr_o = 11'(((int'(oy_q) + int'(ky_q)) * IN_W + (int'(ox_q) + int'(kx_q))) * IN_C + int'(ic_q));
    assign wgt_addr_o = 10'(WGT_BASE + ((int'(oc_q) * K + int'(ky_q)) * K + int'(kx_q)) * IN_C + int'(ic_q));
    assign dst_addr_o = 11'((int'(wr_oy_q) * OUT_W + int'(wr_ox_q)) * OUT_C + int'(wr_oc_q));

    assign mac_valid = (state == S_MAC);
    assign mac_first = (state == S_MAC) && (ky_q == 0) && (kx_q == 0) && (ic_q == 0);
    assign mac_last = (state == S_MAC) && (ky_q == K_BITS'(K - 1)) && (kx_q == K_BITS'(K - 1)) && (ic_q == IN_C_BITS'(IN_C - 1));

    assign par_addr_o = (state == S_LOAD_SHIFT) ? 5'(SHIFT_WORD) : 5'(BIAS_WORD + int'(bias_idx_q));

    assign dst_wdata_o = requant_byte;
    assign dst_we_o = mac_sum_valid;

    assign busy_o = (state != S_IDLE);
    assign done_o = (state == S_DONE);


endmodule
