// =============================================================================
// act_mem.sv -- activation memory: one read port, one write port, byte enables
//
// Task:       Holds ACT_A or ACT_B. Read is combinational (same-cycle data, like
//             the memories the engines were written against). A write stores
//             only the byte lanes whose enable bit is set.
// Parameters: DEPTH (words), WORD_BYTES (1 today, 3 from Step 4)
// Used by:    accelerator_top (u_act_a, u_act_b)
// Tested by:  tb/tb_act_mem.sv, tb/tb_top.sv (reads u_act_*.mem directly)
// See also:   Accelerator Optimization Plan, Sections 5.7 and 11.7
// =============================================================================
module act_mem #(
    parameter int unsigned DEPTH = 2048,
    parameter int unsigned WORD_BYTES = 1
) (
    input  logic clk_i,
    input  logic [$clog2(DEPTH)-1:0] raddr_i,
    output logic [WORD_BYTES*8-1:0] rdata_o,
    input  logic [$clog2(DEPTH)-1:0] waddr_i,
    input  logic [WORD_BYTES*8-1:0] wdata_i,
    input  logic we_i,
    input  logic [WORD_BYTES-1:0] wbe_i
);
    if (!(WORD_BYTES == 1 || WORD_BYTES == 3)) begin : chk_word
        $error("act_mem: WORD_BYTES must be 1 or 3, got %0d", WORD_BYTES);
    end

    logic [WORD_BYTES*8-1:0] mem [DEPTH];

    assign rdata_o = mem[raddr_i];

    always_ff @(posedge clk_i) begin
        if (we_i) begin
            for (int b = 0; b < WORD_BYTES; b++) begin
                if (wbe_i[b]) mem[waddr_i][b*8 +: 8] <= wdata_i[b*8 +: 8];
            end
        end
    end
endmodule
