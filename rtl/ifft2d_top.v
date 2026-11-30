`timescale 1ns / 1ps
// ============================================================================
// 2D IFFT pipeline : Phase 1 -> Phase 2 -> Phase 3 -> Phase 4
//
//   Phase 1  phase1_rom_reader : k-space ROM (.coe) + reader + checkerboard sign
//   Phase 2  phase2_ifft_row   : row IFFT    (kx -> x),  xfft_0, divide by 4
//   Phase 3  phase3_pingpong   : ping-pong transpose buffer (row order in, column order out)
//   Phase 4  phase2_ifft_row   : column IFFT (ky -> y),  same module / same xfft_0 IP, divide by 4
//
//   Output (to Phase 5) : complex image, column-major order
//                         (x = 0: y = 0..127, then x = 1: y = 0..127, ...)
//                         {IM[31:16], RE[15:0]}
// ============================================================================
module ifft2d_top #(
    parameter       USE_OVFLO = 1,               // must match the OVFLO setting of xfft_0
    parameter [7:0] SCALE_SCH = 8'b0001_0001,    // same schedule for rows and columns
    parameter       REPEAT    = 0                // 1: Phase 1 sends the frame again and again
)(
    input  wire        clk,                      // 100 MHz
    input  wire        rst_n,

    // ---------------- 2D IFFT result -> Phase 5 ----------------
    output wire [31:0] img_data,                 // {IM[31:16], RE[15:0]}
    output wire        img_valid,
    output wire        img_last,                 // last sample of a column (y = 127)
    input  wire        img_ready,                // tie to 1'b1 if there is no Phase 5 yet

    // ---------------- status (LED / ILA) ----------------
    output wire        p1_busy,
    output wire        p1_done,
    output wire [1:0]  pp_bank_full,
    output wire        row_ovflo,
    output wire        row_tlast_err,
    output wire        pp_tlast_err,
    output wire        col_ovflo,
    output wire        col_tlast_err
);

    // ---------------- Phase 1 -> Phase 2 ----------------
    wire [31:0] k_tdata;
    wire        k_tvalid, k_tready;

    // ---------------- Phase 2 -> Phase 3 ----------------
    wire [31:0] row_tdata;
    wire        row_tvalid, row_tready, row_tlast;

    // ---------------- Phase 3 -> Phase 4 ----------------
    wire [31:0] pp_tdata;
    wire        pp_tvalid, pp_tready, pp_tlast, pp_tuser;

    // ========================================================================
    // Phase 1 : k-space ROM + reader
    // ========================================================================
    phase1_rom_reader #(
        .REPEAT       (REPEAT),
        .CHECKER_SIGN (1),
        .AUTO_START   (1)
    ) u_phase1 (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (1'b0),
        .m_tdata    (k_tdata),
        .m_tvalid   (k_tvalid),
        .m_tready   (k_tready),
        .m_tlast    (),
        .busy       (p1_busy),
        .frame_done (p1_done)
    );

    // ========================================================================
    // Phase 2 : row IFFT
    // ========================================================================
    phase2_ifft_row #(
        .SCALE_SCH (SCALE_SCH),
        .USE_OVFLO (USE_OVFLO)
    ) u_phase2 (
        .clk            (clk),
        .rst_n          (rst_n),
        .kspace_data    (k_tdata),
        .data_valid     (k_tvalid),
        .rom_ready      (k_tready),
        .ifft1_data     (row_tdata),
        .ifft1_valid    (row_tvalid),
        .ifft1_last     (row_tlast),
        .pong_ready     (row_tready),
        .ovflo_flag     (row_ovflo),
        .tlast_err_flag (row_tlast_err)
    );

    // ========================================================================
    // Phase 3 : ping-pong transpose buffer
    // ========================================================================
    phase3_pingpong u_phase3 (
        .clk           (clk),
        .rst_n         (rst_n),
        .s_tdata       (row_tdata),
        .s_tvalid      (row_tvalid),
        .s_tready      (row_tready),
        .s_tlast       (row_tlast),
        .m_tdata       (pp_tdata),
        .m_tvalid      (pp_tvalid),
        .m_tready      (pp_tready),
        .m_tlast       (pp_tlast),
        .m_tuser       (pp_tuser),
        .bank_full     (pp_bank_full),
        .wr_frame_done (),
        .rd_frame_done (),
        .tlast_err     (pp_tlast_err)
    );

    // ========================================================================
    // Phase 4 : column IFFT (same module and IP as the row IFFT)
    // ========================================================================
    phase2_ifft_row #(
        .SCALE_SCH (SCALE_SCH),
        .USE_OVFLO (USE_OVFLO)
    ) u_phase4 (
        .clk            (clk),
        .rst_n          (rst_n),
        .kspace_data    (pp_tdata),
        .data_valid     (pp_tvalid),
        .rom_ready      (pp_tready),
        .ifft1_data     (img_data),
        .ifft1_valid    (img_valid),
        .ifft1_last     (img_last),
        .pong_ready     (img_ready),
        .ovflo_flag     (col_ovflo),
        .tlast_err_flag (col_tlast_err)
    );

endmodule
