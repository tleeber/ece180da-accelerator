// =============================================================================
// accelerator_top.sv -- TOP LEVEL of the CNN accelerator
//
// Task:       Owns the CSR handshake (activate -> done/error), validates the
//             job (length == 784, image offset in range), runs the layers in
//             order (conv1, pool1, conv2, pool2, fc), holds the ACT_A / ACT_B /
//             RES memories, and writes the result block (logits, digit, MAGIC
//             written LAST). Muxes the shared memory ports between engines.
// Key ports:  clk_i, rst_ni (active low), csr (csr_accelerator_if.accelerator),
//             xmem (cnn_mem_if.accelerator), dbg_busy_o, dbg_cycles_o
//             (+ acc_debug_if once the instructors publish it)
// Depends on: conv_engine (x2), pool_engine (x2), fc_engine
// Tested by:  tb/tb_handshake.sv (CSR protocol), tb/tb_top.sv (all six vectors)
// Status:     NOT STARTED
// See also:   accel/DESIGN.md sections 4, 7
// =============================================================================
