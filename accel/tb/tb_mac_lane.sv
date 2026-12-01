// =============================================================================
// tb_mac_lane.sv -- unit test for mac_lane
//
// Task:       Check mac_lane with directed taps (255 * -128, 255 * 127, zero,
//             one-tap output, 25-tap output) and ~1000 random outputs against
//             a behavioral sum. Also checks the timing: sum_valid_o must pulse
//             exactly 2 cycles after the tap that had last_i = 1.
// Run:        sh accel/run.sh tb_mac_lane       (top module must be tb_mac_lane)
// Prints:     PASS or FAIL with the first few mismatches
// Status:     should be done
//
// WHAT THIS TESTS
//   mac_lane, the multiply-accumulate unit inside the conv engine:
//   - signedness: the pixel is UNSIGNED (0..255), the weight is SIGNED (-128..127),
//     so 255 * -128 and 255 * 127 are the extreme products
//   - first_i starts a new sum, last_i ends it, and sum_valid_o pulses exactly
//     2 cycles after the last tap (the engine relies on that fixed latency)
//   - a 25-tap sum (a conv1 output) and 1000 random sums against a behavioral model
// WHAT IT DOES NOT TEST
//   More than one tap per cycle (TAP_PAR > 1 does not exist yet), or how the
//   conv engine uses the lane.
// IF IT FAILS
//   Look at mac_lane.sv: signed/unsigned handling or the pipeline latency.
// =============================================================================

// module tb_mac_lane;


// logic clk_i;
// logic rst_ni;

// logic valid_i;
// logic first_i;
// logic last_i;

// logic [7:0] pix_i;
// logic signed [7:0] wgt_i;

// logic signed [31:0] acc_o;
// logic sum_valid_o;

// mac_lane dut (
//     .clk_i(clk_i),
//     .rst_ni(rst_ni),

//     .valid_i(valid_i),
//     .first_i(first_i),
//     .last_i(last_i),

//     .pix_i(pix_i),
//     .wgt_i(wgt_i),

//     .acc_o(acc_o),
//     .sum_valid_o(sum_valid_o)
// );

// initial clk_i = 0;

// always #5 clk_i = ~clk_i;

// initial begin
//     rst_ni = 0;

//     valid_i = 0;
//     first_i = 0;
//     last_i = 0;

//     pix_i = 0;
//     wgt_i = 0;

//     repeat (2) @(posedge clk_i);
//     @(negedge clk_i);

//     rst_ni = 1;
// end

// endmodule


