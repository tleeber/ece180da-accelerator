// =============================================================================
// fc_engine.sv -- fully connected layer (48 inputs -> 10 logits) and argmax
//
// Task:       For each of the 10 outputs: multiply-accumulate 48 activations
//             (from ACT_B) with 48 weights, add the bias (NO shift, NO clamp),
//             write the signed 32-bit logit to the result memory, and track the
//             largest logit (lowest index wins ties). Pulses done_o when all
//             10 logits are written; argmax_o is valid from then on.
// Key ports:  start_i/done_o, src/wgt/par read ports,
//             res_addr_o/res_wdata_o/res_we_o, argmax_o
// Depends on: mac_lane
// Used by:    accelerator_top
// Tested by:  tb/tb_fc.sv (vs expected.hex words 0-10)
// Status:     Started V1 (memory might be an issue here) Test bench still needed.
// See also:   accel/DESIGN.md sections 5, 6
// =============================================================================
module fc_engine (
    input  logic        clk_i, rst_ni, start_i,
    output logic        busy_o, done_o,
    output logic [10:0] src_addr_o,
    input  logic [7:0]  src_rdata_i,
    output logic [9:0]  wgt_addr_o,
    input  logic [7:0]  wgt_rdata_i,
    output logic [4:0]  par_addr_o,
    input  logic [31:0] par_rdata_i,
    output logic [3:0]  res_addr_o,
    output logic [31:0] res_wdata_o,
    output logic        res_we_o,
    output logic [3:0]  argmax_o
);
    import accelerator_pkg::*;

    //state machine
    typedef enum logic [2:0] {
        S_IDLE,
        S_LOAD_BIAS,
        S_MAC,
        S_WAIT_SUM,
        S_WRITE_LOGIT,
        S_DONE
    } state_t;

    state_t state_q;

    // Counters
    logic [3:0] digit_count_q;
    logic [5:0] input_count_q;

    logic signed [31:0] bias_q;
    logic signed [31:0] logit_q;

    // max score tracker
    logic signed [31:0] max_logit_q;
    logic [3:0] max_index_q;

    // MAC lane 
    logic mac_valid;
    logic mac_first;
    logic mac_last;

    logic signed [31:0] mac_sum;
    logic mac_sum_valid;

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

    always_ff @(posedge clk_i or negedge rst_ni) begin

    if (!rst_ni) begin
        state_q <= S_IDLE;

        digit_count_q <= 0;
        input_count_q <= 0;

        bias_q <= 0;
        logit_q <= 0;

        max_logit_q <= 32'sh80000000;
        max_index_q <= 0;
    end

    else begin
        case (state_q)

            S_IDLE: begin
                if (start_i) begin
                    digit_count_q <= 0;
                    input_count_q <= 0;

                    max_logit_q <= 32'sh80000000;
                    max_index_q <= 0;

                    state_q <= S_LOAD_BIAS;
                end
            end

            S_LOAD_BIAS: begin
                bias_q <= $signed(par_rdata_i);
                input_count_q <= 0;

                state_q <= S_MAC;
            end

            S_MAC: begin
                if (input_count_q == 47) begin
                    state_q <= S_WAIT_SUM;
                end
                else begin
                    input_count_q <= input_count_q + 1'b1;
                end
            end

            S_WAIT_SUM: begin
                if (mac_sum_valid) begin
                    logit_q <= mac_sum + bias_q;
                    state_q <= S_WRITE_LOGIT;
                end
            end

            S_WRITE_LOGIT: begin

                if (logit_q > max_logit_q) begin
                    max_logit_q <= logit_q;
                    max_index_q <= digit_count_q;
                end

                if (digit_count_q == 9) begin
                    state_q <= S_DONE;
                end
                else begin
                    digit_count_q <= digit_count_q + 1'b1;
                    input_count_q <= 0;

                    state_q <= S_LOAD_BIAS;
                end

            end

            S_DONE: begin
                state_q <= S_IDLE;
            end

            default: begin
                state_q <= S_IDLE;
            end

        endcase
    end
end

assign mac_valid = (state_q == S_MAC);

assign mac_first = (state_q == S_MAC) &&
                   (input_count_q == 0);

assign mac_last = (state_q == S_MAC) &&
                  (input_count_q == 47);
assign src_addr_o = input_count_q;

assign wgt_addr_o = WGT_FC_BASE
                  + (digit_count_q * FLAT)
                  + input_count_q;

assign par_addr_o = PAR_FC_B + digit_count_q;

// Result memory outputs
assign res_addr_o = RES_LOGIT + digit_count_q;
assign res_wdata_o = logit_q;
assign res_we_o = (state_q == S_WRITE_LOGIT);

// Argmax output
assign argmax_o = max_index_q;

// Status outputs
assign done_o = (state_q == S_DONE);

// busy_o stays high through the cycle of done_o (plan Section 11.4)
assign busy_o = (state_q != S_IDLE);

endmodule
