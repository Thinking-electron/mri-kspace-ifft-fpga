`timescale 1ns / 1ps
// ============================================================================
// Phase 2 : Row-direction 128-point IFFT
//
//   Phase 1 (phase1_rom_reader)  --AXI4-Stream-->  [xfft_0]  --AXI4-Stream-->  Phase 3
//
//   Input  : 32-bit {Q[31:16], I[15:0]}, 128 samples = one row
//            (checkerboard sign for fftshift is already applied in Phase 1)
//   Output : 32-bit {IM[31:16], RE[15:0]}, 128 samples = one row, natural order
//
//   xfft_0 settings (IP Catalog > Fast Fourier Transform)
//     Configuration  : Channels 1 / Length 128 / 100 MHz / Pipelined, Streaming I/O
//                      Run Time Configurable Transform Length: off
//     Implementation : Fixed Point / Scaled / Convergent Rounding
//                      Input Data Width 16 / Phase Factor Width 16
//                      ARESETn: on / ACLKEN: off
//                      Output Ordering: Natural Order / XK_INDEX: off
//                      OVFLO: on (when USE_OVFLO = 1)
//                      Throttle Scheme: Non Real Time
//     Detailed Impl. : defaults
//
//   Port policy: only ports that exist in every configuration above are connected.
//   (Connecting a port the IP does not have is an error;
//    leaving an existing IP output unconnected is fine.)
// ============================================================================
module phase2_ifft_row #(
    // Scaling schedule {stage3, stage2, stage1, stage0}, 2 bits each = right shifts at that stage
    //   8'b00_01_00_01 : divide by 2 at stage 0 and stage 2 -> total divide by 4
    //   (measured on the actual k-space: row output max ~9.6k, column output max ~11.9k,
    //    limit 32767)
    parameter [7:0] SCALE_SCH = 8'b0001_0001,
    parameter       FWD_INV   = 1'b0,      // 0 = IFFT, 1 = FFT
    parameter       USE_OVFLO = 1          // 1 if OVFLO is enabled in xfft_0, 0 otherwise
)(
    input  wire        clk,                // 100 MHz
    input  wire        rst_n,              // active-low, hold for at least 2 clocks

    // ---------------- Phase 1 -> Phase 2 ----------------
    input  wire [31:0] kspace_data,        // {Q[31:16], I[15:0]}
    input  wire        data_valid,
    output wire        rom_ready,          // = s_axis_data_tready

    // ---------------- Phase 2 -> Phase 3 ----------------
    output wire [31:0] ifft1_data,         // {IM[31:16], RE[15:0]}
    output wire        ifft1_valid,
    output wire        ifft1_last,         // last sample of a row (128th)
    input  wire        pong_ready,         // downstream ready (tie to 1'b1 if no Phase 3 yet)

    // ---------------- Debug (sticky until reset) ----------------
    output reg         ovflo_flag,         // overflow occurred -> increase SCALE_SCH
    output reg         tlast_err_flag      // input TLAST misplaced -> check Phase 1 handshake
);

    // ========================================================================
    // 1. Input TLAST : asserted on every 128th accepted sample
    // ========================================================================
    wire       s_tready;
    reg  [6:0] col_cnt;                          // 0 .. 127

    wire in_fire = data_valid && s_tready;       // one sample is actually transferred

    always @(posedge clk) begin
        if (!rst_n)       col_cnt <= 7'd0;
        else if (in_fire) col_cnt <= col_cnt + 1'b1;   // wraps 127 -> 0
    end

    wire s_tlast = (col_cnt == 7'd127);
    assign rom_ready = s_tready;

    // ========================================================================
    // 2. Configuration : {7-bit pad, 8-bit SCALE_SCH, 1-bit FWD_INV} = 16 bits
    //    (default 16'h0022). Always valid -> the IP takes it before each frame.
    // ========================================================================
    wire [15:0] cfg_tdata  = {7'b0, SCALE_SCH, FWD_INV};
    wire        cfg_tvalid = 1'b1;
    wire        cfg_tready;

    // ========================================================================
    // 3. FFT IP
    // ========================================================================
    wire [7:0] status_tdata;
    wire       status_tvalid;
    wire       ev_tlast_unexpected;
    wire       ev_tlast_missing;

    generate
        if (USE_OVFLO) begin : g_fft_ovflo
            // OVFLO enabled: the status channel exists.
            // In Non Real Time mode it must always be accepted, or the IP stalls.
            xfft_0 u_xfft_row (
                .aclk                   (clk),
                .aresetn                (rst_n),

                .s_axis_config_tdata    (cfg_tdata),
                .s_axis_config_tvalid   (cfg_tvalid),
                .s_axis_config_tready   (cfg_tready),

                .s_axis_data_tdata      (kspace_data),
                .s_axis_data_tvalid     (data_valid),
                .s_axis_data_tready     (s_tready),
                .s_axis_data_tlast      (s_tlast),

                .m_axis_data_tdata      (ifft1_data),
                .m_axis_data_tvalid     (ifft1_valid),
                .m_axis_data_tready     (pong_ready),
                .m_axis_data_tlast      (ifft1_last),

                .m_axis_status_tdata    (status_tdata),
                .m_axis_status_tvalid   (status_tvalid),
                .m_axis_status_tready   (1'b1),

                .event_tlast_unexpected (ev_tlast_unexpected),
                .event_tlast_missing    (ev_tlast_missing)
            );
        end else begin : g_fft_plain
            // OVFLO disabled: no status channel
            xfft_0 u_xfft_row (
                .aclk                   (clk),
                .aresetn                (rst_n),

                .s_axis_config_tdata    (cfg_tdata),
                .s_axis_config_tvalid   (cfg_tvalid),
                .s_axis_config_tready   (cfg_tready),

                .s_axis_data_tdata      (kspace_data),
                .s_axis_data_tvalid     (data_valid),
                .s_axis_data_tready     (s_tready),
                .s_axis_data_tlast      (s_tlast),

                .m_axis_data_tdata      (ifft1_data),
                .m_axis_data_tvalid     (ifft1_valid),
                .m_axis_data_tready     (pong_ready),
                .m_axis_data_tlast      (ifft1_last),

                .event_tlast_unexpected (ev_tlast_unexpected),
                .event_tlast_missing    (ev_tlast_missing)
            );
            assign status_tdata  = 8'd0;
            assign status_tvalid = 1'b0;
        end
    endgenerate

    // ========================================================================
    // 4. Sticky debug flags
    // ========================================================================
    always @(posedge clk) begin
        if (!rst_n) begin
            ovflo_flag     <= 1'b0;
            tlast_err_flag <= 1'b0;
        end else begin
            if (status_tvalid && status_tdata[0])         ovflo_flag     <= 1'b1;
            if (ev_tlast_unexpected || ev_tlast_missing)  tlast_err_flag <= 1'b1;
        end
    end

endmodule
