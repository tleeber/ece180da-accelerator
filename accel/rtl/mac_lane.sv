// =============================================================================
// mac_lane.sv -- one multiply-accumulate lane
//
// Task:       Multiply an UNSIGNED 8-bit pixel by a SIGNED 8-bit weight and add
//             to a 32-bit signed running total. first_i starts a new total
//             from 0; last_i marks the final tap and makes sum_valid_o pulse
//             when acc_o holds the finished sum.
// Timing:     tap presented in cycle t -> registered at end of t -> multiplied
//             and added in t+1 -> result visible in acc_o from t+2;
//             sum_valid_o is high in t+2 if that tap had last_i = 1.
// Key ports:  clk_i, rst_ni, valid_i, first_i, last_i, pix_i[7:0],
//             wgt_i[7:0] (signed), acc_o[31:0] (signed), sum_valid_o
// Depends on: nothing
// Used by:    conv_engine, fc_engine
// Tested by:  tb/tb_mac_lane.sv
// Status:     NOT STARTED
// See also:   accel/DESIGN.md sections 6, 8
// =============================================================================
