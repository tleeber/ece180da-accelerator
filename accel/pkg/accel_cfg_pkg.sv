// =============================================================================
// accel_cfg_pkg.sv -- scaling knobs, derived constants and build-time checks
//
// Task:       One place for the amount of work done per cycle (filter and tap
//             parallelism) and the constants derived from it. Sizes, addresses
//             and MAGIC stay in the instructors' accelerator_pkg.
// Depends on: accelerator_pkg (via accelerator_cnn_pkg in this repo)
// Used by:    accelerator_top (cfg_check), engines as they adopt the knobs
// See also:   Accelerator Optimization Plan, Sections 4 and 11.3
// =============================================================================
package accel_cfg_pkg;
    import accelerator_pkg::*;

    // ---- knobs (default = fastest verified profile: 3 filters in parallel, 3-byte words) ----
    localparam int unsigned FILT_PAR       = 3;   // filters per cycle: 1 or 3
    localparam int unsigned TAP_PAR        = 1;   // products per lane per cycle: 1..25
    localparam int unsigned ACT_WORD_BYTES = 3;   // activation word: 1 or 3 bytes
    localparam int unsigned MEM_READ_LAT   = 0;   // memory read latency: 0 or 1

    // ---- derived (never typed by hand) ----
    localparam int unsigned LANES         = FILT_PAR * TAP_PAR;
    localparam int unsigned RED_LEN_CONV1 = C1_K * C1_K * IMG_C;    // 25
    localparam int unsigned RED_LEN_CONV2 = C2_K * C2_K * C1_OC;    // 75
    localparam int unsigned RED_LEN_FC    = FLAT;                   // 48
    localparam int unsigned CHUNKS_CONV1  = (RED_LEN_CONV1 + TAP_PAR - 1) / TAP_PAR;
    localparam int unsigned CHUNKS_CONV2  = (RED_LEN_CONV2 + TAP_PAR - 1) / TAP_PAR;
    localparam int unsigned PASSES        = C1_OC / FILT_PAR;

    // ---- latencies (cycles) ----
    localparam int unsigned LANE_LAT    = 2;   // last operand group -> sum_valid_o; revisit at TAP_PAR > 1
    localparam int unsigned RQ_LAT      = 0;   // requant_unit is combinational
    localparam int unsigned WIN_LAT     = 1;   // conv_window request -> data
    localparam int unsigned CHUNK_IDX_W = 7;

    // ---- layer enum, used only by weight_loader ----
    typedef enum logic [1:0] { LAYER_CONV1 = 2'd0, LAYER_CONV2 = 2'd1, LAYER_FC = 2'd2 } layer_e;
endpackage

// -----------------------------------------------------------------------------
// Build-time checks. Instantiate once (accelerator_top does). run.sh passes
// -Werror-USERERROR so a failed check stops the build.
// -----------------------------------------------------------------------------
module cfg_check;
    import accel_cfg_pkg::*;
    import accelerator_pkg::*;

    if (!(FILT_PAR == 1 || FILT_PAR == 3)) begin : chk_filt_par
        $error("accel_cfg_pkg: FILT_PAR must be 1 or 3, got %0d", FILT_PAR);
    end
    if (FILT_PAR == 3 && ACT_WORD_BYTES != 3) begin : chk_filt_word
        $error("accel_cfg_pkg: FILT_PAR = 3 needs ACT_WORD_BYTES = 3 (one 3-byte word per position)");
    end
    if (TAP_PAR < 1 || TAP_PAR > 25) begin : chk_tap_par
        $error("accel_cfg_pkg: TAP_PAR must be 1..25, got %0d", TAP_PAR);
    end
    if (!(ACT_WORD_BYTES == 1 || ACT_WORD_BYTES == 3)) begin : chk_act_word
        $error("accel_cfg_pkg: ACT_WORD_BYTES must be 1 or 3, got %0d", ACT_WORD_BYTES);
    end
    if (!(MEM_READ_LAT == 0 || MEM_READ_LAT == 1)) begin : chk_mem_lat
        $error("accel_cfg_pkg: MEM_READ_LAT must be 0 or 1, got %0d", MEM_READ_LAT);
    end
    if (RED_LEN_CONV1 != 25 || RED_LEN_CONV2 != 75 || RED_LEN_FC != 48) begin : chk_red_len
        $error("accel_cfg_pkg: reduction lengths changed (%0d, %0d, %0d); the network is fixed", 
        RED_LEN_CONV1, RED_LEN_CONV2, RED_LEN_FC);
    end
    if (CHUNKS_CONV1 * TAP_PAR < RED_LEN_CONV1 || CHUNKS_CONV2 * TAP_PAR < RED_LEN_CONV2) begin : chk_chunks
        $error("accel_cfg_pkg: chunk count does not cover the reduction");
    end
endmodule
