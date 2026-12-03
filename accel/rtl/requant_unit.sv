// =============================================================================
// requant_unit.sv -- bias, shift, ReLU and clamp (purely combinational)
//
// Task:       t = sum_i + bias_i. If t < 0 the output is 0 (ReLU). Otherwise
//             shift right by shift_i (plain arithmetic shift, NO rounding) and
//             clamp to 255. Converts a 32-bit sum to an unsigned activation byte.
// Key ports:  sum_i[31:0] (signed), bias_i[31:0] (signed), shift_i[4:0],
//             byte_o[7:0]
// Depends on: nothing
// Used by:    conv_engine
// Tested by:  tb/tb_requant.sv
// Status:     IN PROGRESS (v1)
// See also:   accel/DESIGN.md section 6
// =============================================================================

module requant_unit (
    input  logic signed [31:0] sum_i,    // total from a MAC lane (can be negative)
    input  logic signed [31:0] bias_i,   // per-filter bias, added to the total
    input  logic        [4:0]  shift_i,  // how many bits to shift right (scales the total down)
    output logic        [7:0]  byte_o    // finished activation: one unsigned byte, 0..255
);
    // No clock in this module: purely combinational, the output follows the inputs.
    // Step 1: add the bias
    wire signed [31:0] t = sum_i + bias_i;

    // Step 2: arithmetic shift right = divide by 2^shift_i, fraction dropped (no rounding)
    wire [31:0] shifted = t >>> shift_i;

    // Step 3: choose the output. Order matters: negative first, then too big, then pass through.
    always_comb begin
        if(t < 0) begin
            byte_o = '0;                 // ReLU: a negative total becomes 0
        end else if (shifted > 8'd255) begin
            byte_o = 8'd255;             // clamp: too big becomes 255 (saturate)
        end else begin
            byte_o = shifted[7:0];       // fits in a byte: keep the low 8 bits
        end
    end
endmodule
