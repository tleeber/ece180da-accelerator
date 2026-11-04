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
// Status:     IN PROGRESS
// See also:   accel/DESIGN.md sections 4, 7
// =============================================================================
module accelerator_top (
    input  logic clk_i,
    input  logic rst_ni,
    csr_accelerator_if.accelerator csr,
    cnn_mem_if.accelerator         xmem,
    output logic        dbg_busy_o,
    output logic [31:0] dbg_cycles_o
);
    import accelerator_cnn_pkg::*;

    // PLACEHOLDERS
    assign xmem.img_addr = '0;
    assign xmem.wgt_addr = '0;
    assign xmem.par_addr = '0;

    typedef enum logic [2:0] { S_IDLE, S_CHECK, S_RUN, S_DONE, S_ERR_DONE } state_t;
    state_t state;

    // CSR VALUE COPIES AND CYCLE METRICS
    localparam int unsigned WORK_CYCLES = 3; // PLACEHOLDER, follow-up later

    logic [31:0] loc_q, len_q;
    logic [$clog2(WORK_CYCLES+1)-1:0] run_count;
    logic [31:0] num_cycles_q;

    // VALID TASK CHECK
    wire job_ok = (len_q == IMG_PIXELS) && (loc_q <= (IMG_MEM_BYTES - IMG_PIXELS));

    // FINITE STATE MACHINE
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state <= S_IDLE;
            loc_q <= '0;
            len_q <= '0;
            run_count <= '0;
            num_cycles_q <= '0;
        end else begin
            case (state)
                S_IDLE: if(csr.activate) begin
                    loc_q <= csr.memory_location;
                    len_q <= csr.length;
                    run_count <= 0;
                    num_cycles_q <= 0;
                    state <= S_CHECK;
                end
                S_RUN: begin
                    run_count <= run_count + 1'd1;
                    num_cycles_q <= num_cycles_q + 1'b1;
                    if(run_count == (WORK_CYCLES - 1)) state <= S_DONE;
                end
                S_CHECK: if(job_ok) begin
                    state <= S_RUN;
                end else begin
                    state <= S_ERR_DONE;
                end
                S_ERR_DONE, S_DONE: if(!csr.activate) state <= S_IDLE;
                default: state <= S_IDLE;
            endcase
        end

    end

    // CSR HANDSHAKE AND DEBUG METRICS
    assign csr.done = (state == S_DONE) || (state == S_ERR_DONE);
    assign csr.error = (state == S_ERR_DONE);
    assign dbg_busy_o = (state == S_RUN) || (state == S_CHECK);
    assign dbg_cycles_o = num_cycles_q;
endmodule