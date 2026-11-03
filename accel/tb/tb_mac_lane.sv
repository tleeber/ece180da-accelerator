// =============================================================================
// tb_mac_lane.sv -- unit test for mac_lane
//
// Task:       Check mac_lane with directed taps (255 * -128, 255 * 127, zero,
//             one-tap output, 25-tap output) and ~1000 random outputs against
//             a behavioral sum. Also checks the timing: sum_valid_o must pulse
//             exactly 2 cycles after the tap that had last_i = 1.
// Run:        sh accel/run.sh tb_mac_lane       (top module must be tb_mac_lane)
// Prints:     PASS or FAIL with the first few mismatches
// Status:     NOT STARTED
// =============================================================================
