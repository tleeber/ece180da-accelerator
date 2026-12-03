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
// Status:     Version 2 Completed. This it untested and depends on the engines to be written.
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
    import accel_cfg_pkg::*;
    cfg_check u_cfg_check();   // build-time knob checks (accel_cfg_pkg.sv)

    // 1. STATES
    typedef enum logic [3:0] { S_IDLE, S_CHECK, S_CLEAR_RES, S_LOADW, S_CONV1, S_POOL1, S_LDW2, S_CONV2, S_POOL2, S_LDWF, S_FC, S_WRITE_RES, S_DONE, S_ERR_DONE } state_t;
    state_t state, prev_state;
    wire entered = (state != prev_state);   // 1 on the first cycle of any new state

    // 2. JOB REGISTERS
    logic [31:0] loc_q, len_q;
    logic [31:0] num_cycles_q;
    logic [31:0] cnt_ldr, cnt_conv1, cnt_pool1, cnt_conv2, cnt_pool2, cnt_fc, cnt_hs; // cycle counters for layers
    logic [RES_ADDR_W-1:0] res_count;

    // length is exactly 784 pixels and the image fits inside the image memory if good
    wire job_ok = (len_q == IMG_PIXELS) && (loc_q <= (IMG_MEM_BYTES - IMG_PIXELS));

    logic wr_phase;
    logic [3:0] digit_q;

    // LOCAL MEMORY DECLARATIONS
    // Activation memories hold ACT_WORD_BYTES-byte words (1 = byte-wide, 3 = one pixel, all channels).
    localparam int WB      = ACT_WORD_BYTES;
    localparam int ACT_A_DEPTH = ACT_A_BYTES / WB;
    localparam int ACT_B_DEPTH = ACT_B_BYTES / WB;
    localparam int ACT_A_AW = $clog2(ACT_A_DEPTH);
    localparam int ACT_B_AW = $clog2(ACT_B_DEPTH);

    logic [ACT_A_AW-1:0] act_a_raddr, act_a_waddr;
    logic [WB*8-1:0] act_a_wdata, act_a_rdata;
    logic [WB-1:0] act_a_wbe;
    logic act_a_we;

    logic [ACT_B_AW-1:0] act_b_raddr, act_b_waddr;
    logic [WB*8-1:0] act_b_wdata, act_b_rdata;
    logic [WB-1:0] act_b_wbe;
    logic act_b_we;

    logic [RES_ADDR_W-1:0] res_waddr;
    logic [31:0] res_wdata;
    logic res_we;

    // busy = working: every state except IDLE, DONE and ERR_DONE
    wire busy = state inside {S_CHECK, S_CLEAR_RES, S_LOADW, S_CONV1, S_POOL1, S_LDW2, S_CONV2, S_POOL2, S_LDWF, S_FC, S_WRITE_RES};
    wire job_start = (state == S_IDLE) && csr.activate;

    // 3. ENGINE START/DONE SIGNALS
    logic conv1_done, pool1_done, conv2_done, pool2_done, fc_done;

    // Each engine's start is a one-cycle pulse on the first cycle of its state
    wire conv1_start = (state == S_CONV1) && entered;
    wire pool1_start = (state == S_POOL1) && entered;
    wire conv2_start = (state == S_CONV2) && entered;
    wire pool2_start = (state == S_POOL2) && entered;
    wire fc_start = (state == S_FC) && entered;

    logic [10:0] c1_src_addr, c1_dst_addr;
    logic [9:0]  c1_wgt_addr;
    logic [4:0]  c1_par_addr;
    logic [WB*8-1:0] c1_dst_wdata;
    logic [WB-1:0] c1_dst_be;
    logic c1_dst_we;

    logic [10:0] p1_src_addr, p1_dst_addr;
    logic [WB*8-1:0] p1_dst_wdata;
    logic p1_dst_we;

    logic [10:0] c2_src_addr, c2_dst_addr;
    logic [9:0]  c2_wgt_addr;
    logic [4:0]  c2_par_addr;
    logic [WB*8-1:0] c2_dst_wdata;
    logic [WB-1:0] c2_dst_be;
    logic c2_dst_we;

    logic [10:0] p2_src_addr, p2_dst_addr;
    logic [WB*8-1:0] p2_dst_wdata;
    logic p2_dst_we;

    logic [10:0] f_src_addr;
    logic [7:0]  f_src_rdata;     // one byte of an ACT_B word (fc_engine is still byte-wide)
    logic [9:0]  f_wgt_addr;
    logic [4:0]  f_par_addr;
    logic [3:0]  f_res_addr;
    logic [31:0] f_res_wdata;
    logic [3:0]  f_argmax;
    logic        f_res_we;

    // 3a. WEIGHT LOADER (on-chip copy of WGT and PARAM; engines read the copy)
    logic ldr_flush, ldr_req, ldr_busy;
    layer_e ldr_layer;
    logic [2:0] ldr_ready;
    logic [WGT_ADDR_W-1:0] ldr_wgt_addr;
    logic [FILT_PAR*TAP_PAR*8-1:0] ldr_wgt_rdata;
    logic [PARAM_ADDR_W-1:0] ldr_par_addr;
    logic [31:0] ldr_par_rdata;

    // Flush at the end of a good check; request conv1 on entering S_LOADW,
    // conv2 on entering S_CONV1, fc on entering S_CONV2.
    // Loader control: after a good check forget old weights; then request each layer's weights
    // one layer ahead, so they are copied while the previous layer is computing.
    assign ldr_flush = (state == S_CHECK) && job_ok;
    assign ldr_req   = entered && (state == S_LOADW || state == S_CONV1 || state == S_CONV2);
    assign ldr_layer = (state == S_LOADW) ? LAYER_CONV1 : (state == S_CONV1) ? LAYER_CONV2 : LAYER_FC;

    weight_loader u_ldr (
        .clk_i(clk_i), .rst_ni(rst_ni),
        .ldr_flush_i(ldr_flush), .ldr_req_i(ldr_req), .ldr_layer_i(ldr_layer),
        .ldr_busy_o(ldr_busy), .ldr_ready_o(ldr_ready),
        .wgt_addr_i(ldr_wgt_addr), .wgt_rdata_o(ldr_wgt_rdata),
        .par_addr_i(ldr_par_addr), .par_rdata_o(ldr_par_rdata),
        .ext_wgt_addr_o(xmem.wgt_addr), .ext_wgt_rdata_i(xmem.wgt_rdata),
        .ext_par_addr_o(xmem.par_addr), .ext_par_rdata_i(xmem.par_rdata)
    );

    conv_engine #(
        .IN_W(28), .IN_C(1), .OUT_W(24), .OUT_C(3), .K(5),
        .WGT_BASE(WGT_CONV1_BASE), .BIAS_WORD(PAR_CONV1_B), .SHIFT_WORD(PAR_SHIFT1)
    ) u_conv1 (   // conv1: reads the image from the course memory, writes act_mem A
        .clk_i(clk_i), .rst_ni(rst_ni), .start_i(conv1_start), .done_o(conv1_done), .busy_o(),
        .src_addr_o(c1_src_addr), .src_rdata_i({{(WB*8-8){1'b0}}, xmem.img_rdata}),   // IMG is one byte; zero-extend
        .wgt_addr_o(c1_wgt_addr), .wgt_rdata_i(ldr_wgt_rdata),
        .par_addr_o(c1_par_addr), .par_rdata_i(ldr_par_rdata),
        .dst_addr_o(c1_dst_addr), .dst_wdata_o(c1_dst_wdata), .dst_we_o(c1_dst_we), .dst_be_o(c1_dst_be)
    );

    pool_engine #(
        .IN_W(24), .OUT_W(12), .C(3)
    ) u_pool1 (   // pool1: reads A, writes B
        .clk_i(clk_i), .rst_ni(rst_ni), .start_i(pool1_start), .done_o(pool1_done), .busy_o(),
        .src_addr_o(p1_src_addr), .src_rdata_i(act_a_rdata),
        .dst_addr_o(p1_dst_addr), .dst_wdata_o(p1_dst_wdata), .dst_we_o(p1_dst_we)
    );

    conv_engine #(
        .IN_W(12), .IN_C(3), .OUT_W(8), .OUT_C(3), .K(5),
        .WGT_BASE(WGT_CONV2_BASE), .BIAS_WORD(PAR_CONV2_B), .SHIFT_WORD(PAR_SHIFT2)
    ) u_conv2 (   // conv2: reads B, writes A
        .clk_i(clk_i), .rst_ni(rst_ni), .start_i(conv2_start), .done_o(conv2_done), .busy_o(),
        .src_addr_o(c2_src_addr), .src_rdata_i(act_b_rdata),
        .wgt_addr_o(c2_wgt_addr), .wgt_rdata_i(ldr_wgt_rdata),
        .par_addr_o(c2_par_addr), .par_rdata_i(ldr_par_rdata),
        .dst_addr_o(c2_dst_addr), .dst_wdata_o(c2_dst_wdata), .dst_we_o(c2_dst_we), .dst_be_o(c2_dst_be)
    );

    pool_engine #(
        .IN_W(8), .OUT_W(4), .C(3)
    ) u_pool2 (   // pool2: reads A, writes B
        .clk_i(clk_i), .rst_ni(rst_ni), .start_i(pool2_start), .done_o(pool2_done), .busy_o(),
        .src_addr_o(p2_src_addr), .src_rdata_i(act_a_rdata),
        .dst_addr_o(p2_dst_addr), .dst_wdata_o(p2_dst_wdata), .dst_we_o(p2_dst_we)
    );

    fc_engine u_fc (   // FC: reads B one byte at a time, writes the 10 logits
        .clk_i(clk_i), .rst_ni(rst_ni), .start_i(fc_start), .done_o(fc_done), .busy_o(),
        .src_addr_o(f_src_addr), .src_rdata_i(f_src_rdata),
        .wgt_addr_o(f_wgt_addr), .wgt_rdata_i(ldr_wgt_rdata[7:0]),
        .par_addr_o(f_par_addr), .par_rdata_i(ldr_par_rdata),
        .res_addr_o(f_res_addr), .res_wdata_o(f_res_wdata), .res_we_o(f_res_we),
        .argmax_o(f_argmax)
    );
    
    // 4. INTERNAL MEMORIES
    logic [31:0] res [RES_WORDS];   // result block: 10 logits, digit, MAGIC marker, zeros

    act_mem #(.DEPTH(ACT_A_BYTES / ACT_WORD_BYTES), .WORD_BYTES(ACT_WORD_BYTES)) u_act_a (   // buffer A
        .clk_i(clk_i),
        .raddr_i(act_a_raddr), .rdata_o(act_a_rdata),
        .waddr_i(act_a_waddr), .wdata_i(act_a_wdata), .we_i(act_a_we), .wbe_i(act_a_wbe)
    );

    act_mem #(.DEPTH(ACT_B_BYTES / ACT_WORD_BYTES), .WORD_BYTES(ACT_WORD_BYTES)) u_act_b (   // buffer B
        .clk_i(clk_i),
        .raddr_i(act_b_raddr), .rdata_o(act_b_rdata),
        .waddr_i(act_b_waddr), .wdata_i(act_b_wdata), .we_i(act_b_we), .wbe_i(act_b_wbe)
    );

    // 5. MEMORY PORTS
    // fc_engine reads one byte at a time: byte address a is word a / WB, lane a % WB
    // FC wants one byte; the word holds 3. Byte address a is word a/3, lane a%3.
    assign f_src_rdata = act_b_rdata[(int'(f_src_addr) % WB) * 8 +: 8];

    always_ff @(posedge clk_i) begin
        if (res_we) res[res_waddr] <= res_wdata;   // one write port, shared by every stage that writes results
    end

    // 6. PORT MUXES
    always_comb begin
        // defaults: everything idle
        xmem.img_addr = '0;  ldr_wgt_addr = '0;  ldr_par_addr = '0;
        act_a_raddr = '0;  act_a_waddr = '0;  act_a_wdata = '0;  act_a_we = 1'b0;  act_a_wbe = '1;
        act_b_raddr = '0;  act_b_waddr = '0;  act_b_wdata = '0;  act_b_we = 1'b0;  act_b_wbe = '1;
        res_waddr = '0;    res_wdata = '0;    res_we = 1'b0;

        case (state)
            S_CHECK: begin   // clear the MAGIC word so an old marker never looks valid
                res_waddr = RES_ADDR_W'(RES_MAGIC);
                res_wdata = '0;
                res_we = 1'b1;
            end
            S_CLEAR_RES: begin   // zero the 16 result words, one per cycle
                res_waddr = res_count;
                res_wdata = '0;
                res_we = 1'b1;
            end
            S_CONV1: begin   // image + weights in, conv1 output to A
                xmem.img_addr = c1_src_addr + loc_q[10:0];
                ldr_wgt_addr = c1_wgt_addr;
                ldr_par_addr = c1_par_addr;
                act_a_waddr = c1_dst_addr[ACT_A_AW-1:0];
                act_a_wdata = c1_dst_wdata;
                act_a_we = c1_dst_we;
                act_a_wbe = c1_dst_be;
            end
            S_POOL1: begin   // A in, B out
                act_a_raddr = p1_src_addr[ACT_A_AW-1:0];
                act_b_waddr = p1_dst_addr[ACT_B_AW-1:0];
                act_b_wdata = p1_dst_wdata;
                act_b_we = p1_dst_we;
            end
            S_CONV2: begin   // B in, conv2 output to A
                act_b_raddr = c2_src_addr[ACT_B_AW-1:0];
                ldr_wgt_addr = c2_wgt_addr;
                ldr_par_addr = c2_par_addr;
                act_a_waddr = c2_dst_addr[ACT_A_AW-1:0];
                act_a_wdata = c2_dst_wdata;
                act_a_we = c2_dst_we;
                act_a_wbe = c2_dst_be;
            end
            S_POOL2: begin   // A in, B out
                act_a_raddr = p2_src_addr[ACT_A_AW-1:0];
                act_b_waddr = p2_dst_addr[ACT_B_AW-1:0];
                act_b_wdata = p2_dst_wdata;
                act_b_we = p2_dst_we;
            end
            S_FC: begin   // B in, logits to the result block
                act_b_raddr = ACT_B_AW'(int'(f_src_addr) / WB);
                ldr_wgt_addr = f_wgt_addr;
                ldr_par_addr = f_par_addr;
                res_waddr = f_res_addr;
                res_wdata = f_res_wdata;
                res_we = f_res_we;
            end
            S_WRITE_RES: begin   // two cycles: digit first, MAGIC last
                res_we = 1'b1;
                if (!wr_phase) begin
                    res_waddr = RES_ADDR_W'(RES_ARGMAX);
                    res_wdata = {28'd0, digit_q};
                end else begin
                    res_waddr = RES_ADDR_W'(RES_MAGIC);
                    res_wdata = MAGIC;
                end
            end
            default: ;
        endcase
    end

    // 7a. SEQUENCER
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state <= S_IDLE;
            loc_q <= '0;
            len_q <= '0;
            res_count <= '0;
            num_cycles_q <= '0;
            prev_state <= S_IDLE;
            wr_phase <= '0;
        end else begin
            prev_state <= state;   // last cycle's state, used by `entered`
            if (busy) num_cycles_q <= num_cycles_q + 1'b1;
            case (state)
                S_IDLE: if(csr.activate) begin   // the CPU asked for a job: latch its request
                    loc_q <= csr.memory_location;
                    len_q <= csr.length;
                    res_count <= '0;
                    num_cycles_q <= '0;
                    state <= S_CHECK;
                end
                S_CHECK: if(job_ok) begin   // good job: go on; bad length or offset: ERR_DONE
                    state <= S_CLEAR_RES;
                end else begin
                    state <= S_ERR_DONE;
                end
                S_CLEAR_RES: begin
                    res_count <= res_count + 1;
                    if (res_count == RES_ADDR_W'(RES_WORDS - 1)) begin
                        state <= S_LOADW;
                    end
                end
                S_LOADW: if(ldr_ready[LAYER_CONV1]) state <= S_CONV1;   // wait for conv1's weights
                S_CONV1: if(conv1_done) state <= S_POOL1;
                S_POOL1: if(pool1_done) state <= ldr_ready[LAYER_CONV2] ? S_CONV2 : S_LDW2;   // usually conv2's weights are already loaded
                S_LDW2: if(ldr_ready[LAYER_CONV2]) state <= S_CONV2;
                S_CONV2: if(conv2_done) state <= S_POOL2;
                S_POOL2: if(pool2_done) state <= ldr_ready[LAYER_FC] ? S_FC : S_LDWF;
                S_LDWF: if(ldr_ready[LAYER_FC]) state <= S_FC;
                S_FC: if(fc_done) begin
                    digit_q <= f_argmax;   // save the winning digit
                    state <= S_WRITE_RES;
                end
                S_WRITE_RES: begin
                    wr_phase <= 1'b1;   // first cycle writes the digit, second writes MAGIC
                    if (wr_phase) begin
                        state <= S_DONE;
                        wr_phase <= 1'b0;
                    end
                end
                S_ERR_DONE, S_DONE: if(!csr.activate) begin   // done stays high until the CPU lowers activate
                    state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    // 7b. DEBUG COUNTERS
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            cnt_ldr <= '0;
            cnt_conv1 <= '0;
            cnt_pool1 <= '0;
            cnt_conv2 <= '0;
            cnt_pool2 <= '0;
            cnt_fc <= '0;
            cnt_hs <= '0;
        end else if (job_start) begin
            cnt_ldr <= '0;
            cnt_conv1 <= '0;
            cnt_pool1 <= '0;
            cnt_conv2 <= '0;
            cnt_pool2 <= '0;
            cnt_fc <= '0;
            cnt_hs <= '0;
        end else begin
            case (state)
                S_CHECK, S_CLEAR_RES, S_WRITE_RES: cnt_hs <= cnt_hs + 1'b1;
                S_LOADW, S_LDW2, S_LDWF: cnt_ldr <= cnt_ldr + 1'b1;
                S_CONV1: cnt_conv1 <= cnt_conv1 + 1'b1;
                S_POOL1: cnt_pool1 <= cnt_pool1 + 1'b1;
                S_CONV2: cnt_conv2 <= cnt_conv2 + 1'b1;
                S_POOL2: cnt_pool2 <= cnt_pool2 + 1'b1;
                S_FC: cnt_fc <= cnt_fc + 1'b1;
                default: ;
            endcase
        end
    end

    // 8. OUTPUTS
    assign csr.done = (state == S_DONE) || (state == S_ERR_DONE);   // finished (good or bad)
    assign csr.error = (state == S_ERR_DONE);   // only for a bad job
    assign dbg_busy_o = busy;
    assign dbg_cycles_o = num_cycles_q;
    
endmodule
