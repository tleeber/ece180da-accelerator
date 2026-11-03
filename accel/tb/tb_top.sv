// =============================================================================
// tb_top.sv -- end-to-end test of accelerator_top
//
// Task:       For each of the six vectors (v0_box ... v5_offset; v5 uses image
//             offset 0x400): load the external memories, run a full job through
//             the CSR interface, then compare the 16-word result block
//             (10 logits, digit, MAGIC, zeros) with expected.hex. Also records
//             the cycle count. Add layer-by-layer checks of ACT_A / ACT_B
//             against golden_*.hex while debugging.
// Run:        sh accel/run.sh tb_top
// Prints:     per-vector ok/FAIL with cycles, then ACCEL PASS or ACCEL FAIL
// Status:     NOT STARTED
// =============================================================================
