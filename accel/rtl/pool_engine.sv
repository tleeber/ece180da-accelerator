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
// Status:     v1 done (untested) by Yash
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

    localparam int OUT_W_BITS = (OUT_W > 1) ? $clog2(OUT_W) : 1;
    localparam int C_BITS = (C > 1) ? $clog2(C) : 1;

    logic [OUT_W_BITS-1:0] oy_q;
    logic [OUT_W_BITS-1:0] ox_q;
    logic [C_BITS-1:0] oc_q;
    logic [7:0] max_q;
    logic [1:0] grid_count_q;
    logic dx;
    logic dy;
    
    typedef enum logic [1:0] { 
        S_IDLE,
        S_READ,
        S_WRITE,
        S_DONE
     } state_t;

     state_t state;

    assign dx = grid_count_q[0];
    assign dy = grid_count_q[1];

    assign src_addr_o = 11'(((2 * int'(oy_q) + int'(dy)) * IN_W + (2 * int'(ox_q) + int'(dx))) * C + int'(oc_q));
    assign dst_addr_o = 11'((int'(oy_q) * OUT_W + int'(ox_q)) * C + int'(oc_q));

    assign dst_wdata_o = max_q;
    assign dst_we_o = (state == S_WRITE);

    assign busy_o = (state != S_IDLE) && (state != S_DONE);
    assign done_o = (state == S_DONE);

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if(!rst_ni) begin
            state <= S_IDLE;
            oy_q <= '0;
            ox_q <= '0;
            oc_q <= '0;
            max_q <= '0;
            grid_count_q <= '0;
        end
        else begin
            case (state)
                S_IDLE: begin
                    if(start_i) begin
                        oy_q <= '0;
                        ox_q <= '0;
                        oc_q <= '0;
                        max_q <= '0;
                        grid_count_q <= '0; 
                        state <= S_READ;
                    end
                end
                S_READ: begin
                    if(grid_count_q == 2'b00) max_q <= src_rdata_i;
                    else if (src_rdata_i > max_q) max_q <= src_rdata_i;

                    if(grid_count_q == 2'b11) state <= S_WRITE;
                    else grid_count_q <= grid_count_q + 1'b1;
                end
                S_WRITE: begin
                    grid_count_q <= '0;
                    if(oc_q == C_BITS'(C - 1) && ox_q == OUT_W_BITS'(OUT_W - 1) && oy_q == OUT_W_BITS'(OUT_W - 1)) state <= S_DONE;
                    else if (oc_q < C_BITS'(C - 1)) begin
                        oc_q <= oc_q + 1'b1;
                        state <= S_READ;
                    end
                    else if (ox_q < OUT_W_BITS'(OUT_W - 1)) begin
                        ox_q <= ox_q + 1'b1;
                        oc_q <= '0;
                        state <= S_READ;
                    end
                    else if (oy_q < OUT_W_BITS'(OUT_W - 1)) begin
                        oy_q <= oy_q + 1'b1;
                        ox_q <= '0;
                        oc_q <= '0;
                        state <= S_READ;
                    end
                end
                S_DONE: state <= S_IDLE;
                default: state <= S_IDLE;
            endcase
        end
    end


endmodule
