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
