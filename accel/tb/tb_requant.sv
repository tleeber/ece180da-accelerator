// =============================================================================
// tb_requant.sv -- unit test for requant_unit
//
// Task:       t = sum + bias. t < 0 -> 0 (ReLU); else (t >>> shift) clamped to
//             255. Checks directed corner cases (negative sums, bias that flips
//             the sign, the 255/256 clamp boundary at every shift, "no
//             rounding", INT_MAX / INT_MIN) and thousands of random cases
//             against a behavioral model written in this file.
// Run:        sh accel/run.sh tb_requant
// Prints:     MISMATCH lines (first 10) then REQUANT PASS / REQUANT FAIL
// Note:       The model adds in 64 bits; the RTL adds in 32 bits. Every test
//             keeps |sum + bias| < 2^31 so the two agree. (A real layer never
//             gets near 2^31: the largest conv sum is 25*255*128 = ~816k.)
// Status:     DONE (harness)
//
// WHAT THIS TESTS
//   requant_unit, the step that turns a 32-bit sum into one activation byte:
//   add bias -> negative becomes 0 (ReLU) -> shift right with NO rounding ->
//   clamp to 255. Corner cases include the exact 255/256 boundary at every
//   shift, a bias that flips the sign, INT_MAX / INT_MIN, then 8000 random cases.
// WHAT IT DOES NOT TEST
//   That the conv engine feeds it the right shift and bias words (tb_conv1,
//   tb_conv2 and tb_top check that through the golden outputs).
// IF IT FAILS
//   Look at requant_unit.sv: sign handling, shift type (must be arithmetic) or clamp.
// =============================================================================
module tb_requant;
    logic signed [31:0] sum_i, bias_i;
    logic        [4:0]  shift_i;
    logic        [7:0]  byte_o;

    requant_unit dut (.sum_i(sum_i), .bias_i(bias_i), .shift_i(shift_i), .byte_o(byte_o));

    int errors = 0;
    int checks = 0;

    // ----- behavioral reference ----------------------------------------------
    function automatic logic [7:0] model(input int s, input int b, input int sh);
        longint t;
        begin
            t = longint'(s) + longint'(b);
            if (t < 0) return 8'd0;
            t = t >>> sh;                      // arithmetic shift, NO rounding
            if (t > 255) return 8'd255;
            return t[7:0];
        end
    endfunction

    task automatic check(input int s, input int b, input int sh, input string why);
        logic [7:0] exp;
        begin
            sum_i   = s;
            bias_i  = b;
            shift_i = 5'(sh);
            #1;
            exp = model(s, b, sh);
            checks++;
            if (byte_o !== exp) begin
                errors++;
                if (errors <= 10)
                    $display("  MISMATCH (%s): sum=%0d bias=%0d shift=%0d got %0d expected %0d",
                             why, s, b, sh, byte_o, exp);
            end
        end
    endtask

    int v;

    initial begin
        $display("=== requant_unit ===");

        // ---- 1. zero and negative sums -> 0 --------------------------------
        for (int sh = 0; sh < 32; sh++) begin
            check(0,           0,     sh, "zero");
            check(-1,          0,     sh, "sum -1");
            check(0,          -1,     sh, "bias -1");
            check(-100000,     0,     sh, "negative sum");
            check(0,     -100000,     sh, "negative bias");
            check(-32'sh7FFFFFFF, 0,  sh, "near INT_MIN");
        end

        // ---- 2. bias flips the sign (t exactly -1, 0, +1 << shift) ---------
        for (int sh = 0; sh < 8; sh++) begin
            check( 50, -51, sh, "t = -1");
            check( 50, -50, sh, "t = 0");
            check( 50, -49, sh, "t = 1");
            check(-50,  50, sh, "t = 0 (swap)");
            check(-50, 100, sh, "t = 50");
            check(1 << sh, 0, sh, "t = exactly 1 << shift");
            check((1 << sh) - 1, 0, sh, "t = (1 << shift) - 1");
        end

        // ---- 3. the 255 / 256 clamp boundary at every shift ----------------
        // split the value between sum and bias so the adder is exercised too
        for (int sh = 0; sh < 23; sh++) begin   // 256<<23 would overflow an int
            v = 255 << sh;
            check(v / 2,           v - v / 2,           sh, "255 exactly");
            check((v - 1) / 2,     (v - 1) - (v - 1) / 2, sh, "254 + fraction");
            check(v + (1 << sh) - 1, 0,                 sh, "255 + max fraction");
            v = 256 << sh;
            check(v,               0,                   sh, "256 -> clamp");
            check(v - 5,           5,                   sh, "256 split -> clamp");
        end

        // ---- 4. no rounding (adding half an LSB must NOT change the answer) -
        check( 8, 0, 4, "no round: 8>>4");
        check(15, 0, 4, "no round: 15>>4");
        check(16, 0, 4, "16>>4 = 1");
        check(31, 0, 4, "31>>4 = 1");
        check(127, 0, 8, "127>>8 = 0");
        check(128, 0, 8, "128>>8 = 0 (no rounding)");
        check(255, 0, 8, "255>>8 = 0");
        check(256, 0, 8, "256>>8 = 1");
        check(383, 0, 8, "383>>8 = 1");
        check(384, 0, 8, "384>>8 = 1 (no rounding)");

        // ---- 5. extremes ---------------------------------------------------
        for (int sh = 0; sh < 32; sh++) begin
            check(32'sh7FFFFFFF, 0,           sh, "INT_MAX");
            check(32'sh7FFFFFFF, -32'sh7FFFFFFF, sh, "INT_MAX + -INT_MAX");
            check(32'sh40000000, 32'sh3FFFFFFF, sh, "just under INT_MAX");
            check(-32'sh7FFFFFFF - 1, 0,      sh, "INT_MIN");
            check(-32'sh7FFFFFFF - 1, 32'sh7FFFFFFF, sh, "INT_MIN + INT_MAX = -1");
        end

        // ---- 6. random, realistic range (shift 4..8, values near the clamp) -
        for (int i = 0; i < 4000; i++) begin
            check(int'($urandom_range(0, 300000)) - 60000,
                  int'($urandom_range(0, 2000)) - 1000,
                  int'($urandom_range(4, 8)), "random small");
        end

        // ---- 7. random, full range (no 32-bit overflow in the add) ---------
        for (int i = 0; i < 4000; i++) begin
            check(int'($urandom) >>> 2,
                  int'($urandom) >>> 2,
                  int'($urandom_range(0, 31)), "random wide");
        end

        $display("  %0d checks", checks);
        if (errors == 0) $display("REQUANT PASS");
        else             $display("REQUANT FAIL (%0d mismatches)", errors);
        $finish;
    end
endmodule
