// =============================================================================
// tb_conv2.sv -- test for conv_engine configured as conv2
//
// Task:       For each of the six vectors: preload a source array with
//             golden_p1.hex (pool1's output, so conv2 is tested without pool1),
//             run conv_engine (IN_W=12 IN_C=3 OUT_W=8 OUT_C=3 K=5
//             WGT_BASE=0x80 BIAS_WORD=7 SHIFT_WORD=3; weights and parameters
//             come from cnn_ext_mem) and compare every written byte with
//             golden_a2.hex (192). Also checks: each output written exactly
//             once, source reads stay inside the 432-byte array, weight reads
//             stay inside conv2's 225 weights, parameter reads are only shift2
//             and the three conv2 biases, done_o is a 1-cycle pulse, busy_o stays
//             high through the done_o cycle and is low after it, and a reset mid-run leaves the engine idle.
// Run:        sh accel/run.sh tb_conv2
// Prints:     ok/FAIL per vector with (oy, ox, oc), got, expected; then
//             CONV2 PASS / CONV2 FAIL
// Status:     DONE (harness)
//
// WHAT THIS TESTS
//   conv_engine configured as layer 2 (12x12x3 -> 8x8x3, 5x5 kernel), fed
//   pool1's golden output (golden_p1.hex) and compared with golden_a2.hex:
//   - all 192 outputs correct on six vectors, each written exactly once
//   - source, weight and parameter addresses stay in their legal ranges
//   - done_o is a one-cycle pulse, busy_o stays high through it and is low after
//   - a reset in the middle of a run leaves the engine idle and the next run correct
//   - with F=3 the weight response is lane i = WGT[addr + i*75]
// WHAT IT DOES NOT TEST
//   The pool1 -> conv2 handoff inside the top (tb_top checks the layers together).
// IF IT FAILS
//   Look at conv_engine.sv: 3-channel indexing, the 75-tap order, F=3 lane use.
// =============================================================================
module tb_conv2;
    import accelerator_cnn_pkg::*;
    localparam int WB = accel_cfg_pkg::ACT_WORD_BYTES;   // bytes per activation word
    localparam int F  = accel_cfg_pkg::FILT_PAR;         // filters computed in parallel
    localparam int R  = 75;                              // conv2 filter stride (taps per filter)

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n;

    // ----- external memories (weights and parameters only are used here) -----
    cnn_mem_if xmem_if ();
    cnn_ext_mem #(.REGISTERED_READ(1'b0)) xmem (.clk_i(clk), .bus(xmem_if));

    // ----- source array: pool1's output ---------------------------------------
    logic [7:0] src_mem [0:P1_ELEMS-1];

    // ----- DUT connections -----------------------------------------------------
    logic        start;
    logic        busy, done;
    logic [10:0] src_addr, dst_addr;
    logic [9:0]  wgt_addr;
    logic [4:0]  par_addr;
    logic [WB*8-1:0] src_rdata, dst_wdata;
    logic [WB-1:0]   dst_be;
    logic [F*8-1:0]  wgt_rdata;
    logic        dst_we;

    // source word = WB consecutive bytes of pool1's output (pixel index at WB=3)
    always_comb for (int b = 0; b < WB; b++)
        src_rdata[b*8 +: 8] = (int'(src_addr) * WB + b < P1_ELEMS) ? src_mem[int'(src_addr) * WB + b] : 8'hEE;
    // F=3 weight response: lane i = WGT[addr + i*R] (plan Section 11.8)
    always_comb for (int i = 0; i < F; i++)
        wgt_rdata[i*8 +: 8] = (int'(wgt_addr) + i*R < WGT_CONV2_BASE + C2_W_COUNT)
                              ? xmem.wgt[int'(wgt_addr) + i*R] : 8'h00;
    assign xmem_if.img_addr = '0;               // image memory is not used by conv2
    assign xmem_if.wgt_addr = wgt_addr;
    assign xmem_if.par_addr = par_addr;

    conv_engine #(.IN_W(12), .IN_C(3), .OUT_W(8), .OUT_C(3), .K(5),
                  .WGT_BASE(WGT_CONV2_BASE), .BIAS_WORD(PAR_CONV2_B), .SHIFT_WORD(PAR_SHIFT2)) dut (
        .clk_i(clk), .rst_ni(rst_n),
        .start_i(start),
        .busy_o(busy), .done_o(done),
        .src_addr_o(src_addr), .src_rdata_i(src_rdata),
        .wgt_addr_o(wgt_addr), .wgt_rdata_i(wgt_rdata),
        .par_addr_o(par_addr), .par_rdata_i(xmem_if.par_rdata),
        .dst_addr_o(dst_addr), .dst_wdata_o(dst_wdata), .dst_be_o(dst_be), .dst_we_o(dst_we)
    );

    // ----- monitors ------------------------------------------------------------
    logic [7:0] dst_mem [0:A2_ELEMS-1];
    logic       written [0:A2_ELEMS-1];
    logic [7:0] golden  [0:A2_ELEMS-1];
    logic       armed = 1'b0;
    int         write_count, oor_writes, dup_writes, bad_ranges, wide_done, done_no_busy;
    logic       prev_done = 1'b0;

    always @(posedge clk) begin
        if (armed) begin
            if (busy) begin
                if (int'(src_addr) * WB >= P1_ELEMS) bad_ranges++;
                if (int'(wgt_addr) < WGT_CONV2_BASE ||
                    int'(wgt_addr) >= WGT_CONV2_BASE + C2_W_COUNT) bad_ranges++;
                if (!(int'(par_addr) == PAR_SHIFT2 ||
                      (int'(par_addr) >= PAR_CONV2_B && int'(par_addr) < PAR_CONV2_B + C2_OC))) bad_ranges++;
            end
            if (dst_we) begin
                for (int b = 0; b < WB; b++) if (dst_be[b]) begin
                    write_count++;
                    if (int'(dst_addr) * WB + b >= A2_ELEMS) oor_writes++;
                    else begin
                        if (written[int'(dst_addr) * WB + b]) dup_writes++;
                        dst_mem[int'(dst_addr) * WB + b] = dst_wdata[b*8 +: 8];
                        written[int'(dst_addr) * WB + b] = 1'b1;
                    end
                end
            end
            if (done && prev_done) wide_done++;
            if (done && !busy)     done_no_busy++;
            prev_done = done;
        end
    end

    task automatic clear_capture();
        begin
            for (int i = 0; i < A2_ELEMS; i++) begin dst_mem[i] = 8'h00; written[i] = 1'b0; end
            write_count = 0; oor_writes = 0; dup_writes = 0; bad_ranges = 0;
            wide_done = 0; done_no_busy = 0; prev_done = 1'b0;
        end
    endtask

    task automatic pulse_start();
        begin
            @(negedge clk); start = 1'b1;
            @(negedge clk); start = 1'b0;
        end
    endtask

    int total_errors = 0;

    task automatic run_vector(input string dir, output int errors);
        int cycles;
        begin
            errors = 0;
            xmem.load(dir);
            $readmemh({dir, "/golden_p1.hex"}, src_mem);
            $readmemh({dir, "/golden_a2.hex"}, golden);

            armed = 1'b0;
            @(negedge clk);
            clear_capture();
            armed = 1'b1;
            pulse_start();

            cycles = 0;
            while (!done && cycles < 200_000) begin @(posedge clk); cycles++; end
            repeat (4) @(posedge clk);
            armed = 1'b0;

            if (cycles >= 200_000) begin $display("    FAIL %s: done never asserted", dir); errors++; end
            if (write_count != A2_ELEMS) begin
                $display("    FAIL %s: expected %0d writes, saw %0d", dir, A2_ELEMS, write_count); errors++;
            end
            if (oor_writes != 0) begin $display("    FAIL %s: %0d writes outside the dest array", dir, oor_writes); errors++; end
            if (dup_writes != 0) begin $display("    FAIL %s: %0d outputs written twice", dir, dup_writes);          errors++; end
            if (bad_ranges != 0) begin $display("    FAIL %s: %0d out-of-range source/weight/param reads", dir, bad_ranges); errors++; end
            if (wide_done  != 0) begin $display("    FAIL %s: done_o was high for more than 1 cycle", dir);   errors++; end
            if (done_no_busy != 0) begin $display("    FAIL %s: busy_o low while done_o is high (must stay high through done)", dir);         errors++; end
            if (busy)            begin $display("    FAIL %s: busy_o still high after done", dir);           errors++; end

            for (int i = 0; i < A2_ELEMS; i++) begin
                if (!written[i]) begin
                    errors++;
                    if (errors < 8) $display("    MISSING idx %0d (oy=%0d ox=%0d oc=%0d)", i, i/24, (i/3)%8, i%3);
                end else if (dst_mem[i] !== golden[i]) begin
                    errors++;
                    if (errors < 8) $display("    MISMATCH idx %0d (oy=%0d ox=%0d oc=%0d): got %0d expected %0d",
                                             i, i/24, (i/3)%8, i%3, dst_mem[i], golden[i]);
                end
            end
            if (errors == 0) $display("  ok   %-45s %0d cycles", dir, cycles);
            else             $display("  FAIL %-45s %0d problems", dir, errors);
        end
    endtask

    string vecs [6] = '{
        "OoOFinalProject-Files/tb/vectors/v0_box",
        "OoOFinalProject-Files/tb/vectors/v1_ramp",
        "OoOFinalProject-Files/tb/vectors/v2_random",
        "OoOFinalProject-Files/tb/vectors/v3_zeros",
        "OoOFinalProject-Files/tb/vectors/v4_ones",
        "OoOFinalProject-Files/tb/vectors/v5_offset" };

    int e;

    initial begin
        $display("=== conv2 ===");
        rst_n = 1'b0; start = 1'b0;
        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;

        // ---- 1. all six vectors, back to back ----------------------------------
        foreach (vecs[i]) begin
            run_vector(vecs[i], e);
            total_errors += e;
        end

        // ---- 2. reset in the middle of a run, then a full correct run ---------
        $display("  -- reset in the middle of a run");
        foreach (vecs[i]) begin
            if (i == 1 || i == 4) begin
                xmem.load(vecs[i]);
                $readmemh({vecs[i], "/golden_p1.hex"}, src_mem);
                armed = 1'b0;
                pulse_start();
                repeat (1000 + 3700 * i) @(posedge clk);   // somewhere inside the run
                @(negedge clk); rst_n = 1'b0;
                repeat (3) @(posedge clk);
                @(negedge clk); rst_n = 1'b1;
                @(posedge clk); #1;
                if (busy || done || dst_we) begin
                    $display("    FAIL engine not idle after reset (busy=%b done=%b we=%b)", busy, done, dst_we);
                    total_errors++;
                end
                run_vector(vecs[i], e);
                total_errors += e;
            end
        end

        $display("");
        if (total_errors == 0) $display("CONV2 PASS");
        else                   $display("CONV2 FAIL (%0d problems)", total_errors);
        $finish;
    end

    initial begin
        #500_000_000;
        $display("TIMEOUT");
        $fatal(1);
    end
endmodule
