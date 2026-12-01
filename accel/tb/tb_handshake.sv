// =============================================================================
// tb_handshake.sv -- CSR protocol tests for accelerator_top
//
// Task:       Tests the activate / done / error handshake and the debug
//             outputs, using the real engines (a good job takes ~70k cycles).
//             Cases:
//              C01 quiet after reset; changing the CSR values with activate low
//                  does nothing
//              C02 good job: done held 3+ cycles while activate is held, error
//                  low, busy low while done, done and error clear after activate
//                  drops, result correct, dbg_cycles_o == cycles busy was high
//              C03 the same job twice gives the same answer
//              C04 image offset 0x400 (vector v5)
//              C05 offsets 0x123 and 1264 (highest legal) give v0's answer
//              C06 bad offsets 1265, 0x7FF, 0x800, 0x80000000, 0xFFFFFFFF: error
//                  raised, done raised quickly (no hang), MAGIC cleared
//              C07 bad lengths 0, 1, 123, 783, 785, 1568, 0xFFFFFFFF: same
//              C08 a good job right after the errors is correct
//              C09 activate held 400 cycles after done: done stays up, the job
//                  does NOT restart (busy rises once), then done clears
//              C10 activate as a ONE-cycle pulse still runs the job to the end
//              C11 CSR values are latched: changing memory_location / length
//                  after activate does not affect the running job
//              C12 reset in the middle of a job at 14 different points (every
//                  state: CHECK, CLEAR_RES, conv1, pool1, conv2, pool2, fc,
//                  WRITE_RES, DONE): done/error/busy low after reset and the
//                  next job is correct
//                  (every good job also checks that MAGIC is written LAST: when MAGIC
//                  first appears, the 10 logits and the digit are already final)
//              C13 busy is high during the job and low when idle (the gap the
//                  earlier suite missed)
//              C14 a second activate pulse while the job is running neither restarts
//                  nor corrupts it (busy rises once, result correct)
//              C15 back-to-back jobs with ZERO idle cycles between them (activate
//                  raised the cycle after done clears)
//              C16 constrained-random CSR fuzz: 40 jobs mixing good / bad offsets
//                  and lengths, held vs pulsed activate, random hold times, and
//                  random mid-job resets; every outcome is predicted and checked
//              Monitors that run through the WHOLE simulation: done/error/busy are
//              never X after reset, error never appears without done, and done and
//              busy are never high together.
//              C12's reset points are scaled to the measured job length, and the
//              case fails if a reset point lands after the job already finished.
// Run:        sh accel/run.sh tb_handshake
// Prints:     ok / FAIL per case, then HANDSHAKE PASS / HANDSHAKE FAIL
// Status:     DONE (harness)
// Note:       Result checks read dut.res by hierarchical name (see tb_top.sv).
//
// WHAT THIS TESTS
//   The CSR-facing protocol of accelerator_top (activate / done / error and the
//   debug outputs) with the real engines running underneath. In plain words:
//   the accelerator starts only when told, finishes with done held until the
//   CPU drops activate, rejects bad offsets and lengths with error (and clears
//   MAGIC), latches its configuration, survives a reset at any point in a job,
//   and recovers afterwards. C14-C16 and the monitors add a second activate pulse
//   mid-job, back-to-back jobs, and a 40-job random fuzz.
// WHAT IT DOES NOT TEST
//   The real CSR unit or the CPU driving these signals, or timing behavior on an FPGA.
// IF IT FAILS
//   The case name tells you which rule broke; look at the control state machine in
//   accelerator_top.sv (S_IDLE .. S_ERR_DONE) and how it latches loc_q / len_q.
// =============================================================================
module tb_handshake;
    import accelerator_cnn_pkg::*;

    localparam int GOOD_LIMIT = 2_000_000;   // instructors' guard for a good job
    localparam int BAD_LIMIT  = 200;         // a rejected job must finish almost at once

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

    // ----- busy monitor -------------------------------------------------------------
    int   busy_cnt = 0, busy_rises = 0;
    logic prev_busy = 1'b0;
    always @(posedge clk) begin
        if (dbg_busy) busy_cnt++;
        if (dbg_busy && !prev_busy) busy_rises++;
        prev_busy = dbg_busy;
    end

    // ----- whole-simulation protocol monitors -----------------------------------------
    int   mon_x = 0, mon_err_nodone = 0, mon_done_busy = 0;
    logic mon_live = 1'b0, prev_rst_n = 1'b0;
    always @(posedge clk) begin
        if (mon_live && rst_n && prev_rst_n) begin
            if ($isunknown({csr_if.done, csr_if.error, dbg_busy})) mon_x++;
            if (csr_if.error === 1'b1 && csr_if.done !== 1'b1)     mon_err_nodone++;
            if (csr_if.done  === 1'b1 && dbg_busy === 1'b1)        mon_done_busy++;
        end
        prev_rst_n = rst_n;
    end

    logic [31:0] ex [0:15];
    logic [7:0]  img_copy [0:IMG_PIXELS-1];

    // ----- "MAGIC is written LAST" monitor -------------------------------------------------
    // The first cycle MAGIC is visible in RES, every other result word (10 logits and
    // the digit) must already hold its final value (ex[], set by load_vec).
    int   magic_early = 0;
    logic prev_magic  = 1'b0;
    always @(posedge clk) begin
        if (dut.res[RES_MAGIC] === MAGIC && !prev_magic) begin
            for (int i = 0; i < RES_ARGMAX + 1; i++)
                if (dut.res[i] !== ex[i]) magic_early++;
        end
        prev_magic = (dut.res[RES_MAGIC] === MAGIC);
    end

    // ----- case bookkeeping ----------------------------------------------------------
    int    total_errors = 0;
    int    case_err;
    string case_name;

    task automatic begin_case(input string name);
        begin case_name = name; case_err = 0; end
    endtask
    task automatic fail(input string msg);
        begin case_err++; $display("    FAIL %s", msg); end
    endtask
    task automatic end_case();
        begin
            total_errors += case_err;
            if (case_err == 0) $display("  ok   %s", case_name);
            else               $display("  FAIL %s (%0d problems)", case_name, case_err);
        end
    endtask

    // ----- vectors ---------------------------------------------------------------------
    localparam string V0 = "OoOFinalProject-Files/tb/vectors/v0_box";
    localparam string V5 = "OoOFinalProject-Files/tb/vectors/v5_offset";

    task automatic load_vec(input string dir);      // image at offset 0, expected.hex remembered
        begin
            xmem.load(dir);
            $readmemh({dir, "/expected.hex"}, ex);
            for (int i = 0; i < IMG_PIXELS; i++) img_copy[i] = xmem.img[i];
        end
    endtask

    task automatic place_image(input int offset);   // image at `offset`, garbage everywhere else
        begin
            for (int i = 0; i < IMG_MEM_BYTES; i++) xmem.img[i] = 8'hC3 ^ 8'(i * 5);
            for (int i = 0; i < IMG_PIXELS; i++)    xmem.img[offset + i] = img_copy[i];
        end
    endtask

    task automatic check_result(input string what);
        begin
            for (int i = 0; i < RES_WORDS; i++)
                if (dut.res[i] !== ex[i])
                    fail($sformatf("%s: RES word %0d got %08h expected %08h", what, i, dut.res[i], ex[i]));
        end
    endtask

    // ----- low-level CSR driving ---------------------------------------------------------
    task automatic do_reset();
        begin
            csr_if.activate        = 1'b0;
            csr_if.memory_location = '0;
            csr_if.length          = '0;
            rst_n = 1'b0;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1;
            @(posedge clk); #1;
            mon_live = 1'b1;
        end
    endtask

    // One complete job with every protocol check.
    //   exp_err    : the job must raise error (bad length / offset)
    //   hold_extra : extra cycles to keep activate high after done
    //   pulse      : drive activate for ONE cycle instead of holding it
    //   latch_test : scramble memory_location/length 50 cycles after activate
    task automatic job(input logic [31:0] loc, input logic [31:0] len, input bit exp_err,
                       input int hold_extra, input bit pulse, input bit latch_test);
        int cycles, guard, limit;
        logic [31:0] cyc_seen;
        begin
            limit = exp_err ? BAD_LIMIT : GOOD_LIMIT;
            // garbage in the result block first: simulation memories start at 0, so a job
            // that forgets to clear or overwrite a RES word would otherwise go unnoticed
            // (a rejected job must still leave MAGIC == 0, so it is dirtied too)
            for (int i = 0; i < RES_WORDS; i++) dut.res[i] = 32'hDEAD_BEE0 + i;
            busy_cnt = 0; busy_rises = 0;
            cycles = 0;
            @(negedge clk);
            csr_if.memory_location = loc;
            csr_if.length          = len;
            csr_if.activate        = 1'b1;
            if (pulse) begin
                @(negedge clk);
                csr_if.activate = 1'b0;
            end

            while (!csr_if.done && cycles < limit) begin
                @(posedge clk); cycles++;
                if (latch_test && cycles == 50) begin
                    csr_if.memory_location = 32'h7FF;       // would be an error if it were re-read
                    csr_if.length          = 32'd5;
                end
            end

            if (!csr_if.done) begin
                fail($sformatf("done never asserted (waited %0d cycles)", limit));
                do_reset();
            end else begin
                if (csr_if.error !== exp_err)
                    fail($sformatf("error is %b but expected %b", csr_if.error, exp_err));
                if (dbg_busy) fail("dbg_busy_o is high while done is high");
                if (!exp_err && cycles < 1000) fail($sformatf("a good job finished in only %0d cycles", cycles));
                cyc_seen = dbg_cycles;

                if (!pulse) begin
                    // done is a LEVEL that survives until activate drops
                    for (int k = 0; k < 3 + hold_extra; k++) begin
                        @(posedge clk);
                        if (!csr_if.done)                fail($sformatf("done dropped %0d cycles after rising while activate is held", k + 1));
                        if (csr_if.error !== exp_err)    fail("error changed while done was held");
                        if (dbg_busy)                    fail("dbg_busy_o high while done is held");
                    end
                    @(negedge clk);
                    csr_if.activate = 1'b0;
                end
                guard = 0;
                while (csr_if.done && guard < 1000) begin @(posedge clk); guard++; end
                if (csr_if.done)  fail("done did not clear within 1000 cycles after activate dropped");
                if (csr_if.error) fail("error did not clear after activate dropped");

                // no spontaneous restart
                for (int k = 0; k < 30; k++) begin
                    @(posedge clk);
                    if (dbg_busy || csr_if.done) begin
                        fail("activity (busy or done) after the job finished with activate low");
                        k = 30;
                    end
                end

                if (magic_early != 0) begin
                    fail($sformatf("MAGIC became visible before the other result words were final (%0d words)", magic_early));
                    magic_early = 0;
                end
                if (busy_rises != 1)
                    fail($sformatf("dbg_busy_o rose %0d times (expected exactly 1)", busy_rises));
                if (int'(dbg_cycles) != busy_cnt)
                    fail($sformatf("dbg_cycles_o = %0d but dbg_busy_o was high %0d cycles", dbg_cycles, busy_cnt));
                if (int'(cyc_seen) != int'(dbg_cycles) && !pulse)
                    fail("dbg_cycles_o changed after done");
            end
        end
    endtask

    // a rejected job: must raise error quickly, and clear MAGIC
    task automatic bad_job(input logic [31:0] loc, input logic [31:0] len, input string why);
        begin
            job(loc, len, 1'b1, 0, 1'b0, 1'b0);
            if (dut.res[RES_MAGIC] !== 32'h0)
                fail($sformatf("%s: MAGIC not cleared after a rejected job (%08h)", why, dut.res[RES_MAGIC]));
        end
    endtask

    // ===================================================================================
    int e_before;
    // base reset points were chosen for a ~70152-cycle job; C12 scales the large ones to the
    // measured job length so every state (conv1 ... WRITE_RES, DONE) is still interrupted
    int reset_points [14] = '{1, 2, 5, 17, 18, 100, 30000, 51870, 53000, 60000, 69500, 69700, 70100, 70152};
    int job_cycles = 0;
    int rp;
    logic [31:0] rng = 32'hC5A11E01;
    function automatic logic [31:0] rnd();     // xorshift32, deterministic
        rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
        return rng;
    endfunction

    initial begin
        $display("=== accelerator_top handshake ===");
        do_reset();

        // ---- C01 quiet after reset -------------------------------------------------
        begin_case("C01 idle after reset; CSR values change with activate low");
        e_before = busy_rises;
        repeat (20) @(posedge clk);
        if (csr_if.done || csr_if.error || dbg_busy) fail("done/error/busy not low after reset");
        for (int k = 0; k < 60; k++) begin
            @(negedge clk);
            csr_if.memory_location = $urandom;
            csr_if.length          = $urandom;
            @(posedge clk);
            if (csr_if.done || csr_if.error || dbg_busy) begin fail("reacted to CSR values without activate"); k = 60; end
        end
        if (busy_rises != e_before) fail("a job started without activate");
        csr_if.memory_location = '0; csr_if.length = '0;
        end_case();

        // ---- C02 a good job, every protocol check ----------------------------------------
        begin_case("C02 good job: handshake, busy, cycle count, result");
        load_vec(V0);
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("v0");
        end_case();

        // ---- C03 same job twice -------------------------------------------------------------
        begin_case("C03 same job twice");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("second run");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("third run");
        end_case();

        // ---- C04 offset 0x400 -----------------------------------------------------------------
        begin_case("C04 image offset 0x400 (v5)");
        load_vec(V5);
        job(32'h400, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("v5 @0x400");
        end_case();

        // ---- C05 offsets 0x123 and 1264 (highest legal), same data as v0 -------------------------
        begin_case("C05 offsets 0x123 and 1264 (highest legal) give v0's answer");
        load_vec(V0);
        place_image(32'h123);
        job(32'h123, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("offset 0x123");
        place_image(1264);
        job(32'd1264, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("offset 1264");
        end_case();

        // ---- C06 bad offsets ----------------------------------------------------------------------
        begin_case("C06 bad offsets raise error, finish quickly, clear MAGIC");
        load_vec(V0);
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);       // MAGIC is set now
        bad_job(32'd1265,      IMG_PIXELS, "offset 1265");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);       // set MAGIC again
        bad_job(32'h7FF,       IMG_PIXELS, "offset 0x7FF");
        bad_job(32'h800,       IMG_PIXELS, "offset 0x800");
        bad_job(32'h8000_0000, IMG_PIXELS, "offset 0x80000000");
        bad_job(32'hFFFF_FFFF, IMG_PIXELS, "offset 0xFFFFFFFF (32-bit wraparound trap)");
        end_case();

        // ---- C07 bad lengths --------------------------------------------------------------------------
        begin_case("C07 bad lengths raise error, finish quickly, clear MAGIC");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        bad_job(32'h000, 32'd0,         "length 0");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        bad_job(32'h000, 32'd1,         "length 1");
        bad_job(32'h000, 32'd123,       "length 123 (instructors' case)");
        bad_job(32'h000, IMG_PIXELS - 1, "length 783");
        bad_job(32'h000, IMG_PIXELS + 1, "length 785");
        bad_job(32'h000, 32'd1568,      "length 1568");
        bad_job(32'h000, 32'hFFFF_FFFF, "length 0xFFFFFFFF");
        end_case();

        // ---- C08 recovery ---------------------------------------------------------------------------------
        begin_case("C08 good job right after errors is correct");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("after errors");
        end_case();

        // ---- C09 activate held long after done -------------------------------------------------------------
        begin_case("C09 activate held 400 cycles after done: no restart");
        job(32'h000, IMG_PIXELS, 1'b0, 400, 1'b0, 1'b0);     // job() checks busy_rises == 1
        check_result("held activate");
        end_case();

        // ---- C10 activate as a one-cycle pulse ----------------------------------------------------------------
        begin_case("C10 one-cycle activate pulse still runs the whole job");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b1, 1'b0);
        check_result("pulse activate");
        end_case();

        // ---- C11 CSR values latched --------------------------------------------------------------------------------
        begin_case("C11 memory_location/length latched at activate");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b1);
        check_result("latched config");
        end_case();

        // ---- C12 reset in the middle of a job ---------------------------------------------------------------------------
        begin_case("C12 reset at 14 points through the job, then a correct job");
        // measure this build's job length first
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        job_cycles = int'(dbg_cycles);
        $display("         (measured job length %0d cycles; reset points scaled from 70152)", job_cycles);
        foreach (reset_points[p]) begin
            rp = (reset_points[p] >= 1000) ? (reset_points[p] * job_cycles) / 70152 : reset_points[p];
            if (rp < 1) rp = 1;
            @(negedge clk);
            csr_if.memory_location = 32'h000;
            csr_if.length          = IMG_PIXELS;
            csr_if.activate        = 1'b1;
            repeat (rp) @(posedge clk);
            // all but the last two points must interrupt the job, not follow it
            if (p < 12 && csr_if.done) fail($sformatf("reset point %0d (cycle %0d) is after the job already finished", p, rp));
            do_reset();                                      // drops activate, pulses reset
            if (csr_if.done || csr_if.error || dbg_busy)
                fail($sformatf("not idle after reset at cycle %0d (done=%b error=%b busy=%b)",
                               rp, csr_if.done, csr_if.error, dbg_busy));
            repeat (5) @(posedge clk);
            if (csr_if.done || dbg_busy) fail($sformatf("job restarted after reset at cycle %0d", rp));
            job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
            check_result($sformatf("after reset at cycle %0d", rp));
        end
        // reset while done is being held
        @(negedge clk);
        csr_if.memory_location = 32'h000; csr_if.length = 32'd123; csr_if.activate = 1'b1;
        repeat (30) @(posedge clk);
        if (!csr_if.done) fail("bad job did not reach done before the held-done reset test");
        do_reset();
        if (csr_if.done || csr_if.error) fail("done/error still set after reset during done");
        job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
        check_result("after reset during done");
        end_case();

        // ---- C13 busy is high while working, low when idle (the old gap) --------------------------------------------------
        begin_case("C13 dbg_busy_o high while working, low when idle");
        begin
            int high_cycles = 0, low_idle = 0;
            @(negedge clk);
            csr_if.memory_location = 32'h000; csr_if.length = IMG_PIXELS; csr_if.activate = 1'b1;
            for (int k = 0; k < 1000; k++) begin
                @(posedge clk);
                if (dbg_busy) high_cycles++;
            end
            if (high_cycles < 990) fail($sformatf("dbg_busy_o was high only %0d of the first 1000 cycles", high_cycles));
            while (!csr_if.done) @(posedge clk);
            @(negedge clk); csr_if.activate = 1'b0;
            while (csr_if.done) @(posedge clk);
            for (int k = 0; k < 50; k++) begin @(posedge clk); if (!dbg_busy) low_idle++; end
            if (low_idle != 50) fail($sformatf("dbg_busy_o was low only %0d of 50 idle cycles", low_idle));
        end
        end_case();


        // ---- C14 a second activate pulse while the job is running --------------------------
        begin_case("C14 second activate pulse during a job: no restart, no corruption");
        load_vec(V0);
        begin
            int guard14 = 0;
            for (int i = 0; i < RES_WORDS; i++) dut.res[i] = 32'hDEAD_BEE0 + i;
            busy_cnt = 0; busy_rises = 0;
            @(negedge clk);
            csr_if.memory_location = 32'h000; csr_if.length = IMG_PIXELS; csr_if.activate = 1'b1;
            @(negedge clk); csr_if.activate = 1'b0;
            repeat (job_cycles / 4) @(posedge clk);          // well inside the job
            @(negedge clk); csr_if.activate = 1'b1;          // second pulse
            @(negedge clk); csr_if.activate = 1'b0;
            while (!csr_if.done && guard14 < GOOD_LIMIT) begin @(posedge clk); guard14++; end
            if (!csr_if.done) fail("done never asserted after the double pulse");
            else begin
                if (csr_if.error) fail("error raised by the double pulse");
                check_result("double pulse");
                guard14 = 0;
                while (csr_if.done && guard14 < 1000) begin @(posedge clk); guard14++; end
                repeat (200) @(posedge clk);
                if (dbg_busy || csr_if.done) fail("a second job started after the double pulse");
                if (busy_rises != 1) fail($sformatf("dbg_busy_o rose %0d times (expected 1)", busy_rises));
                if (int'(dbg_cycles) != busy_cnt) fail($sformatf("dbg_cycles_o %0d != busy cycles %0d", dbg_cycles, busy_cnt));
            end
        end
        end_case();

        // ---- C15 back-to-back jobs, zero idle cycles --------------------------------------------
        begin_case("C15 back-to-back jobs: activate raised the cycle after done clears");
        begin
            int g15;
            for (int n = 0; n < 3; n++) begin
                for (int i = 0; i < RES_WORDS; i++) dut.res[i] = 32'hDEAD_BEE0 + i;
                @(negedge clk);
                csr_if.memory_location = 32'h000; csr_if.length = IMG_PIXELS; csr_if.activate = 1'b1;
                g15 = 0;
                while (!csr_if.done && g15 < GOOD_LIMIT) begin @(posedge clk); g15++; end
                if (!csr_if.done) begin fail($sformatf("job %0d: done never asserted", n)); n = 3; end
                else begin
                    check_result($sformatf("back-to-back job %0d", n));
                    @(negedge clk); csr_if.activate = 1'b0;
                    g15 = 0;
                    while (csr_if.done && g15 < 1000) begin @(posedge clk); g15++; end
                    if (csr_if.done) begin fail("done did not clear"); n = 3; end
                end
            end
            repeat (50) @(posedge clk);
        end
        end_case();

        // ---- C16 constrained-random CSR fuzz ------------------------------------------------------
        begin_case("C16 random CSR fuzz: 40 mixed jobs, outcomes predicted and checked");
        begin
            int n_good = 0, n_bad = 0, n_rst = 0;
            logic [31:0] loc16, len16;
            int off16, kind16, hold16, rcy16;
            for (int it = 0; it < 40; it++) begin
                kind16 = int'(rnd() % 10);
                hold16 = int'(rnd() % 20);
                if (kind16 <= 3) begin                       // good job, random offset, held or pulsed
                    off16 = int'(rnd() % 1265);              // 0..1264 is the legal range
                    place_image(off16);
                    job(32'(off16), IMG_PIXELS, 1'b0, hold16, (rnd() % 2) == 0, 1'b0);
                    check_result($sformatf("fuzz %0d good off=%0d", it, off16));
                    n_good++;
                end else if (kind16 <= 5) begin              // bad offset, good length
                    loc16 = 32'd1265 + (rnd() % 800);
                    if (rnd() % 4 == 0) loc16 = rnd() | 32'h8000_0000;
                    bad_job(loc16, IMG_PIXELS, $sformatf("fuzz %0d bad off=%0h", it, loc16));
                    n_bad++;
                end else if (kind16 <= 7) begin              // good offset, bad length
                    len16 = rnd() % 2000;
                    if (len16 == IMG_PIXELS) len16 = 32'd783;
                    if (rnd() % 4 == 0) begin len16 = rnd(); if (len16 == IMG_PIXELS) len16 = 32'd1; end
                    bad_job(32'(rnd() % 1265), len16, $sformatf("fuzz %0d bad len=%0d", it, len16));
                    n_bad++;
                end else if (kind16 == 8) begin              // reset at a random point, then a good job
                    off16 = int'(rnd() % 1265);
                    place_image(off16);
                    rcy16 = 1 + int'(rnd() % (job_cycles - 10));
                    @(negedge clk);
                    csr_if.memory_location = 32'(off16); csr_if.length = IMG_PIXELS; csr_if.activate = 1'b1;
                    repeat (rcy16) @(posedge clk);
                    do_reset();
                    if (csr_if.done || csr_if.error || dbg_busy) fail($sformatf("fuzz %0d: not idle after reset at %0d", it, rcy16));
                    job(32'(off16), IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
                    check_result($sformatf("fuzz %0d after reset at %0d", it, rcy16));
                    n_rst++;
                end else begin                               // both bad
                    bad_job(32'd1265 + (rnd() % 100), 32'd1 + (rnd() % 700), $sformatf("fuzz %0d both bad", it));
                    n_bad++;
                end
            end
            $display("         (fuzz: %0d good, %0d rejected, %0d reset-recovery jobs)", n_good, n_bad, n_rst);
        end
        end_case();

        // ---- whole-simulation monitors ----------------------------------------------------------------
        begin_case("MON protocol monitors over the whole simulation");
        if (mon_x != 0)           fail($sformatf("done/error/busy were X or Z on %0d cycles after reset", mon_x));
        if (mon_err_nodone != 0)  fail($sformatf("error was high without done on %0d cycles", mon_err_nodone));
        if (mon_done_busy != 0)   fail($sformatf("done and dbg_busy_o were both high on %0d cycles", mon_done_busy));
        end_case();

        $display("");
        if (total_errors == 0) $display("HANDSHAKE PASS");
        else                   $display("HANDSHAKE FAIL (%0d problems)", total_errors);
        $finish;
    end

    initial begin
        repeat (200) #100_000_000;       // 2e10 time units
        $display("HANDSHAKE TIMEOUT");
        $fatal(1);
    end
endmodule
