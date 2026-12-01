// =============================================================================
// tb_pool.sv -- test for pool_engine (pool1 and pool2)
//
// Task:       pool1: source array preloaded from golden_a1.hex (1728), engine
//             IN_W=24 OUT_W=12 C=3, writes compared with golden_p1.hex (432).
//             pool2: source from golden_a2.hex (192), IN_W=8 OUT_W=4 C=3,
//             compared with golden_p2.hex (48). All six vectors, both layers.
//             Per run it also checks: every output written exactly once, no
//             write or read outside the arrays, done_o is a single-cycle pulse,
//             busy_o stays high through the done_o cycle and is low after it, and (separately) that a reset in the
//             middle of a run leaves the engine idle and the next run correct.
// Run:        sh accel/run.sh tb_pool
// Prints:     ok/FAIL per layer per vector, then POOL PASS / POOL FAIL
// Status:     DONE (harness)
//
// WHAT THIS TESTS
//   pool_engine (2x2 max pooling, 3 channels) for BOTH of its uses in one bench:
//   pool1 (24x24x3 -> 12x12x3, from golden_a1) and pool2 (8x8x3 -> 4x4x3, from golden_a2):
//   - all outputs correct on six vectors, each written exactly once
//   - reads outside the source array return garbage (0xEE), so an over-read corrupts
//     the answer and is also counted
//   - done_o is a one-cycle pulse, busy_o high through it and low after
//   - the same vector twice gives the same result (clean restart)
//   - a reset in the middle of a run leaves the engine idle and the next run correct
//   - at 3-byte words the engine reads and writes whole pixels (all 3 channels at once)
// WHAT IT DOES NOT TEST
//   How the top connects pool to the activation memories (tb_top does).
// IF IT FAILS
//   Look at pool_engine.sv: window addressing, channel handling, word-width logic.
// =============================================================================

