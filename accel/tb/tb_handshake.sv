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
// Run:        sh accel/run.sh tb_handshake
// Prints:     ok / FAIL per case, then HANDSHAKE PASS / HANDSHAKE FAIL
// Status:     DONE (harness)
// Note:       Result checks read dut.res by hierarchical name (see tb_top.sv).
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
    int reset_points [14] = '{1, 2, 5, 17, 18, 100, 30000, 51870, 53000, 60000, 69500, 69700, 70100, 70152};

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
        foreach (reset_points[p]) begin
            @(negedge clk);
            csr_if.memory_location = 32'h000;
            csr_if.length          = IMG_PIXELS;
            csr_if.activate        = 1'b1;
            repeat (reset_points[p]) @(posedge clk);
            do_reset();                                      // drops activate, pulses reset
            if (csr_if.done || csr_if.error || dbg_busy)
                fail($sformatf("not idle after reset at cycle %0d (done=%b error=%b busy=%b)",
                               reset_points[p], csr_if.done, csr_if.error, dbg_busy));
            repeat (5) @(posedge clk);
            if (csr_if.done || dbg_busy) fail($sformatf("job restarted after reset at cycle %0d", reset_points[p]));
            job(32'h000, IMG_PIXELS, 1'b0, 0, 1'b0, 1'b0);
            check_result($sformatf("after reset at cycle %0d", reset_points[p]));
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
