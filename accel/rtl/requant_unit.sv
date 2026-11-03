// =============================================================================
// requant_unit.sv -- bias, shift, ReLU and clamp (purely combinational)
//
// Task:       t = sum_i + bias_i. If t < 0 the output is 0 (ReLU). Otherwise
//             shift right by shift_i (plain arithmetic shift, NO rounding) and
//             clamp to 255. Converts a 32-bit sum to an unsigned activation byte.
// Key ports:  sum_i[31:0] (signed), bias_i[31:0] (signed), shift_i[4:0],
//             byte_o[7:0]
// Depends on: nothing
// Used by:    conv_engine
// Tested by:  tb/tb_requant.sv
// Status:     NOT STARTED
// See also:   accel/DESIGN.md section 6
// =============================================================================
