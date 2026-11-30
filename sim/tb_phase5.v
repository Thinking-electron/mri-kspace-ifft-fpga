`timescale 1ns / 1ps
// ============================================================================
// Testbench : phase5_magnitude (standalone, no IP -> runs in seconds)
//
//   Input  : img_hw.txt = the real column-IFFT output dumped by tb_ifft2d_top
//            (column-major, {IM[31:16], RE[15:0]}), sent FRAMES times
//   Check  : every output pixel must equal  min(255, floor(sqrt(RE^2+IM^2)) >> SHIFT)
//            computed here bit-exactly -> 0 mismatches expected.
//            m_tuser must be 1 only on the first pixel of each frame,
//            m_tlast only on every 128th pixel.
//   Random s_tvalid and m_tready test the pipeline stall logic.
//   Output : pix_hw.txt (first frame, 8-bit, column-major) for view_pixels.py
//   Run    : Run Behavioral Simulation, then "Run All" (F3).
// ============================================================================
module tb_phase5;

    // ---------------- Settings ----------------
    localparam       SHIFT   = 6;
    localparam [3:0] SHIFT_W = SHIFT;
    localparam FRAMES    = 2;           // 2 frames: also checks SOF of the next frame
    localparam VALID_PCT = 80;          // probability (%) that the source offers a sample
    localparam READY_PCT = 70;          // probability (%) that the sink accepts
    localparam TOTAL     = FRAMES * 16384;
    localparam TIMEOUT   = 400000;
    localparam IN_FILE   = "D:/MRIproject/img_hw.txt";      // Phase 4 output (from tb_ifft2d_top)
    localparam OUT_FILE  = "D:/MRIproject/pix_hw.txt";

    // ---------------- Clock / reset ----------------
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst_n = 1'b0;
    initial begin
        repeat (10) @(posedge clk);
        rst_n <= 1'b1;
    end

    // ---------------- DUT ----------------
    reg  [31:0] s_tdata  = 32'd0;
    reg         s_tvalid = 1'b0;
    reg         s_tlast  = 1'b0;
    wire        s_tready;
    wire [7:0]  m_tdata;
    wire        m_tvalid, m_tuser, m_tlast;
    reg         m_tready = 1'b0;
    wire        tlast_err;
    wire [15:0] peak_mag;

    phase5_magnitude u_dut (
        .clk       (clk),
        .rst_n     (rst_n),
        .shift     (SHIFT_W),
        .s_tdata   (s_tdata),
        .s_tvalid  (s_tvalid),
        .s_tready  (s_tready),
        .s_tlast   (s_tlast),
        .m_tdata   (m_tdata),
        .m_tvalid  (m_tvalid),
        .m_tready  (m_tready),
        .m_tuser   (m_tuser),
        .m_tlast   (m_tlast),
        .tlast_err (tlast_err),
        .peak_mag  (peak_mag)
    );

    // ---------------- Input data ----------------
    reg [31:0] in_mem [0:16383];
    initial $readmemh(IN_FILE, in_mem);

    // ---------------- Source (AXI master): holds data until accepted ----------------
    integer in_idx = 0;                 // number of samples accepted by the DUT

    always @(posedge clk) begin
        if (!rst_n) begin
            s_tvalid <= 1'b0;
        end else begin
            if (s_tvalid && s_tready) in_idx = in_idx + 1;
            if (!s_tvalid || s_tready) begin
                if (in_idx < TOTAL && (({$random} % 100) < VALID_PCT)) begin
                    s_tvalid <= 1'b1;
                    s_tdata  <= in_mem[in_idx % 16384];
                    s_tlast  <= ((in_idx % 128) == 127);
                end else begin
                    s_tvalid <= 1'b0;
                end
            end
        end
    end

    // ---------------- Sink: random ready ----------------
    always @(posedge clk) begin
        m_tready <= (({$random} % 100) < READY_PCT);
    end

    // ---------------- Reference model (bit-exact) ----------------
    function [15:0] isqrt32;
        input [31:0] d;
        reg   [31:0] rem, root, trial;
        integer      i;
        begin
            rem  = 32'd0;
            root = 32'd0;
            for (i = 15; i >= 0; i = i - 1) begin
                rem   = (rem << 2) | ((d >> (2 * i)) & 32'd3);
                trial = (root << 2) | 32'd1;
                if (rem >= trial) begin
                    rem  = rem - trial;
                    root = (root << 1) | 32'd1;
                end else begin
                    root = root << 1;
                end
            end
            isqrt32 = root[15:0];
        end
    endfunction

    function [7:0] pix_ref;
        input [31:0] w;
        integer      re, im;
        reg   [31:0] d;
        reg   [15:0] mag;
        reg   [15:0] sh;
        begin
            re  = $signed(w[15:0]);
            im  = $signed(w[31:16]);
            d   = re * re + im * im;
            mag = isqrt32(d);
            sh  = mag >> SHIFT;
            pix_ref = (sh > 16'd255) ? 8'hFF : sh[7:0];
        end
    endfunction

    // ---------------- Check outputs ----------------
    integer fd;
    initial begin
        fd = $fopen(OUT_FILE, "w");
        if (fd == 0) $display("WARNING: cannot open %s", OUT_FILE);
    end

    integer out_idx  = 0;
    integer n_err    = 0;
    integer n_flag   = 0;
    integer cycles   = 0;
    integer max_pix  = 0;
    reg [7:0] exp_pix;

    always @(posedge clk) begin
        cycles = cycles + 1;

        if (rst_n && m_tvalid && m_tready) begin
            exp_pix = pix_ref(in_mem[out_idx % 16384]);
            if (m_tdata !== exp_pix) begin
                n_err = n_err + 1;
                if (n_err <= 10)
                    $display("PIXEL MISMATCH %5d (x %3d, y %3d): got %0d  exp %0d  (in %08h)",
                             out_idx, (out_idx % 16384) / 128, out_idx % 128,
                             m_tdata, exp_pix, in_mem[out_idx % 16384]);
            end
            if ((m_tuser != ((out_idx % 16384) == 0)) || (m_tlast != ((out_idx % 128) == 127))) begin
                n_flag = n_flag + 1;
                if (n_flag <= 5)
                    $display("FLAG ERROR at %0d: tuser=%b tlast=%b", out_idx, m_tuser, m_tlast);
            end
            if (m_tdata > max_pix) max_pix = m_tdata;
            if (out_idx == 64*128 + 64)
                $display("image center (x 64, y 64): pixel %0d", m_tdata);
            if (out_idx < 16384 && fd != 0) $fwrite(fd, "%02h\n", m_tdata);
            out_idx = out_idx + 1;

            if (out_idx == TOTAL) begin
                $display("==========================================================");
                $display(" pixels out        : %0d / %0d  (%0d frames)", out_idx, TOTAL, FRAMES);
                $display(" pixel mismatches  : %0d", n_err);
                $display(" tuser/tlast errors: %0d", n_flag);
                $display(" input tlast_err   : %b", tlast_err);
                $display(" peak |z|          : %0d  ->  >> %0d = %0d", peak_mag, SHIFT, peak_mag >> SHIFT);
                $display(" max pixel         : %0d", max_pix);
                $display(" clocks            : %0d,  dump : %s", cycles, OUT_FILE);
                if (n_err == 0 && n_flag == 0 && !tlast_err)
                    $display(" RESULT PHASE 5    : PASS  (bit-exact magnitude + 8-bit pixels)");
                else
                    $display(" RESULT PHASE 5    : FAIL");
                $display("==========================================================");
                if (fd != 0) $fclose(fd);
                $finish;
            end
        end

        if (cycles > TIMEOUT) begin
            $display("TIMEOUT: %0d pixels in %0d clocks (in_idx %0d)", out_idx, TIMEOUT, in_idx);
            $finish;
        end
    end

endmodule
