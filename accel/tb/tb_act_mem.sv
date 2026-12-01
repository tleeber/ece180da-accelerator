// =============================================================================
// tb_act_mem.sv -- unit test for act_mem (byte-enable and read/write behavior)
// Run:        sh accel/run.sh tb_act_mem
// Prints:     ACT_MEM PASS / ACT_MEM FAIL
//
// WHAT THIS TESTS
//   act_mem, the activation memory used for ACT_A and ACT_B:
//   - a 3-byte word write, then read back
//   - byte enables: writing one lane (or lanes 0 and 2) leaves the other lanes alone
//   - no enable bits, or write-enable low: nothing changes
//   - other addresses are not disturbed
//   - the 1-byte-word instance (the F=1 / W=1 build)
// WHAT IT DOES NOT TEST
//   Read timing beyond "combinational read" (the design assumes same-cycle reads),
//   or how the top wires the memory (tb_top covers that).
// IF IT FAILS
//   Look at act_mem.sv: the per-lane write enable logic.
// =============================================================================
module tb_act_mem;
    logic clk = 0;
    always #5 clk = ~clk;

    // ---- 3-byte-word instance ----
    logic [3:0]  ra3, wa3;
    logic [23:0] rd3, wd3;
    logic        we3;
    logic [2:0]  be3;
    act_mem #(.DEPTH(16), .WORD_BYTES(3)) u3 (
        .clk_i(clk), .raddr_i(ra3), .rdata_o(rd3),
        .waddr_i(wa3), .wdata_i(wd3), .we_i(we3), .wbe_i(be3));

    // ---- 1-byte-word instance ----
    logic [3:0] ra1, wa1;
    logic [7:0] rd1, wd1;
    logic       we1;
    act_mem #(.DEPTH(16), .WORD_BYTES(1)) u1 (
        .clk_i(clk), .raddr_i(ra1), .rdata_o(rd1),
        .waddr_i(wa1), .wdata_i(wd1), .we_i(we1), .wbe_i(1'b1));

    int errors = 0;
    task automatic check24(string what, logic [23:0] got, logic [23:0] exp);
        if (got !== exp) begin errors++; $display("  FAIL %s: got %06h expected %06h", what, got, exp); end
    endtask
    task automatic check8(string what, logic [7:0] got, logic [7:0] exp);
        if (got !== exp) begin errors++; $display("  FAIL %s: got %02h expected %02h", what, got, exp); end
    endtask

    task automatic write3(input [3:0] a, input [23:0] d, input [2:0] be);
        @(negedge clk); wa3 = a; wd3 = d; be3 = be; we3 = 1;
        @(negedge clk); we3 = 0;
    endtask

    initial begin
        we3 = 0; we1 = 0; wa3 = 0; wd3 = 0; be3 = 0; ra3 = 0; ra1 = 0; wa1 = 0; wd1 = 0;
        $display("=== act_mem ===");

        // full word write, then read back
        write3(4'd2, 24'hCCBBAA, 3'b111);
        ra3 = 4'd2; #1; check24("3-byte full write", rd3, 24'hCCBBAA);

        // write lane 1 only: lanes 0 and 2 must keep their values
        write3(4'd2, 24'h00EE00, 3'b010);
        #1; check24("lane 1 only", rd3, 24'hCCEEAA);

        // write lanes 0 and 2 only
        write3(4'd2, 24'h112233, 3'b101);
        #1; check24("lanes 0 and 2 only", rd3, 24'h11EE33);

        // no enable bits: nothing changes
        write3(4'd2, 24'hFFFFFF, 3'b000);
        #1; check24("no enables", rd3, 24'h11EE33);

        // other addresses untouched
        write3(4'd3, 24'h010203, 3'b111);
        ra3 = 4'd2; #1; check24("neighbor untouched", rd3, 24'h11EE33);

        // write enable low: nothing changes
        @(negedge clk); wa3 = 4'd2; wd3 = 24'h999999; be3 = 3'b111; we3 = 0;
        @(negedge clk); #1; check24("we low", rd3, 24'h11EE33);

        // 1-byte instance
        @(negedge clk); wa1 = 4'd5; wd1 = 8'hA5; we1 = 1;
        @(negedge clk); we1 = 0; ra1 = 4'd5; #1; check8("1-byte write", rd1, 8'hA5);

        if (errors == 0) $display("\nACT_MEM PASS"); else $display("\nACT_MEM FAIL (%0d problems)", errors);
        $finish;
    end
endmodule
