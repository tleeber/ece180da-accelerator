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
// Status:     NOT STARTED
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

endmodule
