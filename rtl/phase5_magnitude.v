`timescale 1ns / 1ps
// ============================================================================
// Phase 5 : magnitude + 8-bit normalization
//
//   column IFFT (Phase 4)  --AXI4-Stream-->  [ |z| = sqrt(RE^2 + IM^2) ]  -->  8-bit pixel  --> frame buffer
//
//   Input  : {IM[31:16], RE[15:0]}, column-major order (x outer, y inner), 16384 per frame
//   Output : pixel = min(255, floor(|z|) >> shift), same order
//            m_tuser = first pixel of a frame (SOF), m_tlast = last pixel of a column
//
//   |z| is computed exactly (no approximation):
//     stage 1      : register RE, IM
//     stage 2      : RE*RE, IM*IM          (DSP48)
//     stage 3      : RE^2 + IM^2           (32-bit unsigned, max 2^31)
//     stage 4..19  : integer square root, 2 bits of the radicand per stage (16 stages)
//     stage 20     : >> shift, saturate to 8 bits
//   Latency 20 clocks, throughput 1 pixel per clock.
//
//   Flow control: one clock enable for the whole pipeline.
//     ce = !m_tvalid || m_tready,  s_tready = ce
//   When the output is not accepted, every stage holds.
//
//   shift : 6 for the current data (peak |z| ~ 12200 -> ~190). Can be tied to
//           board switches to adjust brightness at run time.
// ============================================================================
module phase5_magnitude (
    input  wire        clk,               // 100 MHz
    input  wire        rst_n,             // active-low, synchronous
    input  wire [3:0]  shift,             // brightness: pixel = |z| >> shift

    // ---------------- from column IFFT (Phase 4) ----------------
    input  wire [31:0] s_tdata,           // {IM[31:16], RE[15:0]}
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire        s_tlast,           // end of column (checked only)

    // ---------------- to frame buffer (Phase 6) ----------------
    output reg  [7:0]  m_tdata,           // 8-bit gray pixel
    output reg         m_tvalid,
    input  wire        m_tready,          // tie to 1'b1 for frame_buffer_128
    output reg         m_tuser,           // SOF : first pixel of a frame
    output reg         m_tlast,           // last pixel of a column (y = 127)

    // ---------------- status ----------------
    output reg         tlast_err,         // sticky: input TLAST not on every 128th sample
    output reg  [15:0] peak_mag           // largest |z| since reset (to choose shift)
);

    localparam SQ = 16;                   // square-root stages (32-bit radicand -> 16-bit root)

    // ========================================================================
    // Flow control
    // ========================================================================
    wire ce      = !m_tvalid || m_tready;
    assign s_tready = ce;
    wire in_beat = s_tvalid && ce;

    // ========================================================================
    // Pixel counter -> SOF / end-of-column flags, TLAST check
    // ========================================================================
    reg [13:0] pix_cnt;                   // 0 .. 16383 (column-major index)

    always @(posedge clk) begin
        if (!rst_n) begin
            pix_cnt   <= 14'd0;
            tlast_err <= 1'b0;
        end else if (in_beat) begin
            pix_cnt <= pix_cnt + 1'b1;    // wraps 16383 -> 0 (next frame)
            if (s_tlast != (pix_cnt[6:0] == 7'd127)) tlast_err <= 1'b1;
        end
    end

    // ========================================================================
    // Stage 1 : input register
    // ========================================================================
    reg signed [15:0] s1_re, s1_im;
    reg               s1_v, s1_sof, s1_eol;

    // ========================================================================
    // Stage 2 : squares
    // ========================================================================
    reg        [31:0] s2_re2, s2_im2;     // each <= 2^30
    reg               s2_v, s2_sof, s2_eol;

    // ========================================================================
    // Stage 3 .. 19 : sum, then square root (index 0 = sum, index 16 = result)
    // ========================================================================
    reg [31:0] q_rad  [0:SQ];             // radicand, shifted left by 2 each stage
    reg [19:0] q_rem  [0:SQ];             // partial remainder
    reg [15:0] q_root [0:SQ];             // partial root
    reg        q_v    [0:SQ];
    reg        q_sof  [0:SQ];
    reg        q_eol  [0:SQ];

    // One digit of the restoring square root:
    //   rem_in = rem*4 + next two bits,  trial = root*4 + 1
    //   rem_in >= trial ? (rem_in - trial, root*2 + 1) : (rem_in, root*2)
    function [35:0] sqrt_step;            // returns {rem_out[19:0], root_out[15:0]}
        input [19:0] rem;
        input [15:0] root;
        input [1:0]  bits;
        reg   [19:0] rem_in;
        reg   [19:0] trial;
        begin
            rem_in = {rem[17:0], bits};
            trial  = {2'b00, root, 2'b01};
            if (rem_in >= trial)
                sqrt_step = {rem_in - trial, root[14:0], 1'b1};
            else
                sqrt_step = {rem_in,         root[14:0], 1'b0};
        end
    endfunction

    // ========================================================================
    // Stage 20 : shift + saturate
    // ========================================================================
    wire [15:0] mag     = q_root[SQ];
    wire [15:0] mag_shr = mag >> shift;
    wire [7:0]  pix     = (|mag_shr[15:8]) ? 8'hFF : mag_shr[7:0];

    // ========================================================================
    // Pipeline registers (all advance together when ce = 1)
    // ========================================================================
    integer k;

    always @(posedge clk) begin
        if (!rst_n) begin
            s1_v <= 1'b0;
            s2_v <= 1'b0;
            for (k = 0; k <= SQ; k = k + 1) q_v[k] <= 1'b0;
            m_tvalid <= 1'b0;
            m_tdata  <= 8'd0;
            m_tuser  <= 1'b0;
            m_tlast  <= 1'b0;
            peak_mag <= 16'd0;
        end else if (ce) begin
            // ---- stage 1 ----
            s1_v   <= in_beat;
            s1_re  <= s_tdata[15:0];
            s1_im  <= s_tdata[31:16];
            s1_sof <= (pix_cnt == 14'd0);
            s1_eol <= (pix_cnt[6:0] == 7'd127);

            // ---- stage 2 ----
            s2_v   <= s1_v;
            s2_re2 <= s1_re * s1_re;
            s2_im2 <= s1_im * s1_im;
            s2_sof <= s1_sof;
            s2_eol <= s1_eol;

            // ---- stage 3 : sum ----
            q_v[0]    <= s2_v;
            q_rad[0]  <= s2_re2 + s2_im2;
            q_rem[0]  <= 20'd0;
            q_root[0] <= 16'd0;
            q_sof[0]  <= s2_sof;
            q_eol[0]  <= s2_eol;

            // ---- stages 4 .. 19 : square root ----
            for (k = 0; k < SQ; k = k + 1) begin
                {q_rem[k+1], q_root[k+1]} <= sqrt_step(q_rem[k], q_root[k], q_rad[k][31:30]);
                q_rad[k+1] <= {q_rad[k][29:0], 2'b00};
                q_v[k+1]   <= q_v[k];
                q_sof[k+1] <= q_sof[k];
                q_eol[k+1] <= q_eol[k];
            end

            // ---- stage 20 : output ----
            m_tvalid <= q_v[SQ];
            m_tdata  <= pix;
            m_tuser  <= q_v[SQ] && q_sof[SQ];
            m_tlast  <= q_v[SQ] && q_eol[SQ];
            if (q_v[SQ] && (mag > peak_mag)) peak_mag <= mag;
        end
    end

endmodule
