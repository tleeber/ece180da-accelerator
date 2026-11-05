// =============================================================================
// mac_lane.sv -- one multiply-accumulate lane
//
// Task:       Multiply an UNSIGNED 8-bit pixel by a SIGNED 8-bit weight and add
//             to a 32-bit signed running total. first_i starts a new total
//             from 0; last_i marks the final tap and makes sum_valid_o pulse
//             when acc_o holds the finished sum.
// Timing:     tap presented in cycle t -> registered at end of t -> multiplied
//             and added in t+1 -> result visible in acc_o from t+2;
//             sum_valid_o is high in t+2 if that tap had last_i = 1.
// Key ports:  clk_i, rst_ni, valid_i, first_i, last_i, pix_i[7:0],
//             wgt_i[7:0] (signed), acc_o[31:0] (signed), sum_valid_o
// Depends on: nothing
// Used by:    conv_engine, fc_engine
// Tested by:  tb/tb_mac_lane.sv
// Status:     DONE
// See also:   accel/DESIGN.md sections 6, 8
// =============================================================================
module mac_lane (
    input logic clk_i,
    input logic rst_ni,

    input logic valid_i,
    input logic first_i,
    input logic last_i,

    input logic [7:0] pix_i,
    input logic signed [7:0] wgt_i,

    output logic signed [31:0] acc_o,
    output logic sum_valid_o
);

logic [7:0] pix_q;
logic signed [7:0] wgt_q;

logic valid_q;
logic first_q;
logic last_q;

logic signed [15:0] product;
logic signed [31:0] product_ext;
logic signed [15:0] pix_ext;
logic signed [15:0] wgt_ext;

assign pix_ext = {8'b0, pix_q};
assign wgt_ext = {{8{wgt_q[7]}}, wgt_q};
assign product = pix_ext * wgt_ext;
assign product_ext = {{16{product[15]}}, product};


always_ff @(posedge clk_i or negedge rst_ni) begin
   if (!rst_ni) begin
        pix_q <= 0;
        wgt_q <= 0;

        valid_q <= 0;
        first_q <= 0;
        last_q <= 0;
   end 
   else begin //go from inputs to registers
        pix_q <= pix_i;
        wgt_q <= wgt_i;

        valid_q <= valid_i;
        first_q <= first_i;
        last_q <= last_i;
   end
end

always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
        acc_o <= 0;
        sum_valid_o <= 0;
    end
    else begin 
        sum_valid_o <= 0;//not ready yet
        if(valid_q) begin
            if(first_q) begin
                acc_o <= product_ext; //new product no previous acc_o
            end
            else begin
                acc_o <= acc_o + product_ext;
            end
            if (last_q) begin
                sum_valid_o <=1; //its done flag
            end
        end
    end
end
endmodule