`timescale 1ns/1ps

module tb_mac_lane;

    // ==========================================
    // 1. Signals
    // ==========================================

    logic clk_i;
    logic rst_ni;

    logic valid_i;
    logic first_i;
    logic last_i;

    logic [7:0] pix_i;
    logic signed [7:0] wgt_i;

    logic signed [31:0] acc_o;
    logic sum_valid_o;

    // Testbench variables
    integer errors;
    integer expected_sum;
    integer pixel_value;
    integer weight_value;
    integer tap_count;
    integer random_pixel;
    integer random_weight_bits;
    integer i, j;

    logic [7:0] pixel_temp;
    logic signed [7:0] weight_temp;


    // ==========================================
    // 2. Connect MAC (Device Under Test)
    // ==========================================

    mac_lane dut (
        .clk_i(clk_i),
        .rst_ni(rst_ni),

        .valid_i(valid_i),
        .first_i(first_i),
        .last_i(last_i),

        .pix_i(pix_i),
        .wgt_i(wgt_i),

        .acc_o(acc_o),
        .sum_valid_o(sum_valid_o)
    );


    // ==========================================
    // 3. Generate Clock
    // ==========================================

    initial clk_i = 0;

    always #5 clk_i = ~clk_i;


    // ==========================================
    // 4. Task: Send One Multiplication
    // ==========================================

    task automatic drive_tap(
        input logic [7:0] pixel,
        input logic signed [7:0] weight,
        input logic is_first,
        input logic is_last
    );
    begin
        @(negedge clk_i);

        pix_i = pixel;
        wgt_i = weight;

        valid_i = 1;
        first_i = is_first;
        last_i = is_last;
    end
    endtask


    // ==========================================
    // 5. Task: Check Completed Accumulation
    // ==========================================

    task automatic finish_and_check(
        input integer expected,
        input integer test_id
    );
    begin

        // First rising edge: input gets registered
        @(posedge clk_i);
        #1;

        // Result must not be valid yet
        if (sum_valid_o !== 1'b0) begin
            if (errors < 10)
                $display("FAIL: Test %0d - Early valid pulse", test_id);
            errors = errors + 1;
        end

        // Stop sending inputs
        @(negedge clk_i);

        valid_i = 0;
        first_i = 0;
        last_i = 0;

        pix_i = 0;
        wgt_i = 0;

        // Second rising edge: accumulation completes
        @(posedge clk_i);
        #1;

        // Check accumulated answer
        if (acc_o !== expected) begin
            if (errors < 10)
                $display(
                    "FAIL: Test %0d - Expected %0d, got %0d",
                    test_id, expected, acc_o
                );

            errors = errors + 1;
        end

        // Check completion signal
        if (sum_valid_o !== 1'b1) begin
            if (errors < 10)
                $display("FAIL: Test %0d - Missing valid pulse", test_id);

            errors = errors + 1;
        end

        // Next rising edge: pulse must disappear
        @(posedge clk_i);
        #1;

        if (sum_valid_o !== 1'b0) begin
            if (errors < 10)
                $display("FAIL: Test %0d - Valid pulse too long", test_id);

            errors = errors + 1;
        end

    end
    endtask


    // ==========================================
    // 6. Main Test Sequence
    // ==========================================

    initial begin

        errors = 0;

        // Initialize inputs
        rst_ni = 0;

        valid_i = 0;
        first_i = 0;
        last_i = 0;

        pix_i = 0;
        wgt_i = 0;

        // Hold reset for two clock cycles
        repeat (2) @(posedge clk_i);

        @(negedge clk_i);
        rst_ni = 1;


        // ======================================
        // TEST 1: One multiplication
        // 5 * -3 = -15
        // ======================================

        $display("TEST 1: One multiplication");

        drive_tap(8'd5, -8'sd3, 1, 1);
        finish_and_check(-15, 1);


        // ======================================
        // TEST 2: Maximum pixel, minimum weight
        // 255 * -128 = -32640
        // ======================================

        $display("TEST 2: Maximum pixel, minimum weight");

        drive_tap(8'd255, 8'sh80, 1, 1);
        finish_and_check(-32640, 2);


        // ======================================
        // TEST 3: Maximum positive multiplication
        // 255 * 127 = 32385
        // ======================================

        $display("TEST 3: Maximum positive multiplication");

        drive_tap(8'd255, 8'sd127, 1, 1);
        finish_and_check(32385, 3);


        // ======================================
        // TEST 4: Zero multiplication
        // 0 * 0 = 0
        // ======================================

        $display("TEST 4: Zero multiplication");

        drive_tap(8'd0, 8'sd0, 1, 1);
        finish_and_check(0, 4);


        // ======================================
        // TEST 5: 25-tap accumulation
        // ======================================

        $display("TEST 5: 25-tap accumulation");

        expected_sum = 0;

        for (i = 0; i < 25; i = i + 1) begin

            pixel_value = (i * 11 + 3) % 256;

            if (i % 2 == 0)
                weight_value = i + 1;
            else
                weight_value = -(i + 1);

            pixel_temp = pixel_value;
            weight_temp = weight_value;

            drive_tap(
                pixel_temp,
                weight_temp,
                (i == 0),
                (i == 24)
            );

            expected_sum = expected_sum +
                           (pixel_value * weight_value);

        end

        finish_and_check(expected_sum, 5);


        // ======================================
        // TEST 6: 1000 Random Outputs
        // Each output has 1-25 multiplication taps
        // ======================================

        $display("TEST 6: 1000 random outputs");

        for (i = 0; i < 1000; i = i + 1) begin

            expected_sum = 0;

            // Random number of taps
            tap_count = $urandom_range(1, 25);

            for (j = 0; j < tap_count; j = j + 1) begin

                // Generate random pixel and weight
                random_pixel = $urandom_range(0, 255);
                random_weight_bits = $urandom;

                pixel_temp = random_pixel[7:0];
                weight_temp = random_weight_bits[7:0];

                // Send multiplication
                drive_tap(
                    pixel_temp,
                    weight_temp,
                    (j == 0),
                    (j == tap_count - 1)
                );

                // Calculate expected result in software
                pixel_value = pixel_temp;
                weight_value = weight_temp;

                expected_sum = expected_sum +
                               (pixel_value * weight_value);

            end

            // Check this random output
            finish_and_check(expected_sum, 100 + i);

        end


        // ======================================
        // 7. Final Results
        // ======================================

        $display("--------------------------------");

        if (errors == 0) begin
            $display("PASS: ALL TESTS PASSED");
            $display("Tested 1005 outputs successfully.");
        end
        else begin
            $display("FAIL: %0d errors detected", errors);
            $fatal(1, "MAC verification failed");
        end

        $display("--------------------------------");

        $finish;

    end

endmodule
