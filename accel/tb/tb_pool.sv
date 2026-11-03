// =============================================================================
// tb_pool.sv -- test for pool_engine (pool1 and pool2)
//
// Task:       pool1: preload a source array from golden_a1.hex, run pool_engine
//             (IN_W=24, OUT_W=12, C=3), compare writes with golden_p1.hex (432).
//             pool2: preload from golden_a2.hex, run pool_engine (IN_W=8,
//             OUT_W=4, C=3), compare with golden_p2.hex (48). All six vectors.
// Run:        sh accel/run.sh tb_pool
// Prints:     per-vector, per-layer ok/FAIL with the first mismatches
// Status:     NOT STARTED
// =============================================================================
