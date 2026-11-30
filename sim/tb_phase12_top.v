`timescale 1ns / 1ps
// ============================================================================
// Testbench : phase12_top (k-space ROM -> ROM reader -> row IFFT)
//
//   - phase12_top starts by itself after reset (AUTO_START = 1 in phase1_rom_reader)
//   - All 16384 row-IFFT outputs are compared, in order, with row_ifft_expected.hex
//     (ideal Python result). The Xilinx FFT rounds at every stage, so a few LSB of
//     difference is normal -> pass if the error is within TOL.
//   - pong_ready is randomly toggled to test backpressure.
//   - Run: Run Behavioral Simulation, then press "Run All" (F3). Needs about 250 us.
// ============================================================================
module tb_phase12_top;

    // ---------------- Settings ----------------
    localparam TOL       = 16;          // allowed error in LSB
    localparam READY_PCT = 70;          // probability (%) that pong_ready = 1
    localparam TIMEOUT   = 400000;      // clocks
    localparam EXP_FILE  = "D:/MRIproject/row_ifft_expected.hex";   // use forward slashes

    // ---------------- Clock / reset ----------------
    reg clk = 1'b0;
    always #5 clk = ~clk;               // 100 MHz

    reg rst_n = 1'b0;
    initial begin
        repeat (20) @(posedge clk);
        rst_n <= 1'b1;                  // reader starts automatically after this
    end

    // ---------------- DUT ----------------
    wire [31:0] ifft1_data;
    wire        ifft1_valid, ifft1_last;
    reg         pong_ready = 1'b0;
    wire        p1_busy, p1_done, ovflo_flag, tlast_err_flag;

    phase12_top u_dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .ifft1_data     (ifft1_data),
        .ifft1_valid    (ifft1_valid),
        .ifft1_last     (ifft1_last),
        .pong_ready     (pong_ready),
        .p1_busy        (p1_busy),
        .p1_done        (p1_done),
        .ovflo_flag     (ovflo_flag),
        .tlast_err_flag (tlast_err_flag)
    );

    // Phase 3 model: randomly ready
    always @(posedge clk) begin
        pong_ready <= (({$random} % 100) < READY_PCT);
    end

    // ---------------- Expected data ----------------
    reg [31:0] exp_mem [0:16383];
    initial $readmemh(EXP_FILE, exp_mem);

    // ---------------- Compare ----------------
    integer idx       = 0;
    integer cycles    = 0;
    integer max_err   = 0;
    integer n_over    = 0;      // errors above TOL
    integer n_over4   = 0;      // errors above 4 LSB (for reference)
    integer n_lasterr = 0;
    integer d_re, d_im, e;
    reg     seen_done = 1'b0;

    wire signed [15:0] got_re = ifft1_data[15:0];
    wire signed [15:0] got_im = ifft1_data[31:16];
    wire signed [15:0] exp_re = exp_mem[idx][15:0];
    wire signed [15:0] exp_im = exp_mem[idx][31:16];

    always @(posedge clk) begin
        cycles = cycles + 1;
        if (p1_done) seen_done = 1'b1;

        if (rst_n && ifft1_valid && pong_ready) begin
            d_re = got_re - exp_re;  if (d_re < 0) d_re = -d_re;
            d_im = got_im - exp_im;  if (d_im < 0) d_im = -d_im;
            e = (d_re > d_im) ? d_re : d_im;
            if (e > max_err) max_err = e;
            if (e > 4) n_over4 = n_over4 + 1;
            if (e > TOL) begin
                n_over = n_over + 1;
                if (n_over <= 10)
                    $display("MISMATCH idx %5d (row %3d, x %3d): got %08h  exp %08h  err %0d",
                             idx, idx / 128, idx % 128, ifft1_data, exp_mem[idx], e);
            end

            // TLAST must be 1 only on the 128th sample of each row
            if (ifft1_last != ((idx % 128) == 127)) begin
                n_lasterr = n_lasterr + 1;
                if (n_lasterr <= 5)
                    $display("TLAST error at idx %0d (last=%b)", idx, ifft1_last);
            end

            // Row 64 (k_y = 0 -> x projection of the slice): first 4 samples
            if (idx >= 64*128 && idx < 64*128 + 4)
                $display("row 64, x %0d : got %08h  exp %08h", idx % 128, ifft1_data, exp_mem[idx]);

            idx = idx + 1;

            if (idx == 16384) begin
                $display("==========================================================");
                $display(" received        : %0d / 16384", idx);
                $display(" max error       : %0d LSB  (tolerance %0d)", max_err, TOL);
                $display(" error > 4 LSB   : %0d (reference)", n_over4);
                $display(" error > TOL     : %0d", n_over);
                $display(" TLAST errors    : %0d", n_lasterr);
                $display(" ovflo_flag      : %b,  tlast_err_flag : %b", ovflo_flag, tlast_err_flag);
                $display(" p1 frame_done   : %b", seen_done);
                $display(" clocks          : %0d", cycles);
                if (n_over == 0 && n_lasterr == 0 && !ovflo_flag && !tlast_err_flag && seen_done)
                    $display(" RESULT: PASS  (Phase 1 + Phase 2 row IFFT OK)");
                else
                    $display(" RESULT: FAIL");
                $display("==========================================================");
                $finish;
            end
        end

        if (cycles > TIMEOUT) begin
            $display("TIMEOUT: only %0d samples in %0d clocks. Check IP generation / reset / handshake.",
                     idx, TIMEOUT);
            $display("  p1_busy=%b, ifft1_valid=%b", p1_busy, ifft1_valid);
            $finish;
        end
    end

endmodule
