// =============================================================================
// tb_conv2.sv -- test for conv_engine configured as conv2
//
// Task:       Preload a source array with golden_p1.hex (pool1's output, so
//             conv2 can be tested without pool1), run conv_engine with the
//             conv2 parameters (IN_W=12, IN_C=3, OUT_W=8, OUT_C=3, WGT_BASE=
//             0x80, BIAS_WORD=7, SHIFT_WORD=3) and compare every written byte
//             with golden_a2.hex (192 values). Copy tb_conv1.sv as a start:
//             replace the image connection with the source array.
// Run:        sh accel/run.sh tb_conv2
// Prints:     per-vector ok/FAIL with the index, (oy, ox, oc), got, expected
// Status:     NOT STARTED
// =============================================================================
