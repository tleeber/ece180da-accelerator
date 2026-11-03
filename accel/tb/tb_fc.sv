// =============================================================================
// tb_fc.sv -- test for fc_engine (fully connected layer + argmax)
//
// Task:       Preload the activation source array from golden_p2.hex (48
//             values), load weights and biases through cnn_ext_mem, run
//             fc_engine, then compare the ten 32-bit signed logits with words
//             0-9 of expected.hex and argmax_o with word 10. All six vectors.
// Run:        sh accel/run.sh tb_fc
// Prints:     per-vector ok/FAIL with logit index, got, expected
// Status:     NOT STARTED
// =============================================================================
