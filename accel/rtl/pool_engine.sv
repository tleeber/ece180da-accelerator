// =============================================================================
// pool_engine.sv -- 2x2 max pooling, stride 2 (instantiated twice: pool1, pool2)
//
// Task:       For every output (row, col, channel): read the four values of the
//             2x2 input block, keep the maximum, write one byte to the
//             destination buffer. Pulses done_o after the last output.
//             No weights, no MACs.
// Parameters: IN_W, OUT_W, C      pool1: 24,12,3     pool2: 8,4,3
// Key ports:  start_i/done_o (1-cycle pulses), src read port,
//             dst_addr_o/dst_wdata_o/dst_we_o write port
// Depends on: nothing
// Used by:    accelerator_top
// Tested by:  tb/tb_pool.sv (vs golden_p1 and golden_p2)
// Status:     NOT STARTED
// See also:   accel/DESIGN.md sections 5, 6
// =============================================================================

module pool_engine #(
    parameter int IN_W  = 24,       // pool1: 24, pool2: 8
    parameter int OUT_W = 12,       // pool1: 12, pool2: 4
    parameter int C     = 3
) (
    input  logic        clk_i, rst_ni, start_i,
    output logic        busy_o, done_o,
    output logic [10:0] src_addr_o,
    input  logic [7:0]  src_rdata_i,
    output logic [10:0] dst_addr_o,
    output logic [7:0]  dst_wdata_o,
    output logic        dst_we_o
);

endmodule
