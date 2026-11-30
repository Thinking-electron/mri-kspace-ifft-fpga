`timescale 1ns / 1ps
// ============================================================================
// Testbench : ifft2d_top (Phase 1 -> 2 -> 3 -> 4)
//
//   Check 1 (Phase 3, exact)
//     Every row-IFFT output accepted by the ping-pong buffer is captured.
//     Every sample the ping-pong buffer sends to the column IFFT must equal the
//     captured sample at the transposed position, bit for bit.
//     m_tlast (end of column) and m_tuser (start of frame) are checked too.
//
//   Check 2 (Phase 4, with tolerance)
//     All 16384 column-IFFT outputs (column-major) are compared with
//     col_ifft_expected.hex. The FFT rounds at every stage in both passes,
//     so tens of LSB of error are normal (model estimate: max ~25 LSB, peak ~12000).
//     Every output word is written to img_hw.txt for viewing in Python.
//
//   img_ready is randomly toggled to test backpressure through the whole chain.
//   Run: Run Behavioral Simulation, then "Run All" (F3). Needs about 450 us.
// ============================================================================
module tb_ifft2d_top;

    // ---------------- Settings ----------------
    localparam TOL       = 64;          // allowed final error in LSB
    localparam READY_PCT = 70;          // probability (%) that img_ready = 1
    localparam TIMEOUT   = 800000;      // clocks
    localparam EXP_FILE  = "D:/MRIproject/col_ifft_expected.hex";   // use forward slashes
    localparam OUT_FILE  = "D:/MRIproject/img_hw.txt";

    // ---------------- Clock / reset ----------------
    reg clk = 1'b0;
    always #5 clk = ~clk;               // 100 MHz

    reg rst_n = 1'b0;
    initial begin
        repeat (20) @(posedge clk);
        rst_n <= 1'b1;                  // Phase 1 starts automatically
    end

    // ---------------- DUT ----------------
    wire [31:0] img_data;
    wire        img_valid, img_last;
    reg         img_ready = 1'b0;
    wire        p1_busy, p1_done;
    wire [1:0]  pp_bank_full;
    wire        row_ovflo, row_tlast_err, pp_tlast_err, col_ovflo, col_tlast_err;

    ifft2d_top u_dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .img_data      (img_data),
        .img_valid     (img_valid),
        .img_last      (img_last),
        .img_ready     (img_ready),
        .p1_busy       (p1_busy),
        .p1_done       (p1_done),
        .pp_bank_full  (pp_bank_full),
        .row_ovflo     (row_ovflo),
        .row_tlast_err (row_tlast_err),
        .pp_tlast_err  (pp_tlast_err),
        .col_ovflo     (col_ovflo),
        .col_tlast_err (col_tlast_err)
    );

    // Phase 5 model: randomly ready
    always @(posedge clk) begin
        img_ready <= (({$random} % 100) < READY_PCT);
    end

    // ========================================================================
    // Check 1 : ping-pong transpose (exact)
    // ========================================================================
    // Internal signals of ifft2d_top (also handy to add to the waveform)
    wire [31:0] row_tdata  = u_dut.row_tdata;
    wire        row_beat   = u_dut.row_tvalid && u_dut.row_tready;   // row IFFT -> ping-pong
    wire [31:0] pp_tdata   = u_dut.pp_tdata;
    wire        pp_tlast   = u_dut.pp_tlast;
    wire        pp_tuser   = u_dut.pp_tuser;
    wire        pp_beat    = u_dut.pp_tvalid && u_dut.pp_tready;     // ping-pong -> column IFFT

    reg [31:0] cap_mem [0:16383];       // row IFFT output, row-major: index = ky*128 + x
    integer    cap_idx = 0;

    always @(posedge clk) begin
        if (rst_n && row_beat && cap_idx < 16384) begin
            cap_mem[cap_idx] <= row_tdata;
            cap_idx = cap_idx + 1;
        end
    end

    integer pp_idx      = 0;            // ping-pong output index: j = x*128 + ky
    integer pp_err      = 0;
    integer pp_flag_err = 0;

    // expected = captured sample at the transposed position
    wire [31:0] pp_exp_w = cap_mem[(pp_idx % 128) * 128 + (pp_idx / 128)];

    always @(posedge clk) begin
        if (rst_n && pp_beat && pp_idx < 16384) begin
            if (pp_tdata !== pp_exp_w) begin
                pp_err = pp_err + 1;
                if (pp_err <= 10)
                    $display("PINGPONG MISMATCH out %5d (x %3d, ky %3d): sent %08h  exp %08h",
                             pp_idx, pp_idx / 128, pp_idx % 128, pp_tdata, pp_exp_w);
            end
            if ((pp_tlast != ((pp_idx % 128) == 127)) || (pp_tuser != (pp_idx == 0))) begin
                pp_flag_err = pp_flag_err + 1;
                if (pp_flag_err <= 5)
                    $display("PINGPONG FLAG ERROR out %0d: tlast=%b tuser=%b", pp_idx, pp_tlast, pp_tuser);
            end
            if (pp_idx == 0)
                $display("ping-pong first output at %0t ns (row IFFT samples captured: %0d)", $time, cap_idx);
            pp_idx = pp_idx + 1;
        end
    end

    // ========================================================================
    // Check 2 : column IFFT output vs expected image
    // ========================================================================
    reg [31:0] exp_mem [0:16383];       // column-major: index = x*128 + y
    initial $readmemh(EXP_FILE, exp_mem);

    integer fd;
    initial begin
        fd = $fopen(OUT_FILE, "w");
        if (fd == 0) $display("WARNING: cannot open %s", OUT_FILE);
    end

    integer idx       = 0;
    integer cycles    = 0;
    integer max_err   = 0;
    integer n_over    = 0;
    integer n_over16  = 0;
    integer n_lasterr = 0;
    integer peak      = 0;              // largest |RE| or |IM| (for Phase 5 scaling)
    integer d_re, d_im, e, a_re, a_im;

    // Signed views for the waveform (radix Signed Decimal, style Analog)
    wire               out_beat = img_valid && img_ready;
    wire signed [15:0] got_re   = img_data[15:0];
    wire signed [15:0] got_im   = img_data[31:16];
    wire signed [15:0] exp_re   = exp_mem[idx][15:0];
    wire signed [15:0] exp_im   = exp_mem[idx][31:16];

    always @(posedge clk) begin
        cycles = cycles + 1;

        if (rst_n && out_beat) begin
            d_re = got_re - exp_re;  if (d_re < 0) d_re = -d_re;
            d_im = got_im - exp_im;  if (d_im < 0) d_im = -d_im;
            e = (d_re > d_im) ? d_re : d_im;
            if (e > max_err) max_err = e;
            if (e > 16) n_over16 = n_over16 + 1;
            if (e > TOL) begin
                n_over = n_over + 1;
                if (n_over <= 10)
                    $display("IMAGE MISMATCH idx %5d (x %3d, y %3d): got %08h  exp %08h  err %0d",
                             idx, idx / 128, idx % 128, img_data, exp_mem[idx], e);
            end

            a_re = got_re; if (a_re < 0) a_re = -a_re;
            a_im = got_im; if (a_im < 0) a_im = -a_im;
            if (a_re > peak) peak = a_re;
            if (a_im > peak) peak = a_im;

            if (img_last != ((idx % 128) == 127)) begin
                n_lasterr = n_lasterr + 1;
                if (n_lasterr <= 5)
                    $display("IMAGE TLAST error at idx %0d (last=%b)", idx, img_last);
            end

            if (idx == 64*128 + 64)
                $display("image center (x 64, y 64): got %08h  exp %08h", img_data, exp_mem[idx]);

            if (fd != 0) $fwrite(fd, "%08h\n", img_data);
            idx = idx + 1;

            if (idx == 16384) begin
                $display("==========================================================");
                $display(" [1] row IFFT -> ping-pong   : captured %0d / 16384", cap_idx);
                $display(" [2] ping-pong -> column IFFT");
                $display("     samples sent             : %0d / 16384", pp_idx);
                $display("     transpose mismatches     : %0d", pp_err);
                $display("     tlast / tuser errors     : %0d", pp_flag_err);
                $display("     input tlast error flag   : %b", pp_tlast_err);
                $display(" [3] column IFFT output (image)");
                $display("     received                 : %0d / 16384", idx);
                $display("     max error                : %0d LSB  (tolerance %0d)", max_err, TOL);
                $display("     error > 16 LSB           : %0d (reference)", n_over16);
                $display("     error > TOL              : %0d", n_over);
                $display("     TLAST errors             : %0d", n_lasterr);
                $display("     peak |RE| or |IM|        : %0d", peak);
                $display(" flags  row ovflo/tlast_err : %b / %b,  col ovflo/tlast_err : %b / %b",
                         row_ovflo, row_tlast_err, col_ovflo, col_tlast_err);
                $display(" clocks : %0d,  dump : %s", cycles, OUT_FILE);
                if (cap_idx == 16384 && pp_idx == 16384 && pp_err == 0 && pp_flag_err == 0 && !pp_tlast_err)
                    $display(" RESULT PING-PONG   : PASS  (exact transpose)");
                else
                    $display(" RESULT PING-PONG   : FAIL");
                if (n_over == 0 && n_lasterr == 0 && !row_ovflo && !row_tlast_err && !col_ovflo && !col_tlast_err)
                    $display(" RESULT COLUMN IFFT : PASS  (2D IFFT image OK)");
                else
                    $display(" RESULT COLUMN IFFT : FAIL");
                $display("==========================================================");
                if (fd != 0) $fclose(fd);
                $finish;
            end
        end

        if (cycles > TIMEOUT) begin
            $display("TIMEOUT after %0d clocks: captured %0d, ping-pong sent %0d, image %0d",
                     TIMEOUT, cap_idx, pp_idx, idx);
            $display("  p1_busy=%b, bank_full=%b, img_valid=%b", p1_busy, pp_bank_full, img_valid);
            $finish;
        end
    end

endmodule
