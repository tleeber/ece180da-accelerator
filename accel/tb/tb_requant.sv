// =============================================================================
// tb_requant.sv -- unit test for requant_unit
//
// Task:       Check requant_unit against directed cases (negative sum, exactly
//             255, exactly 256, huge values, shifts 4 through 8, a bias that
//             makes the sum negative) and ~1000 random cases compared with a
//             behavioral version written in this testbench.
// Run:        sh accel/run.sh tb_requant        (top module must be tb_requant)
// Prints:     PASS or FAIL with the first few mismatching inputs
// Status:     NOT STARTED
// =============================================================================