// One pool_engine plus its private source array and write capture.
module pool_probe #(
    parameter int    IN_W     = 24,
    parameter int    OUT_W    = 12,
    parameter int    C        = 3,
    parameter int    SRC_N    = 1728,
    parameter int    DST_N    = 432,
    parameter string SRC_FILE  = "golden_a1.hex",
    parameter string GOLD_FILE = "golden_p1.hex",
    parameter string NAME      = "pool1"
) (
    input logic clk,
    input logic rst_n
);
    localparam int LIMIT = 100_000;
    localparam int WB = accel_cfg_pkg::ACT_WORD_BYTES;   // bytes per activation word

    logic        start;
    logic        busy, done;
    logic [10:0] src_addr, dst_addr;
    logic [WB*8-1:0] src_rdata, dst_wdata;
    logic        dst_we;

    logic [7:0] src_mem [0:SRC_N-1];
    logic [7:0] golden  [0:DST_N-1];
    logic [7:0] dst_mem [0:DST_N-1];
    logic       written [0:DST_N-1];

    // an out-of-range read returns garbage (EE) so it also corrupts the answer
    // source word = WB consecutive bytes (address is a pixel index at WB=3)
    always_comb for (int b = 0; b < WB; b++)
        src_rdata[b*8 +: 8] = (int'(src_addr) * WB + b < SRC_N) ? src_mem[int'(src_addr) * WB + b] : 8'hEE;

    pool_engine #(.IN_W(IN_W), .OUT_W(OUT_W), .C(C)) dut (
        .clk_i(clk), .rst_ni(rst_n), .start_i(start),
        .busy_o(busy), .done_o(done),
        .src_addr_o(src_addr), .src_rdata_i(src_rdata),
        .dst_addr_o(dst_addr), .dst_wdata_o(dst_wdata), .dst_we_o(dst_we)
    );

    initial start = 1'b0;

    // ----- monitors ----------------------------------------------------------
    logic armed = 1'b0;
    int   write_count, oor_reads, oor_writes, dup_writes, wide_done, done_no_busy;
    logic prev_done = 1'b0;

    always @(posedge clk) begin
        if (armed) begin
            if (busy && int'(src_addr) * WB >= SRC_N) oor_reads++;
            if (dst_we) begin
                // pool writes the whole word (no byte enable)
                for (int b = 0; b < WB; b++) begin
                    write_count++;
                    if (int'(dst_addr) * WB + b >= DST_N) oor_writes++;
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
            for (int i = 0; i < DST_N; i++) begin dst_mem[i] = 8'h00; written[i] = 1'b0; end
            write_count = 0; oor_reads = 0; oor_writes = 0; dup_writes = 0;
            wide_done = 0; done_no_busy = 0; prev_done = 1'b0;
        end
    endtask

    task automatic pulse_start();
        begin
            @(negedge clk); start = 1'b1;
            @(negedge clk); start = 1'b0;
        end
    endtask

    // Full run on one vector directory; errors = number of problems found.
    task automatic run(input string vdir, output int errors);
        int cycles;
        begin
            errors = 0;
            $readmemh({vdir, "/", SRC_FILE},  src_mem);
            $readmemh({vdir, "/", GOLD_FILE}, golden);
            armed = 1'b0;
            @(negedge clk);
            clear_capture();
            armed = 1'b1;
            pulse_start();

            cycles = 0;
            while (!done && cycles < LIMIT) begin @(posedge clk); cycles++; end
            repeat (4) @(posedge clk);          // let any late/extra writes show up
            armed = 1'b0;

            if (cycles >= LIMIT) begin
                $display("    FAIL %s: done never asserted", NAME); errors++;
            end
            if (write_count != DST_N) begin
                $display("    FAIL %s: expected %0d writes, saw %0d", NAME, DST_N, write_count); errors++;
            end
            if (oor_reads  != 0) begin $display("    FAIL %s: %0d reads outside the source array", NAME, oor_reads);   errors++; end
            if (oor_writes != 0) begin $display("    FAIL %s: %0d writes outside the dest array",  NAME, oor_writes);  errors++; end
            if (dup_writes != 0) begin $display("    FAIL %s: %0d outputs written twice",          NAME, dup_writes);  errors++; end
            if (wide_done  != 0) begin $display("    FAIL %s: done_o was high for more than 1 cycle", NAME);          errors++; end
            if (done_no_busy != 0) begin $display("    FAIL %s: busy_o low while done_o is high (must stay high through done)",       NAME);          errors++; end
            if (busy) begin $display("    FAIL %s: busy_o still high after done", NAME); errors++; end

            for (int i = 0; i < DST_N; i++) begin
                if (!written[i]) begin
                    errors++;
                    if (errors < 8) $display("    MISSING %s idx %0d (y=%0d x=%0d c=%0d)",
                                             NAME, i, i/(OUT_W*C), (i/C)%OUT_W, i%C);
                end else if (dst_mem[i] !== golden[i]) begin
                    errors++;
                    if (errors < 8) $display("    MISMATCH %s idx %0d (y=%0d x=%0d c=%0d): got %0d expected %0d",
                                             NAME, i, i/(OUT_W*C), (i/C)%OUT_W, i%C, dst_mem[i], golden[i]);
                end
            end

            if (errors == 0) $display("  ok   %s  %-34s %0d cycles", NAME, vdir, cycles);
            else             $display("  FAIL %s  %-34s %0d problems", NAME, vdir, errors);
        end
    endtask

    // Used after a mid-run reset: engine must be idle, nothing pulsing.
    task automatic check_idle(output int errors);
        begin
            errors = 0;
            @(posedge clk); #1;
            if (busy) begin $display("    FAIL %s: busy_o high after reset", NAME); errors++; end
            if (done) begin $display("    FAIL %s: done_o high after reset", NAME); errors++; end
            if (dst_we) begin $display("    FAIL %s: dst_we high after reset", NAME); errors++; end
        end
    endtask
endmodule

// -----------------------------------------------------------------------------
module tb_pool;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n;

    pool_probe #(.IN_W(24), .OUT_W(12), .C(3), .SRC_N(1728), .DST_N(432),
                 .SRC_FILE("golden_a1.hex"), .GOLD_FILE("golden_p1.hex"), .NAME("pool1"))
        p1 (.clk(clk), .rst_n(rst_n));

    pool_probe #(.IN_W(8), .OUT_W(4), .C(3), .SRC_N(192), .DST_N(48),
                 .SRC_FILE("golden_a2.hex"), .GOLD_FILE("golden_p2.hex"), .NAME("pool2"))
        p2 (.clk(clk), .rst_n(rst_n));

    string vecs [6] = '{
        "OoOFinalProject-Files/tb/vectors/v0_box",
        "OoOFinalProject-Files/tb/vectors/v1_ramp",
        "OoOFinalProject-Files/tb/vectors/v2_random",
        "OoOFinalProject-Files/tb/vectors/v3_zeros",
        "OoOFinalProject-Files/tb/vectors/v4_ones",
        "OoOFinalProject-Files/tb/vectors/v5_offset" };

    int total_errors = 0;
    int e, e1, e2;

    initial begin
        $display("=== pool ===");
        rst_n = 1'b0;
        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;

        // ---- 1. all six vectors, both layers (back-to-back runs also prove
        //         the engine restarts cleanly after every run) ------------------
        foreach (vecs[i]) begin
            p1.run(vecs[i], e); total_errors += e;
            p2.run(vecs[i], e); total_errors += e;
        end

        // ---- 2. same vector twice in a row gives the same answer ---------------
        $display("  -- repeat v2_random");
        p1.run(vecs[2], e); total_errors += e;
        p1.run(vecs[2], e); total_errors += e;
        p2.run(vecs[2], e); total_errors += e;
        p2.run(vecs[2], e); total_errors += e;

        // ---- 3. reset in the middle of a run, then a full correct run ---------
        $display("  -- reset in the middle of a run");
        foreach (vecs[i]) begin
            if (i == 0 || i == 2) begin
                $readmemh({vecs[i], "/golden_a1.hex"}, p1.src_mem);
                $readmemh({vecs[i], "/golden_a2.hex"}, p2.src_mem);
                p1.pulse_start();      // both engines start...
                p2.pulse_start();
                repeat (17 + 13 * i) @(posedge clk);   // ...and are cut off mid-run
                @(negedge clk); rst_n = 1'b0;
                repeat (3) @(posedge clk);
                @(negedge clk); rst_n = 1'b1;
                p1.check_idle(e1); p2.check_idle(e2);
                total_errors += e1 + e2;
                p1.run(vecs[i], e); total_errors += e;
                p2.run(vecs[i], e); total_errors += e;
            end
        end

        $display("");
        if (total_errors == 0) $display("POOL PASS");
        else                   $display("POOL FAIL (%0d problems)", total_errors);
        $finish;
    end

    initial begin
        #500_000_000;
        $display("TIMEOUT");
        $fatal(1);
    end
endmodule
