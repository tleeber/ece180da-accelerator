// =============================================================================
// tb_top.sv -- end-to-end test of accelerator_top
//
// Task:       1. For each of the six vectors (v5 uses image offset 0x400): load
//                the external memories, run a full job through the CSR
//                interface, then compare the 16-word result block (10 logits,
//                digit, MAGIC, four zeros) with expected.hex.
//             2. Layer by layer, so a failure says WHICH engine is wrong:
//                probes watch every engine's write port inside the top (conv1,
//                pool1, conv2, pool2) and compare against golden_a1/p1/a2/p2;
//                after the job ACT_A must hold conv2's output and ACT_B pool2's
//                (the instructors' testbench checks the same thing).
//             3. Image-offset sweep: the v0 image is copied to offsets 0, 1,
//                0x123, 0x3FF, 0x400 and 1264 (the highest legal offset) with
//                the rest of the image memory filled with garbage; the result
//                must always equal v0's. Proves the offset is applied and that
//                nothing outside the 784-pixel window is read.
//             4. Same job twice; a bad job (error) clears MAGIC; recovery job.
//             5. dbg_cycles_o equals the number of cycles dbg_busy_o was high.
//             6. The top's debug counters (dut.cnt_*) add up to dbg_cycles_o, and each
//                engine stage equals that engine's busy_o cycles plus 1 (the start-pulse
//                cycle; busy_o stays high through the done cycle). Prints them per vector.
// Run:        sh accel/run.sh tb_top
// Prints:     ok/FAIL per case with cycles, then ACCEL PASS / ACCEL FAIL
// Status:     DONE (harness)
// Note:       Reads the top's internals (dut.res, dut.u_act_a.mem, dut.u_act_b.mem and the
//             engine write ports) by hierarchical name. If you rename those
//             signals in accelerator_top.sv, update them here.
//
// WHAT THIS TESTS
//   The whole accelerator, end to end, through the CSR interface, using the
//   instructors' memory model. It checks the final 16-word result block AND every
//   layer separately (conv1, pool1, conv2, pool2 writes against the golden files),
//   so a failure points at one stage. It also covers:
//   - the weight loader reloading weights for each new job
//   - the image offset (0 .. 1264) and nothing read outside the 784-pixel window
//   - a repeated job, a bad job that raises error, and recovery
//   - the cycle counters adding up to dbg_cycles_o
//   - any extra vector folders listed in accel/vectors_extra/list.txt (directed
//     cases and real MNIST digits from accel/tools/)
// WHAT IT DOES NOT TEST
//   The instructors' own tb_accelerator (not yet runnable without acc_debug_if),
//   the real CPU, or memory read latency other than same-cycle.
// IF IT FAILS
//   The first MISMATCH line names the stage. Then run that engine's own test
//   (tb_conv1, tb_conv2, tb_pool, tb_fc) to see whether the bug is in the engine
//   or in how accelerator_top connects it.
// =============================================================================

