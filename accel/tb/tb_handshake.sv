// =============================================================================
// tb_handshake.sv -- CSR protocol tests for accelerator_top
//
// Task:       Test the activate/done/error handshake, ideally while the top is
//             still using a dummy compute step. Cases: (1) done stays high for
//             3+ cycles while activate is held; (2) done clears after activate
//             drops; (3) the same job twice; (4) length 123 raises error and
//             still completes, then a normal job works; (5) reset in the middle
//             of a job leaves done/error low and the next job completes;
//             (6) activate held high long after done does NOT restart the job
//             (dbg_busy_o rises once). Copy do_reset / run_job from the
//             instructors' OoOFinalProject-Files/tb/tb_accelerator.sv.
// Run:        sh accel/run.sh tb_handshake
// Prints:     ok/FAIL per case
// Status:     NOT STARTED
// =============================================================================
