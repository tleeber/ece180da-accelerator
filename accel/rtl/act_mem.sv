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
    parameter int unsigned DEPTH = 2048,      // number of words (slots)
    parameter int unsigned WORD_BYTES = 1     // bytes per word: 1, or 3 (one pixel's 3 channels)
) (
    input  logic clk_i,
    input  logic [$clog2(DEPTH)-1:0] raddr_i,   // which word to read
    output logic [WORD_BYTES*8-1:0] rdata_o,    // that word
    input  logic [$clog2(DEPTH)-1:0] waddr_i,   // which word to write
    input  logic [WORD_BYTES*8-1:0] wdata_i,    // the new contents
    input  logic we_i,
    input  logic [WORD_BYTES-1:0] wbe_i         // byte enables: one bit per byte of the word
);
    // Build-time check: stops compilation if WORD_BYTES is anything other than 1 or 3.
    if (!(WORD_BYTES == 1 || WORD_BYTES == 3)) begin : chk_word
        $error("act_mem: WORD_BYTES must be 1 or 3, got %0d", WORD_BYTES);
    end

    // storage: array of DEPTH words.
    logic [WORD_BYTES*8-1:0] mem [DEPTH];

    assign rdata_o = mem[raddr_i];

    // happens only on the clock edge, and only for the bytes whose enable bit is set
    always_ff @(posedge clk_i) begin
        if (we_i) begin
            for (int b = 0; b < WORD_BYTES; b++) begin
                // b*8 +: 8 means "8 bits starting at bit b*8", i.e. byte b
                if (wbe_i[b]) mem[waddr_i][b*8 +: 8] <= wdata_i[b*8 +: 8];
            end
        end
    end
endmodule
