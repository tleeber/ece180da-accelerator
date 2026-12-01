// =============================================================================
// tb_conv1.sv -- test for conv_engine configured as conv1 (TESTED HARNESS)
//
// Task:       Load each of the six vectors, start conv_engine (IN_W=28, IN_C=1,
//             OUT_W=24, OUT_C=3, K=5, WGT_BASE=0, BIAS_WORD=4, SHIFT_WORD=2),
//             capture every write to the destination buffer and compare with
//             golden_a1.hex (1728 bytes). Also catches missing, extra and
//             duplicate writes and a done_o that never arrives.
// Run:        sh accel/run.sh tb_conv1
// Prints:     ok + cycle count per vector, MISMATCH idx N (oy, ox, oc) got X
//             expected Y on errors, then CONV1 PASS / CONV1 FAIL
// Note:       This harness was checked against a behavioral conv1 model (it
//             passed) and against a deliberately broken one (it reported the
//             exact bad pixel). A failure here means your RTL is wrong.
// Status:     DONE (harness). conv_engine has no src_base_i port, so this bench
//             adds the image offset itself, exactly as accelerator_top does.
//
// WHAT THIS TESTS
//   conv_engine configured as layer 1 (28x28x1 image -> 24x24x3, 5x5 kernel),
//   alone, with the image read from the instructors' memory model:
//   - every one of the 1728 output bytes equals golden_a1.hex on all six vectors
//   - each output is written exactly once (no duplicates, none outside the array)
//   - image reads stay inside the 784-pixel image, weight reads inside conv1's
//     75 weights, parameter reads only shift1 and the three conv1 biases
//   - v5 runs with the image at offset 0x400 (the bench adds the offset like the top does)
//   - busy_o stays high through the done_o cycle and is low after it
//   - works with the current word width and filter parallelism: with F=3 the
//     weight response is lane i = WGT[addr + i*25] (what weight_loader provides)
// WHAT IT DOES NOT TEST
//   Reset in the middle of a run (tb_conv2 / tb_pool / tb_top do), or the real
//   weight_loader (tb_top does).
// IF IT FAILS
//   Look at conv_engine.sv: tap order, bias/shift word use, byte-enable writes.
// =============================================================================
module tb_conv1;
    import accelerator_cnn_pkg::*;
    localparam int WB = accel_cfg_pkg::ACT_WORD_BYTES;   // bytes per activation word
    localparam int F  = accel_cfg_pkg::FILT_PAR;         // filters computed in parallel
    localparam int R  = 25;                              // conv1 filter stride (taps per filter)

    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n;

    // ----- external memories (instructors' model, reads return data same cycle)
    cnn_mem_if xmem_if ();
    cnn_ext_mem #(.REGISTERED_READ(1'b0)) xmem (.clk_i(clk), .bus(xmem_if));

    // ----- DUT connections
    logic        start;
    logic [10:0] src_base;
    logic        busy, done;
    logic [10:0] src_addr, dst_addr;
    logic [9:0]  wgt_addr;
    logic [4:0]  par_addr;
    logic [WB*8-1:0] src_rdata, dst_wdata;
    logic [WB-1:0]   dst_be;
    logic [F*8-1:0]  wgt_rdata;
    logic        dst_we;

    // image byte, zero-extended to the word the engine expects (IN_C = 1)
    assign src_rdata = {{(WB*8-8){1'b0}}, xmem_if.img_rdata};
    // F=3 weight response: lane i = WGT[addr + i*R] (plan Section 11.8)
    always_comb for (int i = 0; i < F; i++)
        wgt_rdata[i*8 +: 8] = (int'(wgt_addr) + i*R < WGT_CONV1_BASE + C1_W_COUNT)
                              ? xmem.wgt[int'(wgt_addr) + i*R] : 8'h00;

    // conv_engine has no base-address port: accelerator_top adds the job's image
    // offset (loc_q) to the engine's address. The testbench does the same here.
    assign xmem_if.img_addr = src_addr + src_base;
    assign xmem_if.wgt_addr = wgt_addr;
    assign xmem_if.par_addr = par_addr;

    conv_engine #(.IN_W(28), .IN_C(1), .OUT_W(24), .OUT_C(3), .K(5),
                  .WGT_BASE(0), .BIAS_WORD(4), .SHIFT_WORD(2)) dut (
        .clk_i(clk), .rst_ni(rst_n),
        .start_i(start),
        .busy_o(busy), .done_o(done),
        .src_addr_o(src_addr), .src_rdata_i(src_rdata),
        .wgt_addr_o(wgt_addr), .wgt_rdata_i(wgt_rdata),
        .par_addr_o(par_addr), .par_rdata_i(xmem_if.par_rdata),
        .dst_addr_o(dst_addr), .dst_wdata_o(dst_wdata), .dst_be_o(dst_be), .dst_we_o(dst_we)
    );

    // ----- capture every write the engine makes
    // ----- address-range guards (while the engine is busy) -------------------
    //   image reads stay inside the 784-pixel image (offset is added outside),
    //   weight reads stay inside conv1's 75 weights, parameter reads are only
    //   shift1 and the three conv1 biases.
    int bad_ranges;
    // busy_o must stay high through the cycle of done_o (plan Section 11.4)
    int done_no_busy;
    always @(posedge clk) if (done && !busy) done_no_busy++;
    always @(posedge clk) if (busy) begin
        if (int'(src_addr) >= IMG_PIXELS)                                        bad_ranges++;
        if (int'(wgt_addr) <  WGT_CONV1_BASE || int'(wgt_addr) >= WGT_CONV1_BASE + C1_W_COUNT) bad_ranges++;
        if (!(int'(par_addr) == PAR_SHIFT1 ||
              (int'(par_addr) >= PAR_CONV1_B && int'(par_addr) < PAR_CONV1_B + C1_OC))) bad_ranges++;
    end

    logic [7:0] dst_mem [0:2047];
    logic       written [0:2047];
    logic       clear_mem;
    int         write_count, dup_writes, oor_writes;
    always @(posedge clk) begin
        if (clear_mem) begin
            for (int i = 0; i < 2048; i++) begin dst_mem[i] = 8'h00; written[i] = 1'b0; end
            write_count = 0; dup_writes = 0; oor_writes = 0;
        end else if (dst_we) begin
            for (int b = 0; b < WB; b++) if (dst_be[b]) begin
                if (int'(dst_addr) * WB + b < A1_ELEMS) begin
                    if (written[int'(dst_addr) * WB + b]) dup_writes++;
                    dst_mem[int'(dst_addr) * WB + b] = dst_wdata[b*8 +: 8];
                    written[int'(dst_addr) * WB + b] = 1'b1;
                end else oor_writes++;
                write_count = write_count + 1;
            end
        end
    end

    logic [7:0] golden [0:A1_ELEMS-1];
    int total_errors = 0;

    task automatic run_vector(input string dir, input logic [10:0] off);
        int errors, cycles;
        begin
            xmem.load(dir);
            $readmemh({dir, "/golden_a1.hex"}, golden);

            @(negedge clk); clear_mem = 1'b1;
            @(negedge clk); clear_mem = 1'b0;

            src_base = off;
            bad_ranges = 0;
            done_no_busy = 0;
            start    = 1'b1;
            @(negedge clk);
            start    = 1'b0;

            cycles = 0;
            while (!done && cycles < 200_000) begin @(posedge clk); cycles++; end
            repeat (3) @(posedge clk);       // let the last write land

            errors = 0;
            if (cycles >= 200_000) begin
                $display("    FAIL %s: done never asserted", dir);
                errors++;
            end
            if (write_count != A1_ELEMS) begin
                $display("    FAIL %s: expected %0d writes, saw %0d", dir, A1_ELEMS, write_count);
                errors++;
            end
            for (int i = 0; i < A1_ELEMS; i++) begin
                if (!written[i]) begin
                    errors++;
                    if (errors < 10) $display("    MISSING idx %0d (oy=%0d ox=%0d oc=%0d)",
                                              i, i/72, (i/3)%24, i%3);
                end else if (dst_mem[i] !== golden[i]) begin
                    errors++;
                    if (errors < 10) $display("    MISMATCH idx %0d (oy=%0d ox=%0d oc=%0d): got %0d expected %0d",
                                              i, i/72, (i/3)%24, i%3, dst_mem[i], golden[i]);
                end
            end
            if (dup_writes != 0) begin $display("    FAIL %s: %0d outputs written twice", dir, dup_writes); errors++; end
            if (oor_writes != 0) begin $display("    FAIL %s: %0d writes outside the dest array", dir, oor_writes); errors++; end
            if (bad_ranges != 0) begin
                $display("    FAIL %s: %0d out-of-range image/weight/param reads", dir, bad_ranges);
                errors++;
            end
            if (done_no_busy != 0) begin
                $display("    FAIL %s: busy_o low while done_o is high (must stay high through done)", dir);
                errors++;
            end
            if (busy) begin
                $display("    FAIL %s: busy_o still high after done", dir);
                errors++;
            end
            total_errors += errors;
            if (errors == 0) $display("  ok   %-26s %0d cycles", dir, cycles);
            else             $display("  FAIL %-26s %0d problems", dir, errors);
        end
    endtask

    initial begin
        $display("=== conv1 ===");
        rst_n = 1'b0; start = 1'b0; src_base = '0; clear_mem = 1'b0;
        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;

        run_vector("OoOFinalProject-Files/tb/vectors/v0_box",    11'h000);
        run_vector("OoOFinalProject-Files/tb/vectors/v1_ramp",   11'h000);
        run_vector("OoOFinalProject-Files/tb/vectors/v2_random", 11'h000);
        run_vector("OoOFinalProject-Files/tb/vectors/v3_zeros",  11'h000);
        run_vector("OoOFinalProject-Files/tb/vectors/v4_ones",   11'h000);
        run_vector("OoOFinalProject-Files/tb/vectors/v5_offset", 11'h400);

        $display("");
        if (total_errors == 0) $display("CONV1 PASS");
        else                   $display("CONV1 FAIL (%0d problems)", total_errors);
        $finish;
    end

    initial begin
        #200_000_000;
        $display("TIMEOUT");
        $fatal(1);
    end
endmodule
