// =============================================================================
// weight_loader.sv -- on-chip copy of the weight and parameter memories
//
// Task:       Copies one layer's weights, bias words and shift word from the
//             external WGT / PARAM memories into local storage, one layer per
//             ldr_req_i. The engines read the local copy through the mirror
//             ports (wgt_addr_i/wgt_rdata_o, par_addr_i/par_rdata_o), which
//             have the same shape as the course memory: address in, data out
//             in the same cycle, so the engines need no change.
// Key ports:  ldr_flush_i, ldr_req_i, ldr_layer_i, ldr_busy_o, ldr_ready_o,
//             mirror read ports, ext_* ports to the course memories
// Depends on: accel_cfg_pkg, accelerator_pkg (via accelerator_cnn_pkg)
// Used by:    accelerator_top
// Tested by:  tb/tb_top.sv, tb/tb_loader.sv (if present)
// Status:     v1. Assumes same-cycle reads (MEM_READ_LAT = 0)
// See also:   Accelerator Optimization Plan, Sections 5.8 and 11.8
// =============================================================================
module weight_loader
    import accel_cfg_pkg::*;
    import accelerator_pkg::*;
(
    input  logic        clk_i,
    input  logic        rst_ni,

    // control
    input  logic        ldr_flush_i,
    input  logic        ldr_req_i,
    input  layer_e      ldr_layer_i,
    output logic        ldr_busy_o,
    output logic [2:0]  ldr_ready_o,

    // mirror read ports (served from local storage)
    input  logic [WGT_ADDR_W-1:0]   wgt_addr_i,
    output logic [7:0]              wgt_rdata_o,
    input  logic [PARAM_ADDR_W-1:0] par_addr_i,
    output logic [31:0]             par_rdata_o,

    // course memories
    output logic [WGT_ADDR_W-1:0]   ext_wgt_addr_o,
    input  logic [7:0]              ext_wgt_rdata_i,
    output logic [PARAM_ADDR_W-1:0] ext_par_addr_o,
    input  logic [31:0]             ext_par_rdata_i
);

    if (MEM_READ_LAT != 0 || FILT_PAR != 1 || TAP_PAR != 1) begin : chk_loader_cfg
        $error("weight_loader: v1 supports MEM_READ_LAT=0, FILT_PAR=1, TAP_PAR=1 only");
    end

    // WGT occupies 0 .. WGT_FC_BASE + FC_W_COUNT - 1; PARAM words 0 .. 19
    localparam int unsigned WGT_USED = WGT_FC_BASE + FC_W_COUNT;   // 864
    localparam int unsigned PAR_USED = PAR_FC_B + FC_O;            // 20
    localparam int unsigned CNT_W    = 9;                          // counts up to 480

    logic [7:0]  wgt_store [WGT_USED];
    logic [31:0] par_store [PAR_USED];

    layer_e           cur_layer_q;
    logic             loading_q;
    logic [CNT_W-1:0] idx_q;

    // ---- per-layer load description ----
    logic [WGT_ADDR_W-1:0]   base_c;       // first WGT address of the layer
    logic [CNT_W-1:0]        nw_c;         // number of weight bytes
    logic [CNT_W-1:0]        np_c;         // number of parameter words
    logic [PARAM_ADDR_W-1:0] par_first_c;  // first PARAM word of the layer's biases
    logic                    has_shift_c;  // conv layers load one shift word first
    logic [PARAM_ADDR_W-1:0] shift_word_c;

    always_comb begin
        base_c = WGT_CONV1_BASE[WGT_ADDR_W-1:0];
        nw_c = CNT_W'(C1_W_COUNT);
        np_c = CNT_W'(1 + C1_OC);
        par_first_c = PAR_CONV1_B[PARAM_ADDR_W-1:0];
        has_shift_c = 1'b1;
        shift_word_c = PAR_SHIFT1[PARAM_ADDR_W-1:0];
        case (cur_layer_q)
            LAYER_CONV2: begin
                base_c = WGT_CONV2_BASE[WGT_ADDR_W-1:0];
                nw_c = CNT_W'(C2_W_COUNT);
                np_c = CNT_W'(1 + C2_OC);
                par_first_c = PAR_CONV2_B[PARAM_ADDR_W-1:0];
                shift_word_c = PAR_SHIFT2[PARAM_ADDR_W-1:0];
            end
            LAYER_FC: begin
                base_c = WGT_FC_BASE[WGT_ADDR_W-1:0];
                nw_c = CNT_W'(FC_W_COUNT);
                np_c = CNT_W'(FC_O);
                par_first_c = PAR_FC_B[PARAM_ADDR_W-1:0];
                has_shift_c = 1'b0;
            end
            default: ;
        endcase
    end

    // ---- load FSM ----

    wire w_active = loading_q && (idx_q < nw_c);
    wire p_active = loading_q && (idx_q < np_c);

    // parameter word for step idx: conv = shift word, then the 3 biases; fc = 10 biases
    wire [PARAM_ADDR_W-1:0] par_idx_addr =
        has_shift_c ? ((idx_q == 0) ? shift_word_c : par_first_c + PARAM_ADDR_W'(idx_q - 1'b1))
                    : par_first_c + PARAM_ADDR_W'(idx_q);

    assign ext_wgt_addr_o = base_c + WGT_ADDR_W'(idx_q);
    assign ext_par_addr_o = par_idx_addr;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            loading_q   <= 1'b0;
            idx_q       <= '0;
            cur_layer_q <= LAYER_CONV1;
            ldr_ready_o <= '0;
        end else begin
            if (ldr_flush_i) begin
                // abort anything in progress and forget every layer
                loading_q   <= 1'b0;
                idx_q       <= '0;
                ldr_ready_o <= '0;
            end else if (loading_q) begin
                if (w_active) wgt_store[ext_wgt_addr_o] <= ext_wgt_rdata_i;
                if (p_active) par_store[ext_par_addr_o] <= ext_par_rdata_i;
                if (idx_q == nw_c - 1'b1) begin
                    loading_q <= 1'b0;
                    idx_q     <= '0;
                    ldr_ready_o[cur_layer_q] <= 1'b1;
                end else begin
                    idx_q <= idx_q + 1'b1;
                end
            end else if (ldr_req_i) begin
                cur_layer_q <= ldr_layer_i;
                loading_q   <= 1'b1;
                idx_q       <= '0;
                ldr_ready_o[ldr_layer_i] <= 1'b0;
            end
        end
    end

    assign ldr_busy_o = loading_q;

    // ---- mirror read ports (combinational, like the course memory) ----
    assign wgt_rdata_o = (int'(wgt_addr_i) < WGT_USED)   ? wgt_store[wgt_addr_i] : 8'h00;
    assign par_rdata_o = (int'(par_addr_i) < PAR_USED)   ? par_store[par_addr_i] : 32'h0;

endmodule
