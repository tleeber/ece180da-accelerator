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
// Status:     NOT STARTED
// See also:   accel/DESIGN.md sections 5, 6, 8
// =============================================================================
