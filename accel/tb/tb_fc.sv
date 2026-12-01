// =============================================================================
// tb_fc.sv -- test for fc_engine (fully connected layer + argmax)
//
// Task:       Part 1 (golden): for each of the six vectors, preload the source
//             array with golden_p2.hex (48 values), load weights/biases through
//             cnn_ext_mem, run fc_engine, compare the ten signed 32-bit logits
//             with words 0-9 of expected.hex and argmax_o with word 10.
//             Part 2 (directed): zero weights so logit == bias, to test argmax
//             alone (ties -> lowest index, all-equal, all-negative, INT_MIN,
//             INT_MAX, max at index 0 and at index 9), plus pixel 255 times
//             weight +127 / -128 to prove the pixel is treated as UNSIGNED.
//             Part 3 (random): 300 random trials (random pixels, int8 weights,
//             biases, forced ties) against a behavioral model in this file; the
//             model is first checked against expected.hex so it can be trusted.
//             Part 4: reset in the middle of a run, then a correct run.
//             Every run also checks: exactly 10 writes, addresses 0..9 in order,
//             no writes outside busy, source/weight/param addresses stay in
//             range, done_o is a 1-cycle pulse, argmax_o valid AT done_o and
//             unchanged afterwards, busy_o high through the done_o cycle, low after it.
// Run:        sh accel/run.sh tb_fc
// Prints:     ok/FAIL per case with logit index, got, expected; FC PASS / FC FAIL
// Status:     DONE (harness)
//
// WHAT THIS TESTS
//   fc_engine (48 inputs -> 10 logits, then the argmax = the predicted digit):
//   - golden: logits and digit match expected.hex on six vectors
//   - directed argmax cases: ties go to the lowest index, all-equal, all-negative,
//     INT_MIN / INT_MAX, maximum at index 0 and at index 9
//   - the input pixel is UNSIGNED: 255 * 127 and 255 * -128 give the right sign
//   - 300 random trials against a model in this file (itself checked against the goldens)
//   - timing: exactly 10 writes at addresses 0..9, done_o a one-cycle pulse, argmax
//     valid at done and stable after, busy_o high through done and low after
//   - a reset in the middle of a run, then a correct run
// WHAT IT DOES NOT TEST
//   That the weights the real weight_loader hands to fc have the right layout
//   (tb_top does), or reading fc inputs from the 3-byte activation memory.
// IF IT FAILS
//   Look at fc_engine.sv: accumulation, bias read, or argmax tie-breaking.
// =============================================================================
module tb_fc;
    import accelerator_cnn_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n;

    cnn_mem_if xmem_if ();
    cnn_ext_mem #(.REGISTERED_READ(1'b0)) xmem (.clk_i(clk), .bus(xmem_if));

    logic [7:0] src_mem [0:P2_ELEMS-1];            // pool2's output (48 values)

    logic        start;
    logic        busy, done;
    logic [10:0] src_addr;
    logic [9:0]  wgt_addr;
    logic [4:0]  par_addr;
    logic [3:0]  res_addr, argmax;
    logic [31:0] res_wdata;
    logic        res_we;
    logic [7:0]  src_rdata;

    assign src_rdata = (int'(src_addr) < P2_ELEMS) ? src_mem[src_addr] : 8'hEE;
    assign xmem_if.img_addr = '0;
    assign xmem_if.wgt_addr = wgt_addr;
    assign xmem_if.par_addr = par_addr;

    fc_engine dut (
        .clk_i(clk), .rst_ni(rst_n), .start_i(start),
        .busy_o(busy), .done_o(done),
        .src_addr_o(src_addr),  .src_rdata_i(src_rdata),
        .wgt_addr_o(wgt_addr),  .wgt_rdata_i(xmem_if.wgt_rdata),
        .par_addr_o(par_addr),  .par_rdata_i(xmem_if.par_rdata),
        .res_addr_o(res_addr),  .res_wdata_o(res_wdata), .res_we_o(res_we),
        .argmax_o(argmax)
    );
    initial start = 1'b0;

    // ----- monitors -----------------------------------------------------------
    logic signed [31:0] res_mem [0:15];
    logic               armed = 1'b0;
    int                 res_writes, next_idx, order_errs, oor_writes, we_idle;
    int                 bad_ranges, wide_done, done_no_busy, done_count;
    logic [3:0]         arg_at_done;
    logic               prev_done = 1'b0;

    always @(posedge clk) begin
        if (armed) begin
            if (busy) begin
                if (int'(src_addr) >= P2_ELEMS) bad_ranges++;
                if (int'(wgt_addr) < WGT_FC_BASE || int'(wgt_addr) >= WGT_FC_BASE + FC_W_COUNT) bad_ranges++;
                if (int'(par_addr) < PAR_FC_B   || int'(par_addr) >= PAR_FC_B + FC_O)           bad_ranges++;
            end
            if (res_we) begin
                res_writes++;
                if (!busy) we_idle++;
                if (int'(res_addr) >= FC_O) oor_writes++;
                else begin
                    if (int'(res_addr) != next_idx) order_errs++;
                    res_mem[res_addr] = res_wdata;
                end
                next_idx = int'(res_addr) + 1;
            end
            if (done) begin arg_at_done = argmax; done_count++; end
            if (done && prev_done) wide_done++;
            if (done && !busy)     done_no_busy++;
            prev_done = done;
        end
    end

    task automatic clear_capture();
        begin
            for (int i = 0; i < 16; i++) res_mem[i] = 32'sh0BADF00D;
            res_writes = 0; next_idx = 0; order_errs = 0; oor_writes = 0; we_idle = 0;
            bad_ranges = 0; wide_done = 0; done_no_busy = 0; done_count = 0;
            arg_at_done = 4'hF; prev_done = 1'b0;
        end
    endtask

    task automatic pulse_start();
        begin
            @(negedge clk); start = 1'b1;
            @(negedge clk); start = 1'b0;
        end
    endtask

    // ----- expected values (set by the caller before run_once) -----------------
    int exp_logit [0:9];
    int exp_arg;

    // behavioral model: reads the SAME arrays the engine reads
    int model_logit [0:9];
    int model_arg;
    task automatic compute_model();
        longint acc;
        int best;
        begin
            for (int o = 0; o < FC_O; o++) begin
                acc = 0;
                for (int i = 0; i < FLAT; i++)
                    acc += longint'(int'(src_mem[i])) *                     // pixel: unsigned
                           longint'($signed(xmem.wgt[WGT_FC_BASE + o * FLAT + i])); // weight: signed
                acc += longint'($signed(xmem.par[PAR_FC_B + o]));
                model_logit[o] = int'(acc);
            end
            best = 0;
            for (int o = 1; o < FC_O; o++)
                if (model_logit[o] > model_logit[best]) best = o;           // ties -> lowest index
            model_arg = best;
        end
    endtask

    // Run the engine once and compare with exp_logit[] / exp_arg.
    task automatic run_once(input string tag, output int errors);
        int cycles;
        begin
            errors = 0;
            armed = 1'b0;
            @(negedge clk);
            clear_capture();
            armed = 1'b1;
            pulse_start();

            cycles = 0;
            while (!done && cycles < 20_000) begin @(posedge clk); cycles++; end
            repeat (4) @(posedge clk);
            armed = 1'b0;

            if (cycles >= 20_000) begin $display("    FAIL %s: done never asserted", tag); errors++; end
            if (res_writes != FC_O) begin $display("    FAIL %s: expected %0d result writes, saw %0d", tag, FC_O, res_writes); errors++; end
            if (order_errs != 0)   begin $display("    FAIL %s: result addresses not written 0..9 in order", tag); errors++; end
            if (oor_writes != 0)   begin $display("    FAIL %s: %0d writes to result words >= 10", tag, oor_writes); errors++; end
            if (we_idle != 0)      begin $display("    FAIL %s: result write while busy_o low", tag); errors++; end
            if (bad_ranges != 0)   begin $display("    FAIL %s: %0d out-of-range source/weight/param reads", tag, bad_ranges); errors++; end
            if (wide_done != 0)    begin $display("    FAIL %s: done_o was high for more than 1 cycle", tag); errors++; end
            if (done_no_busy != 0)   begin $display("    FAIL %s: busy_o low while done_o is high (must stay high through done)", tag); errors++; end
            if (busy)              begin $display("    FAIL %s: busy_o still high after done", tag); errors++; end
            if (done_count != 1)   begin $display("    FAIL %s: done_o pulsed %0d times", tag, done_count); errors++; end

            for (int o = 0; o < FC_O; o++) begin
                if (res_mem[o] !== exp_logit[o]) begin
                    errors++;
                    if (errors < 8) $display("    MISMATCH %s logit %0d: got %0d expected %0d", tag, o, res_mem[o], exp_logit[o]);
                end
            end
            if (arg_at_done !== 4'(exp_arg)) begin
                errors++;
                $display("    MISMATCH %s argmax at done_o: got %0d expected %0d", tag, arg_at_done, exp_arg);
            end else if (argmax !== 4'(exp_arg)) begin
                errors++;
                $display("    MISMATCH %s argmax changed after done_o: now %0d expected %0d", tag, argmax, exp_arg);
            end

            if (errors == 0) $display("  ok   %-40s argmax %0d  %0d cycles", tag, exp_arg, cycles);
            else             $display("  FAIL %-40s %0d problems", tag, errors);
        end
    endtask

    // Check the model against the model-independent expectation, then run.
    task automatic run_vs_model(input string tag, output int errors);
        begin
            compute_model();
            for (int o = 0; o < FC_O; o++) exp_logit[o] = model_logit[o];
            exp_arg = model_arg;
            run_once(tag, errors);
        end
    endtask

    // ----- helpers to build directed cases ----------------------------------------
    task automatic fresh_zero();            // all weights 0, all biases 0, pixels 0
        begin
            xmem.clear();
            for (int i = 0; i < P2_ELEMS; i++) src_mem[i] = 8'h00;
        end
    endtask
    task automatic set_bias(input int o, input int b);
        begin xmem.par[PAR_FC_B + o] = b; end
    endtask
    task automatic set_all_bias(input int b);
        begin for (int o = 0; o < FC_O; o++) set_bias(o, b); end
    endtask
    task automatic set_wgt_row(input int o, input int w);
        begin for (int i = 0; i < FLAT; i++) xmem.wgt[WGT_FC_BASE + o * FLAT + i] = 8'(w); end
    endtask
    task automatic set_all_src(input int v);
        begin for (int i = 0; i < P2_ELEMS; i++) src_mem[i] = 8'(v); end
    endtask

    int total_errors = 0;
    int e;
    logic [31:0] ex [0:15];

    string vecs [6] = '{
        "OoOFinalProject-Files/tb/vectors/v0_box",
        "OoOFinalProject-Files/tb/vectors/v1_ramp",
        "OoOFinalProject-Files/tb/vectors/v2_random",
        "OoOFinalProject-Files/tb/vectors/v3_zeros",
        "OoOFinalProject-Files/tb/vectors/v4_ones",
        "OoOFinalProject-Files/tb/vectors/v5_offset" };

    task automatic load_vector(input string dir);
        begin
            xmem.load(dir);
            $readmemh({dir, "/golden_p2.hex"}, src_mem);
            $readmemh({dir, "/expected.hex"},  ex);
            for (int o = 0; o < FC_O; o++) exp_logit[o] = int'(ex[o]);
            exp_arg = int'(ex[RES_ARGMAX]);
        end
    endtask

    initial begin
        $display("=== fc ===");
        rst_n = 1'b0;
        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;

        // ---- Part 1: the six golden vectors ------------------------------------
        foreach (vecs[i]) begin
            load_vector(vecs[i]);
            // the model must agree with the golden file, or the random part means nothing
            compute_model();
            for (int o = 0; o < FC_O; o++)
                if (model_logit[o] !== exp_logit[o]) begin
                    $display("    TB BUG: model logit %0d = %0d but expected.hex says %0d", o, model_logit[o], exp_logit[o]);
                    total_errors++;
                end
            if (model_arg !== exp_arg) begin
                $display("    TB BUG: model argmax %0d but expected.hex says %0d", model_arg, exp_arg);
                total_errors++;
            end
            run_once(vecs[i], e);
            total_errors += e;
        end

        // ---- Part 2: directed argmax / signedness --------------------------------
        $display("  -- directed");
        fresh_zero();                                   run_vs_model("all zero (tie -> index 0)", e);   total_errors += e;
        fresh_zero(); set_all_bias(5);                  run_vs_model("all bias equal (tie -> 0)", e);   total_errors += e;
        fresh_zero(); set_bias(9, 100);                 run_vs_model("max at index 9", e);              total_errors += e;
        fresh_zero(); set_bias(0, 100);                 run_vs_model("max at index 0", e);              total_errors += e;
        fresh_zero(); set_all_bias(-50); set_bias(4, -1); run_vs_model("all negative, max -1 at 4", e); total_errors += e;
        fresh_zero(); set_all_bias(10); set_bias(2, 77); set_bias(7, 77);
                                                        run_vs_model("tie for max at 2 and 7 -> 2", e); total_errors += e;
        fresh_zero(); set_all_bias(32'sh80000000); set_bias(6, 32'sh7FFFFFFF);
                                                        run_vs_model("INT_MAX at 6, rest INT_MIN", e);  total_errors += e;
        fresh_zero(); set_all_bias(32'sh80000000);      run_vs_model("all INT_MIN (tie -> 0)", e);      total_errors += e;
        fresh_zero(); for (int o = 0; o < FC_O; o++) set_bias(o, o * 10);
                                                        run_vs_model("ascending biases -> 9", e);       total_errors += e;
        fresh_zero(); for (int o = 0; o < FC_O; o++) set_bias(o, -o);
                                                        run_vs_model("descending biases -> 0", e);      total_errors += e;
        // pixel is UNSIGNED: 255 * +127 must be positive, 255 * -128 negative
        fresh_zero(); set_all_src(255); set_wgt_row(1, 127); set_wgt_row(0, -128);
                                                        run_vs_model("pixel 255 x weight +127/-128", e); total_errors += e;
        if (exp_logit[1] != 255 * 127 * 48 || exp_logit[0] != -128 * 255 * 48) begin
            $display("    TB BUG: directed signedness case did not produce the expected sums");
            total_errors++;
        end
        // bias is added once per output (not once per tap, not shifted)
        fresh_zero(); set_all_src(1); set_wgt_row(3, 1); set_bias(3, 1000);
                                                        run_vs_model("bias added once, no shift", e);   total_errors += e;

        // ---- Part 3: random trials vs the model ----------------------------------
        $display("  -- random (300 trials)");
        begin
            int bad = 0;
            int a, b;
            for (int t = 0; t < 300; t++) begin
                fresh_zero();
                for (int i = 0; i < P2_ELEMS; i++) src_mem[i] = 8'($urandom_range(0, 255));
                for (int i = 0; i < FC_O * FLAT; i++) xmem.wgt[WGT_FC_BASE + i] = 8'($urandom_range(0, 255));
                for (int o = 0; o < FC_O; o++)
                    set_bias(o, (t % 3 == 0) ? (int'($urandom) >>> 2)                 // up to +-2^29
                                             : (int'($urandom_range(0, 200000)) - 100000));
                if (t % 5 == 0) begin                       // force a tie for the maximum
                    a = $urandom_range(0, 8);
                    b = $urandom_range(a + 1, 9);
                    for (int o = 0; o < FC_O; o++) set_bias(o, int'($urandom_range(0, 2000)) - 1000);
                    for (int i = 0; i < FLAT; i++)
                        xmem.wgt[WGT_FC_BASE + b * FLAT + i] = xmem.wgt[WGT_FC_BASE + a * FLAT + i];
                    set_bias(a, 5_000_000);
                    set_bias(b, 5_000_000);
                end
                compute_model();
                for (int o = 0; o < FC_O; o++) exp_logit[o] = model_logit[o];
                exp_arg = model_arg;
                // quiet run: only print on failure
                begin
                    int cyc;
                    armed = 1'b0; @(negedge clk); clear_capture(); armed = 1'b1; pulse_start();
                    cyc = 0;
                    while (!done && cyc < 20_000) begin @(posedge clk); cyc++; end
                    repeat (4) @(posedge clk);
                    armed = 1'b0;
                    e = 0;
                    if (cyc >= 20_000 || res_writes != FC_O || order_errs != 0 || oor_writes != 0 ||
                        we_idle != 0 || bad_ranges != 0 || wide_done != 0 || done_count != 1 || busy) e++;
                    for (int o = 0; o < FC_O; o++) if (res_mem[o] !== exp_logit[o]) e++;
                    if (arg_at_done !== 4'(exp_arg) || argmax !== 4'(exp_arg)) e++;
                    if (e != 0) begin
                        bad++;
                        if (bad <= 5) begin
                            $display("  FAIL random trial %0d: argmax got %0d expected %0d, writes=%0d", t, arg_at_done, exp_arg, res_writes);
                            for (int o = 0; o < FC_O; o++)
                                if (res_mem[o] !== exp_logit[o])
                                    $display("    logit %0d got %0d expected %0d", o, res_mem[o], exp_logit[o]);
                        end
                    end
                end
            end
            if (bad == 0) $display("  ok   300 random trials");
            else          $display("  FAIL %0d of 300 random trials", bad);
            total_errors += bad;
        end

        // ---- Part 4: reset in the middle of a run -----------------------------------
        $display("  -- reset in the middle of a run");
        for (int k = 0; k < 3; k++) begin
            load_vector(vecs[2]);
            armed = 1'b0;
            pulse_start();
            repeat (40 + 190 * k) @(posedge clk);            // inside a logit's MAC / wait / write
            @(negedge clk); rst_n = 1'b0;
            repeat (3) @(posedge clk);
            @(negedge clk); rst_n = 1'b1;
            @(posedge clk); #1;
            if (busy || done || res_we) begin
                $display("    FAIL engine not idle after reset (busy=%b done=%b we=%b)", busy, done, res_we);
                total_errors++;
            end
            run_once($sformatf("after reset at cycle %0d", 40 + 190 * k), e);
            total_errors += e;
        end

        $display("");
        if (total_errors == 0) $display("FC PASS");
        else                   $display("FC FAIL (%0d problems)", total_errors);
        $finish;
    end

    initial begin
        #500_000_000;
        $display("TIMEOUT");
        $fatal(1);
    end
endmodule
