// =============================================================================
// tb_wave.sv -- run ONE job and record a waveform (VCD) for viewing
//
// WHAT THIS DOES
//   Loads one vector folder (default: a real MNIST "7"), runs a complete job
//   through the CSR interface, prints the predicted digit, and writes
//   build/wave/wave.vcd with the top-level signals (activate/done/error/busy,
//   the control state, each engine's start and done, the result words).
//   Open the file in GTKWave or Surfer, or let accel/tools/plot_wave.py draw it.
// WHAT IT DOES NOT DO
//   It checks nothing. Use tb_top / tb_handshake for pass/fail.
// Run:        sh accel/run_wave.sh            (from the REPO ROOT)
// =============================================================================
module tb_wave;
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

    string vec = "accel/vectors_mnist/mnist_00000_d7";

    initial begin
        void'($value$plusargs("VEC=%s", vec));
        $dumpfile("build/wave/wave.vcd");
        $dumpvars(1, tb_wave);          // the bench's own signals
        $dumpvars(1, tb_wave.dut);      // one level into the accelerator top
        $dumpvars(1, tb_wave.csr_if);

        xmem.load(vec);
        csr_if.activate = 1'b0; csr_if.memory_location = '0; csr_if.length = '0;
        rst_n = 1'b0;
        repeat (6) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;
        repeat (8) @(posedge clk);

        @(negedge clk);
        csr_if.memory_location = 32'h0;
        csr_if.length          = IMG_PIXELS;
        csr_if.activate        = 1'b1;
        while (!csr_if.done) @(posedge clk);
        repeat (12) @(posedge clk);
        $display("job finished after %0d cycles; predicted digit = %0d (MAGIC %08h)",
                 dbg_cycles, dut.res[RES_ARGMAX], dut.res[RES_MAGIC]);
        @(negedge clk); csr_if.activate = 1'b0;
        repeat (12) @(posedge clk);
        $finish;
    end
endmodule
