`timescale 1ns / 1ps
// ============================================================================
// Board top : FPGA MRI reconstruction -> 800 x 480 TFT-LCD
//
//   clk_wiz_0 : 100 MHz board clock -> clk (100 MHz system) + pclk (33.333 MHz pixel)
//   ifft2d_top        Phase 1-4 : k-space ROM -> row IFFT -> ping-pong -> column IFFT
//   phase5_magnitude  Phase 5   : |z| -> 8-bit pixel (>> SHIFT)
//   phase6_display    Phase 6   : frame buffer -> video stream -> Video Out + VTC -> LCD
//
//   USE_RECON = 1 : the reconstructed image is written into the frame buffer after reset
//   USE_RECON = 0 : the reconstruction is not connected; the LCD shows INIT_FILE only
//                   (LCD-only test: INIT_FILE = "D:/MRIproject/frame_init.hex")
//
//   LEDs : led[0] image written   led[1] video locked
//          led[2] error (overflow / TLAST / underflow after lock)   led[3] heartbeat
//
//   Required IP : clk_wiz_0 (clk_out1 = 100 MHz, clk_out2 = 33.333 MHz, reset active high, locked)
// ============================================================================
module mri_lcd_top #(
    parameter       USE_RECON       = 1,
    parameter       INIT_FILE       = "",
    parameter [3:0] SHIFT           = 4'd6,
    parameter       BTN_ACTIVE_HIGH = 1      // 1: button reads 1 when pressed
)(
    input  wire       clk_50m,               // board oscillator (50 MHz)
    input  wire       btn_rst,               // reset button

    output wire       lcd_dclk,
    output wire [7:0] lcd_r,
    output wire [7:0] lcd_g,
    output wire [7:0] lcd_b,
    output wire       lcd_de,
    output wire       lcd_hsync,
    output wire       lcd_vsync,
    output wire       lcd_disp,              // display on (TFTLCD_DISP), 1 = on

    output wire [3:0] led
);

    // ========================================================================
    // Clocks
    // ========================================================================
    wire clk, pclk, mmcm_locked;
    wire btn = BTN_ACTIVE_HIGH ? btn_rst : ~btn_rst;

    clk_wiz_0 u_clk (
        .clk_in1  (clk_50m),
        .reset    (btn),
        .clk_out1 (clk),                     // 100 MHz
        .clk_out2 (pclk),                    // 33.333 MHz
        .locked   (mmcm_locked)
    );

    // ========================================================================
    // Resets : asserted asynchronously, released synchronously in each domain
    // ========================================================================
    wire rst_async_n = mmcm_locked & ~btn;

    reg [3:0] sys_rst_sr = 4'd0;
    always @(posedge clk or negedge rst_async_n) begin
        if (!rst_async_n) sys_rst_sr <= 4'd0;
        else              sys_rst_sr <= {sys_rst_sr[2:0], 1'b1};
    end
    wire sys_rst_n = sys_rst_sr[3];

    reg [3:0] pix_rst_sr = 4'd0;
    always @(posedge pclk or negedge rst_async_n) begin
        if (!rst_async_n) pix_rst_sr <= 4'd0;
        else              pix_rst_sr <= {pix_rst_sr[2:0], 1'b1};
    end
    wire pix_rst_n = pix_rst_sr[3];

    // ========================================================================
    // Phase 1-4 : 2D IFFT
    // ========================================================================
    wire [31:0] img_data;
    wire        img_valid, img_last, img_ready;
    wire        p1_busy, p1_done;
    wire [1:0]  pp_bank_full;
    wire        row_ovflo, row_tlast_err, pp_tlast_err, col_ovflo, col_tlast_err;

    ifft2d_top u_recon (
        .clk           (clk),
        .rst_n         (sys_rst_n),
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

    // ========================================================================
    // Phase 5 : magnitude -> 8-bit pixels
    // ========================================================================
    wire [7:0]  pix_data;
    wire        pix_valid, pix_sof;
    wire        p5_tlast_err;

    phase5_magnitude u_phase5 (
        .clk       (clk),
        .rst_n     (sys_rst_n),
        .shift     (SHIFT),
        .s_tdata   (img_data),
        .s_tvalid  (img_valid),
        .s_tready  (img_ready),
        .s_tlast   (img_last),
        .m_tdata   (pix_data),
        .m_tvalid  (pix_valid),
        .m_tready  (1'b1),                   // the frame buffer always accepts
        .m_tuser   (pix_sof),
        .m_tlast   (),
        .tlast_err (p5_tlast_err),
        .peak_mag  ()
    );

    // ========================================================================
    // Phase 6 : display
    // ========================================================================
    wire vout_locked, vout_underflow, vout_overflow;

    phase6_display #(
        .COL_MAJOR   (1),
        .INIT_FILE   (INIT_FILE),
        .USE_ODDR    (1),
        .DCLK_INVERT (0),                    // panel samples on the DCLK falling edge (datasheet)
        .HS_ACTIVE_LOW (1),                  // HSD is active low (datasheet)
        .VS_ACTIVE_LOW (1)                   // VSD is active low (datasheet)
    ) u_phase6 (
        .clk            (clk),
        .rst_n          (sys_rst_n),
        .pclk           (pclk),
        .pclk_rst_n     (pix_rst_n),
        .s_tdata        (pix_data),
        .s_tvalid       (USE_RECON ? pix_valid : 1'b0),
        .s_tuser        (pix_sof),
        .lcd_dclk       (lcd_dclk),
        .lcd_r          (lcd_r),
        .lcd_g          (lcd_g),
        .lcd_b          (lcd_b),
        .lcd_de         (lcd_de),
        .lcd_hsync      (lcd_hsync),
        .lcd_vsync      (lcd_vsync),
        .vout_locked    (vout_locked),
        .vout_underflow (vout_underflow),
        .vout_overflow  (vout_overflow)
    );

    assign lcd_disp  = sys_rst_n;

    // ========================================================================
    // Status LEDs
    // ========================================================================
    // led[0] : all 16384 pixels of the image have been written to the frame buffer
    reg [14:0] pix_count;
    reg        img_done;
    always @(posedge clk) begin
        if (!sys_rst_n) begin
            pix_count <= 15'd0;
            img_done  <= 1'b0;
        end else if (pix_valid && !img_done) begin
            pix_count <= pix_count + 1'b1;
            if (pix_count == 15'd16383) img_done <= 1'b1;
        end
    end

    // led[1] : video locked, brought into the 100 MHz domain
    reg [1:0] locked_sync = 2'b00;
    always @(posedge clk) locked_sync <= {locked_sync[0], vout_locked};

    // led[2] : any error (sticky). Underflow counts only after the first lock.
    reg seen_lock_pix, uflow_pix;
    always @(posedge pclk) begin
        if (!pix_rst_n) begin
            seen_lock_pix <= 1'b0;
            uflow_pix     <= 1'b0;
        end else begin
            if (vout_locked)                   seen_lock_pix <= 1'b1;
            if (seen_lock_pix && vout_underflow) uflow_pix   <= 1'b1;
        end
    end

    reg [1:0] uflow_sync = 2'b00;
    reg       err_flag;
    always @(posedge clk) begin
        uflow_sync <= {uflow_sync[0], uflow_pix};
        if (!sys_rst_n)
            err_flag <= 1'b0;
        else if (row_ovflo | row_tlast_err | pp_tlast_err | col_ovflo | col_tlast_err |
                 p5_tlast_err | vout_overflow | uflow_sync[1])
            err_flag <= 1'b1;
    end

    // led[3] : heartbeat (about 1.5 Hz at 100 MHz)
    reg [25:0] hb = 26'd0;
    always @(posedge clk) hb <= hb + 1'b1;

    assign led = {hb[25], err_flag, locked_sync[1], img_done};

endmodule
