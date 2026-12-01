// =============================================================================
// tb_hello.sv -- simulator sanity check (hello world)
//
// Task:       Prove that Verilator, the stand-in interface files, and the test
//             vectors all work: load vector v0_box through cnn_ext_mem and
//             print the MAGIC word, shift1, the first weight and first pixel.
// Run:        sh accel/run.sh tb_hello      (from the REPO ROOT)
// Expect:     MAGIC 434e4e01, shift1 8, wgt[0] e9, then "hello world OK"
// Status:     DONE (tested)
//
// WHAT THIS TESTS
//   A toolchain sanity check only. It proves Verilator compiles, the stand-in
//   package/interface files are found, and a vector folder loads through the
//   instructors' cnn_ext_mem (MAGIC word, shift1, first weight, first pixel).
// WHAT IT DOES NOT TEST
//   Any accelerator logic.
// IF IT FAILS
//   Look at the toolchain, not the RTL: is Verilator installed, are you in the
//   repo root, does OoOFinalProject-Files/tb/vectors/v0_box exist?
// =============================================================================
module tb_hello;
    import accelerator_cnn_pkg::*;
    logic clk = 0;
    always #5 clk = ~clk;

    cnn_mem_if xmem_if ();
    cnn_ext_mem #(.REGISTERED_READ(1'b0)) xmem (.clk_i(clk), .bus(xmem_if));

    initial begin
        xmem_if.img_addr = '0;
        xmem_if.wgt_addr = '0;
        xmem_if.par_addr = '0;
        xmem.load("OoOFinalProject-Files/tb/vectors/v0_box");
        #1;
        $display("par[0] (MAGIC)   = %08h  (expect 434e4e01)", xmem_if.par_rdata);
        xmem_if.par_addr = 5'd2; #1;
        $display("par[2] (shift1)  = %0d  (expect 8)", xmem_if.par_rdata);
        xmem_if.wgt_addr = 10'd0; #1;
        $display("wgt[0]           = %02h  (expect e9)", xmem_if.wgt_rdata);
        xmem_if.img_addr = 11'd0; #1;
        $display("img[0]           = %02h", xmem_if.img_rdata);
        $display("hello world OK");
        $finish;
    end
endmodule