// Watches one engine's write port and compares it with a golden file.
module layer_probe #(
    parameter int    N    = 1728,                      // golden size in BYTES
    parameter int    WB   = 1,                         // bytes per activation word (ACT_WORD_BYTES)
    parameter string FILE = "golden_a1.hex",
    parameter string NAME = "conv1"
) (
    input logic          clk,
    input logic          we,
    input logic [10:0]   addr,                         // word index
    input logic [WB*8-1:0] wdata,
    input logic [WB-1:0]   be
);
    logic [7:0] cap    [0:N-1];
    logic       wr     [0:N-1];
    logic [7:0] golden [0:N-1];
    int count = 0, oor = 0, dup = 0;

    always @(posedge clk) begin
        if (we) begin
            for (int b = 0; b < WB; b++) begin
                if (be[b]) begin
                    count++;                            // counts bytes written
                    if (int'(addr) * WB + b >= N) oor++;
                    else begin
                        if (wr[int'(addr) * WB + b]) dup++;
                        cap[int'(addr) * WB + b] = wdata[b*8 +: 8];
                        wr[int'(addr) * WB + b]  = 1'b1;
                    end
                end
            end
        end
    end

    task automatic clear();
        begin
            for (int i = 0; i < N; i++) begin cap[i] = 8'h00; wr[i] = 1'b0; end
            count = 0; oor = 0; dup = 0;
        end
    endtask

    task automatic load(input string dir);
        begin $readmemh({dir, "/", FILE}, golden); end
    endtask

    task automatic check(output int errors);
        begin
            errors = 0;
            if (count != N) begin $display("    FAIL %s: expected %0d writes, saw %0d", NAME, N, count); errors++; end
            if (oor != 0)   begin $display("    FAIL %s: %0d writes out of range", NAME, oor);           errors++; end
            if (dup != 0)   begin $display("    FAIL %s: %0d outputs written twice", NAME, dup);         errors++; end
            for (int i = 0; i < N; i++) begin
                if (!wr[i]) begin
                    errors++;
                    if (errors < 6) $display("    MISSING %s idx %0d", NAME, i);
                end else if (cap[i] !== golden[i]) begin
                    errors++;
                    if (errors < 6) $display("    MISMATCH %s idx %0d: got %0d expected %0d", NAME, i, cap[i], golden[i]);
                end
            end
        end
    endtask
endmodule

// -----------------------------------------------------------------------------
module tb_top;
    import accelerator_cnn_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n;

    csr_accelerator_if csr_if  ();
    cnn_mem_if         xmem_if ();

    cnn_ext_mem #(.REGISTERED_READ(1'b0)) xmem (.clk_i(clk), .bus(xmem_if));

    logic        dbg_busy;
    logic [31:0] dbg_cycles;

    accelerator_top dut (
        .clk_i(clk), .rst_ni(rst_n),
        .csr(csr_if), .xmem(xmem_if),
        .dbg_busy_o(dbg_busy), .dbg_cycles_o(dbg_cycles)
    );

    // ----- per-layer probes on the engines' write ports -------------------------
    localparam int WB = accel_cfg_pkg::ACT_WORD_BYTES;
    // conv engines drive byte enables; pool engines always write a whole word
    layer_probe #(.N(A1_ELEMS), .WB(WB), .FILE("golden_a1.hex"), .NAME("conv1")) pr_c1 (.clk(clk), .we(dut.c1_dst_we), .addr(dut.c1_dst_addr), .wdata(dut.c1_dst_wdata), .be(dut.c1_dst_be));
    layer_probe #(.N(P1_ELEMS), .WB(WB), .FILE("golden_p1.hex"), .NAME("pool1")) pr_p1 (.clk(clk), .we(dut.p1_dst_we), .addr(dut.p1_dst_addr), .wdata(dut.p1_dst_wdata), .be({WB{1'b1}}));
    layer_probe #(.N(A2_ELEMS), .WB(WB), .FILE("golden_a2.hex"), .NAME("conv2")) pr_c2 (.clk(clk), .we(dut.c2_dst_we), .addr(dut.c2_dst_addr), .wdata(dut.c2_dst_wdata), .be(dut.c2_dst_be));
    layer_probe #(.N(P2_ELEMS), .WB(WB), .FILE("golden_p2.hex"), .NAME("pool2")) pr_p2 (.clk(clk), .we(dut.p2_dst_we), .addr(dut.p2_dst_addr), .wdata(dut.p2_dst_wdata), .be({WB{1'b1}}));

    // byte i of an activation memory, whatever the word width
    function automatic logic [7:0] act_a_byte(input int i);
        return dut.u_act_a.mem[i / WB][(i % WB) * 8 +: 8];
    endfunction
    function automatic logic [7:0] act_b_byte(input int i);
        return dut.u_act_b.mem[i / WB][(i % WB) * 8 +: 8];
    endfunction

    // ----- busy-cycle counter (to compare with dbg_cycles_o) ----------------------
    int busy_cnt = 0;
    int busy_rises = 0;
    logic prev_busy = 1'b0;
    always @(posedge clk) begin
        if (dbg_busy) busy_cnt++;
        if (dbg_busy && !prev_busy) busy_rises++;
        prev_busy = dbg_busy;
    end

    // ----- per-engine busy-cycle counters (cross-check for dut.cnt_*) -------------
    int eb_conv1 = 0;
    int eb_pool1 = 0;
    int eb_conv2 = 0;
    int eb_pool2 = 0;
    int eb_fc    = 0;
    always @(posedge clk) begin
        if (dut.u_conv1.busy_o) eb_conv1++;
        if (dut.u_pool1.busy_o) eb_pool1++;
        if (dut.u_conv2.busy_o) eb_conv2++;
        if (dut.u_pool2.busy_o) eb_pool2++;
        if (dut.u_fc.busy_o)    eb_fc++;
    end

    int total_errors = 0;
    int cyc;

    // -----------------------------------------------------------------------------
    task automatic do_reset();
        begin
            csr_if.activate        = 1'b0;
            csr_if.memory_location = '0;
            csr_if.length          = '0;
            rst_n = 1'b0;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1;
        end
    endtask

    // Full CSR handshake: raise activate, wait for done, hold, drop, wait for done to clear.
    task automatic run_job(input logic [31:0] loc, input logic [31:0] len,
                           output int cycles, output logic err);
        int guard;
        begin
            pr_c1.clear(); pr_p1.clear(); pr_c2.clear(); pr_p2.clear();
            // Fill the result block with garbage first. Simulation memories start at 0,
            // so without this a job that forgets to clear RES (e.g. words 12-15) or to
            // overwrite a word would still look correct.
            for (int i = 0; i < RES_WORDS; i++) dut.res[i] = 32'hDEAD_BEE0 + i;
            busy_cnt = 0; busy_rises = 0;
            eb_conv1 = 0; eb_pool1 = 0; eb_conv2 = 0; eb_pool2 = 0; eb_fc = 0;
            cycles = 0; guard = 0;
            @(negedge clk);
            csr_if.memory_location = loc;
            csr_if.length          = len;
            csr_if.activate        = 1'b1;

            while (!csr_if.done && guard < 2_000_000) begin
                @(posedge clk); cycles++; guard++;
            end
            if (guard >= 2_000_000) begin
                $display("    FAIL job never asserted done");
                total_errors++;
            end
            err = csr_if.error;
            if (dbg_busy) begin
                $display("    FAIL dbg_busy_o still high when done is high");
                total_errors++;
            end

            repeat (3) @(posedge clk);
            if (!csr_if.done) begin
                $display("    FAIL done did not hold while activate was still high");
                total_errors++;
            end

            @(negedge clk);
            csr_if.activate = 1'b0;
            guard = 0;
            while (csr_if.done && guard < 1000) begin @(posedge clk); guard++; end
            if (csr_if.done) begin
                $display("    FAIL done did not clear after activate dropped");
                total_errors++;
            end
            if (csr_if.error) begin
                $display("    FAIL error did not clear after activate dropped");
                total_errors++;
            end
            repeat (2) @(posedge clk);
        end
    endtask

    // One engine stage: its state counter must equal the engine's busy_o cycles + 1 (busy_o stays high through the done_o cycle; the stage counter also counts the start cycle).
    // Returns 1 on a mismatch (and prints which stage), else 0.
    function automatic int stage_err(input string name, input logic [31:0] cnt, input int eb);
        if (int'(cnt) != eb + 1) begin
            $display("    MISMATCH cnt_%s = %0d but %s busy_o was high %0d cycles (+1 expected)", name, cnt, name, eb);
            return 1;
        end
        return 0;
    endfunction

    // Compare everything observable after a successful job against one vector's golden files.
    task automatic check_all(input string dir, output int errors);
        logic [31:0] ex [0:15];
        logic [7:0]  ga2 [0:A2_ELEMS-1];
        logic [7:0]  gp2 [0:P2_ELEMS-1];
        int e;
        begin
            errors = 0;
            $readmemh({dir, "/expected.hex"}, ex);
            $readmemh({dir, "/golden_a2.hex"}, ga2);
            $readmemh({dir, "/golden_p2.hex"}, gp2);
            pr_c1.load(dir); pr_p1.load(dir); pr_c2.load(dir); pr_p2.load(dir);

            // layer by layer first: tells you which engine to blame
            pr_c1.check(e); errors += e;
            pr_p1.check(e); errors += e;
            pr_c2.check(e); errors += e;
            pr_p2.check(e); errors += e;

            // the 16-word result block
            for (int i = 0; i < RES_WORDS; i++) begin
                if (dut.res[i] !== ex[i]) begin
                    errors++;
                    $display("    MISMATCH RES word %0d (%s): got %08h expected %08h", i,
                             (i < 10) ? "logit" : (i == 10) ? "digit" : (i == 11) ? "MAGIC" : "zero",
                             dut.res[i], ex[i]);
                end
            end

            // activation buffers after a complete job: ACT_A = conv2 out, ACT_B = pool2 out
            for (int i = 0; i < A2_ELEMS; i++)
                if (act_a_byte(i) !== ga2[i]) begin
                    errors++;
                    if (errors < 12) $display("    MISMATCH ACT_A[%0d]: got %0d expected %0d (conv2 output)", i, act_a_byte(i), ga2[i]);
                end
            for (int i = 0; i < P2_ELEMS; i++)
                if (act_b_byte(i) !== gp2[i]) begin
                    errors++;
                    if (errors < 12) $display("    MISMATCH ACT_B[%0d]: got %0d expected %0d (pool2 output)", i, act_b_byte(i), gp2[i]);
                end

            // cycle counter must equal the number of cycles busy was high
            if (int'(dbg_cycles) != busy_cnt) begin
                errors++;
                $display("    MISMATCH dbg_cycles_o = %0d but dbg_busy_o was high %0d cycles", dbg_cycles, busy_cnt);
            end
            if (busy_rises != 1) begin
                errors++;
                $display("    FAIL dbg_busy_o rose %0d times during one job (expected 1)", busy_rises);
            end

            // debug counters: they must add up to dbg_cycles_o ...
            begin
                longint unsigned cnt_sum;
                cnt_sum = 64'(dut.cnt_ldr) + 64'(dut.cnt_conv1) + 64'(dut.cnt_pool1) + 64'(dut.cnt_conv2)
                        + 64'(dut.cnt_pool2) + 64'(dut.cnt_fc) + 64'(dut.cnt_hs);
                if (cnt_sum != 64'(dbg_cycles)) begin
                    errors++;
                    $display("    MISMATCH debug counters add up to %0d but dbg_cycles_o = %0d", cnt_sum, dbg_cycles);
                end
            end
            // ... and each engine stage must match that engine's own busy_o
            errors += stage_err("conv1", dut.cnt_conv1, eb_conv1);
            errors += stage_err("pool1", dut.cnt_pool1, eb_pool1);
            errors += stage_err("conv2", dut.cnt_conv2, eb_conv2);
            errors += stage_err("pool2", dut.cnt_pool2, eb_pool2);
            errors += stage_err("fc",    dut.cnt_fc,    eb_fc);
        end
    endtask

    task automatic check_vector(input string dir, input logic [31:0] offset);
        int e;
        logic err;
        begin
            xmem.load(dir);
            run_job(offset, IMG_PIXELS, cyc, err);
            e = 0;
            if (err) begin
                $display("    FAIL %s raised error unexpectedly", dir);
                e++;
            end
            begin
                int e2;
                check_all(dir, e2);
                e += e2;
            end
            total_errors += e;
            if (e == 0) $display("  ok   %-46s %7d cycles", dir, cyc);
            else        $display("  FAIL %-46s %0d problems", dir, e);
            $display("         cycles by stage: hs=%0d conv1=%0d pool1=%0d conv2=%0d pool2=%0d fc=%0d ldr=%0d",
                     dut.cnt_hs, dut.cnt_conv1, dut.cnt_pool1, dut.cnt_conv2, dut.cnt_pool2, dut.cnt_fc, dut.cnt_ldr);
        end
    endtask

    string vecs [6] = '{
        "OoOFinalProject-Files/tb/vectors/v0_box",
        "OoOFinalProject-Files/tb/vectors/v1_ramp",
        "OoOFinalProject-Files/tb/vectors/v2_random",
        "OoOFinalProject-Files/tb/vectors/v3_zeros",
        "OoOFinalProject-Files/tb/vectors/v4_ones",
        "OoOFinalProject-Files/tb/vectors/v5_offset" };

    initial begin
        logic err;
        logic [7:0] img_copy [0:IMG_PIXELS-1];
        logic [31:0] offs [6] = '{32'd0, 32'd1, 32'h123, 32'h3FF, 32'h400, 32'd1264};
        int e;
        int fd, nr, n_extra, n_extra_ok, errs_before;
        string xdir;

        $display("=== accelerator_top (end to end) ===");
        do_reset();

        // ---- 1. all six vectors (v5 at offset 0x400) ---------------------------------
        check_vector(vecs[0], 32'h000);
        check_vector(vecs[1], 32'h000);
        check_vector(vecs[2], 32'h000);
        check_vector(vecs[3], 32'h000);
        check_vector(vecs[4], 32'h000);
        check_vector(vecs[5], 32'h400);

        // ---- 1b. optional extra vectors: one directory per line in
        //          accel/vectors_extra/list.txt (made by accel/tools/*.py). Each
        //          folder has the same files as the instructors' vectors. Skipped
        //          silently when the list does not exist. -------------------------------
        fd = $fopen("accel/vectors_extra/list.txt", "r");
        if (fd != 0) begin
            $display("  -- extra vectors from accel/vectors_extra/list.txt");
            n_extra = 0; n_extra_ok = 0;
            while (!$feof(fd)) begin
                nr = $fscanf(fd, "%s\n", xdir);
                if (nr == 1) begin
                    errs_before = total_errors;
                    check_vector(xdir, 32'h000);
                    n_extra++;
                    if (total_errors == errs_before) n_extra_ok++;
                end
            end
            $fclose(fd);
            $display("  extra vectors: %0d of %0d match the reference", n_extra_ok, n_extra);
        end

        // ---- 2. image-offset sweep with garbage everywhere else ------------------------
        $display("  -- image offset sweep (v0 image, garbage outside the window)");
        xmem.load(vecs[0]);
        for (int i = 0; i < IMG_PIXELS; i++) img_copy[i] = xmem.img[i];
        foreach (offs[k]) begin
            for (int i = 0; i < IMG_MEM_BYTES; i++) xmem.img[i] = 8'hA5 ^ 8'(i * 7);   // garbage
            for (int i = 0; i < IMG_PIXELS; i++)    xmem.img[offs[k] + i] = img_copy[i];
            run_job(offs[k], IMG_PIXELS, cyc, err);
            e = 0;
            if (err) begin $display("    FAIL offset %0d raised error", offs[k]); e++; end
            begin int e2; check_all(vecs[0], e2); e += e2; end
            total_errors += e;
            if (e == 0) $display("  ok   offset %-6d same result as offset 0     %7d cycles", offs[k], cyc);
            else        $display("  FAIL offset %-6d %0d problems", offs[k], e);
        end

        // ---- 3. same job twice, then a bad job, then recovery ---------------------------
        $display("  -- repeat / error / recovery");
        xmem.load(vecs[2]);
        run_job(32'h000, IMG_PIXELS, cyc, err);
        run_job(32'h000, IMG_PIXELS, cyc, err);
        begin int e2; check_all(vecs[2], e2); total_errors += e2;
              if (e2 == 0) $display("  ok   same job twice                          %7d cycles", cyc);
              else         $display("  FAIL same job twice (%0d problems)", e2); end

        run_job(32'h000, 32'd123, cyc, err);            // bad length
        if (!err) begin $display("  FAIL length 123 did not raise error"); total_errors++; end
        else if (dut.res[RES_MAGIC] !== 32'h0) begin
            $display("  FAIL MAGIC not cleared after a failed job: %08h", dut.res[RES_MAGIC]); total_errors++;
        end else $display("  ok   bad length: error raised, MAGIC cleared  %7d cycles", cyc);

        check_vector(vecs[1], 32'h000);                 // must recover and be correct

        $display("");
        if (total_errors == 0) $display("ACCEL PASS");
        else                   $display("ACCEL FAIL (%0d problems)", total_errors);
        $finish;
    end

    initial begin
        repeat (50) #100_000_000;       // 5e9 time units (a literal that big does not fit 32 bits)
        $display("ACCEL TIMEOUT");
        $fatal(1);
    end
endmodule
