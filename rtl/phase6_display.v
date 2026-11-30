`timescale 1ns / 1ps
// ============================================================================
// Phase 6 : display path  (8-bit pixels -> 800 x 480 TFT-LCD, image in the center)
//
//   [100 MHz domain]
//   Phase 5 pixels --> p6_frame_buffer (128x128x8, BRAM) --> p6_video_gen (800x480 AXI4-Stream,
//                      written once                          read every frame, SOF/EOL)
//                                                                  |
//                                                     v_axi4s_vid_out_0  (async FIFO inside)
//   [pixel clock domain, 33.333 MHz]                               |  <-- v_tc_0 (timing)
//                                                     IOB registers + ODDR (DCLK) --> LCD pins
//
//   Image window : x = 336..463, y = 176..303 (center), outside = black
//
//   Required IPs (IP Catalog, keep these component names):
//     v_tc_0             Video Timing Controller : generation only, no AXI4-Lite, custom 800x480
//     v_axi4s_vid_out_0  AXI4-Stream to Video Out : RGB, 8 bit, 1 pixel/clk, independent clocks, slave
//   Compare the port list below with each IP's .veo after generating them.
// ============================================================================


// ============================================================================
// Frame buffer : 128 x 128 x 8 bits, simple dual-port block RAM (1-clock read latency)
//   Write : pixel stream from Phase 5. SOF (s_tuser) restarts the address at (0, 0).
//   Read  : address {y, x}, used by p6_video_gen.
//   COL_MAJOR = 1 : input order is x outer / y inner (Phase 5 output order)
//   INIT_FILE     : optional $readmemh file, one 8-bit hex value per line, address = y*128 + x
// ============================================================================
module p6_frame_buffer #(
    parameter COL_MAJOR = 1,
    parameter INIT_FILE = ""
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire [7:0]  s_tdata,
    input  wire        s_tvalid,
    input  wire        s_tuser,
    input  wire [13:0] rd_addr,          // {y[6:0], x[6:0]}
    output reg  [7:0]  rd_data           // valid 1 clock after rd_addr
);

    (* ram_style = "block" *) reg [7:0] mem [0:16383];

    integer i;
    generate
        if (INIT_FILE != "") begin : g_init_file
            initial $readmemh(INIT_FILE, mem);
        end else begin : g_init_zero
            initial for (i = 0; i < 16384; i = i + 1) mem[i] = 8'd0;
        end
    endgenerate

    // fast counter steps every pixel, slow counter steps every 128 pixels
    reg  [6:0]  fast_cnt, slow_cnt;
    wire [6:0]  cur_fast = s_tuser ? 7'd0 : fast_cnt;
    wire [6:0]  cur_slow = s_tuser ? 7'd0 : slow_cnt;
    // memory address is always {y, x}
    //   column-major input : y is fast, x is slow -> {fast, slow}
    //   row-major input    : x is fast, y is slow -> {slow, fast}
    wire [13:0] wr_addr  = COL_MAJOR ? {cur_fast, cur_slow} : {cur_slow, cur_fast};

    always @(posedge clk) begin
        if (s_tvalid) mem[wr_addr] <= s_tdata;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            fast_cnt <= 7'd0;
            slow_cnt <= 7'd0;
        end else if (s_tvalid) begin
            fast_cnt <= cur_fast + 1'b1;
            slow_cnt <= (cur_fast == 7'd127) ? cur_slow + 1'b1 : cur_slow;
        end
    end

    always @(posedge clk) begin
        rd_data <= mem[rd_addr];
    end

endmodule


// ============================================================================
// Video stream generator : reads the frame buffer every frame and sends an
// 800 x 480 AXI4-Stream video frame (RGB 24 bit, gray: R = G = B).
//   SOF (TUSER) on pixel (0,0), EOL (TLAST) on x = 799 of every line.
//   Speed is set by TREADY (the FIFO inside v_axi4s_vid_out_0).
//   On a stall the address of the held pixel is issued again, so the 1-clock
//   BRAM latency never shifts the data.
// ============================================================================
module p6_video_gen #(
    parameter       H_ACTIVE = 800,
    parameter       V_ACTIVE = 480,
    parameter       IMG_W    = 128,
    parameter       IMG_H    = 128,
    parameter       IMG_X0   = (H_ACTIVE - IMG_W) / 2,   // 336
    parameter       IMG_Y0   = (V_ACTIVE - IMG_H) / 2,   // 176
    parameter [7:0] BG_GRAY  = 8'd0
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,               // tie to 1'b1: start after reset and keep running

    output wire [13:0] fb_addr,             // {y, x}
    input  wire [7:0]  fb_data,             // valid 1 clock after fb_addr

    output reg  [23:0] m_axis_video_tdata,  // Xilinx RGB order: [23:16] R, [15:8] B, [7:0] G
    output reg         m_axis_video_tvalid,
    input  wire        m_axis_video_tready,
    output reg         m_axis_video_tuser,  // SOF
    output reg         m_axis_video_tlast   // EOL
);

    reg [10:0] x_cnt;                       // next screen coordinate to enter stage 1
    reg [9:0]  y_cnt;
    reg        run;

    reg        v1;                          // stage 1 : pixel being read from the frame buffer
    reg [6:0]  x1, y1;
    reg        win1, sof1, eol1;

    always @(posedge clk) begin
        if (!rst_n)     run <= 1'b0;
        else if (start) run <= 1'b1;
    end

    wire out_ce = !m_axis_video_tvalid || m_axis_video_tready;
    wire adv1   = run && (out_ce || !v1);

    wire        in_win_c = (x_cnt >= IMG_X0) && (x_cnt < IMG_X0 + IMG_W) &&
                           (y_cnt >= IMG_Y0) && (y_cnt < IMG_Y0 + IMG_H);
    wire [10:0] rel_x_c  = x_cnt - IMG_X0;
    wire [9:0]  rel_y_c  = y_cnt - IMG_Y0;
    wire        sof_c    = (x_cnt == 0) && (y_cnt == 0);
    wire        eol_c    = (x_cnt == H_ACTIVE - 1);

    assign fb_addr = adv1 ? {rel_y_c[6:0], rel_x_c[6:0]} : {y1, x1};

    wire [7:0] gray1 = win1 ? fb_data : BG_GRAY;

    always @(posedge clk) begin
        if (!rst_n) begin
            x_cnt <= 11'd0;
            y_cnt <= 10'd0;
            v1    <= 1'b0;
            x1    <= 7'd0;  y1   <= 7'd0;
            win1  <= 1'b0;  sof1 <= 1'b0;  eol1 <= 1'b0;
            m_axis_video_tvalid <= 1'b0;
            m_axis_video_tdata  <= 24'd0;
            m_axis_video_tuser  <= 1'b0;
            m_axis_video_tlast  <= 1'b0;
        end else begin
            // ---- output register ----
            if (out_ce) begin
                m_axis_video_tvalid <= v1;
                m_axis_video_tdata  <= {gray1, gray1, gray1};
                m_axis_video_tuser  <= sof1;
                m_axis_video_tlast  <= eol1;
            end

            // ---- stage 1 + raster counters ----
            if (adv1) begin
                v1   <= 1'b1;
                x1   <= rel_x_c[6:0];
                y1   <= rel_y_c[6:0];
                win1 <= in_win_c;
                sof1 <= sof_c;
                eol1 <= eol_c;
                if (x_cnt == H_ACTIVE - 1) begin
                    x_cnt <= 11'd0;
                    y_cnt <= (y_cnt == V_ACTIVE - 1) ? 10'd0 : y_cnt + 1'b1;
                end else begin
                    x_cnt <= x_cnt + 1'b1;
                end
            end
        end
    end

endmodule


// ============================================================================
// Phase 6 top : frame buffer + generator + Video Out + VTC + LCD pin registers
// ============================================================================
module phase6_display #(
    parameter COL_MAJOR   = 1,          // Phase 5 output is column-major
    parameter INIT_FILE   = "",         // e.g. "D:/MRIproject/frame_init.hex" to preload an image
    parameter USE_ODDR    = 1,          // 1: forward DCLK with ODDR (hardware), 0: simple (simulation)
    parameter DCLK_INVERT = 1,          // 1: panel samples on the DCLK rising edge in the data center
    parameter HS_ACTIVE_LOW = 1,        // panel HSYNC polarity (VTC itself is set to Active High)
    parameter VS_ACTIVE_LOW = 1         // panel VSYNC polarity (VTC itself is set to Active High)
)(
    input  wire       clk,              // 100 MHz system clock
    input  wire       rst_n,            // active-low, synchronous to clk
    input  wire       pclk,             // pixel clock 33.333 MHz
    input  wire       pclk_rst_n,       // active-low, synchronous to pclk

    // ---------------- 8-bit pixels from Phase 5 ----------------
    input  wire [7:0] s_tdata,
    input  wire       s_tvalid,
    input  wire       s_tuser,          // SOF

    // ---------------- LCD pins ----------------
    output wire       lcd_dclk,
    output wire [7:0] lcd_r,
    output wire [7:0] lcd_g,
    output wire [7:0] lcd_b,
    output wire       lcd_de,
    output wire       lcd_hsync,
    output wire       lcd_vsync,

    // ---------------- status ----------------
    output wire       vout_locked,      // stream and timing are aligned
    output wire       vout_underflow,   // FIFO ran empty during active video
    output wire       vout_overflow     // FIFO was full while data arrived
);

    // ========================================================================
    // 1. Frame buffer
    // ========================================================================
    wire [13:0] fb_addr;
    wire [7:0]  fb_data;

    p6_frame_buffer #(
        .COL_MAJOR (COL_MAJOR),
        .INIT_FILE (INIT_FILE)
    ) u_fb (
        .clk      (clk),
        .rst_n    (rst_n),
        .s_tdata  (s_tdata),
        .s_tvalid (s_tvalid),
        .s_tuser  (s_tuser),
        .rd_addr  (fb_addr),
        .rd_data  (fb_data)
    );

    // ========================================================================
    // 2. Video stream generator (800 x 480 AXI4-Stream)
    // ========================================================================
    wire [23:0] v_tdata;
    wire        v_tvalid, v_tready, v_tuser, v_tlast;

    p6_video_gen u_gen (
        .clk                 (clk),
        .rst_n               (rst_n),
        .start               (1'b1),
        .fb_addr             (fb_addr),
        .fb_data             (fb_data),
        .m_axis_video_tdata  (v_tdata),
        .m_axis_video_tvalid (v_tvalid),
        .m_axis_video_tready (v_tready),
        .m_axis_video_tuser  (v_tuser),
        .m_axis_video_tlast  (v_tlast)
    );

    // ========================================================================
    // 3. Video Timing Controller (pixel clock domain)
    //    Slave mode: Video Out controls the generator with two signals
    //      vtg_ce        -> gen_clken : run / hold the timing generator
    //      sof_state_out -> sof_state : where the stream start of frame is
    //    Both are needed; without sof_state the image ends up shifted and locks late.
    // ========================================================================
    wire vtg_ce;
    wire vout_sof_state;                // Video Out -> VTC : stream start-of-frame state (slave mode)
    wire vtc_hsync, vtc_hblank, vtc_vsync, vtc_vblank, vtc_active;

    v_tc_0 u_vtc (
        .clk              (pclk),
        .clken            (1'b1),
        .gen_clken        (vtg_ce),
        .sof_state        (vout_sof_state),   // must come from Video Out (PG016), not a constant
        .hsync_out        (vtc_hsync),
        .hblank_out       (vtc_hblank),
        .vsync_out        (vtc_vsync),
        .vblank_out       (vtc_vblank),
        .active_video_out (vtc_active),
        .resetn           (pclk_rst_n),
        .fsync_out        ()
    );

    // ========================================================================
    // 4. AXI4-Stream to Video Out (stream in at 100 MHz, video out at pclk)
    // ========================================================================
    wire [23:0] vid_data;
    wire        vid_active, vid_hsync, vid_vsync;

    v_axi4s_vid_out_0 u_vout (
        .aclk                (clk),
        .aclken              (1'b1),
        .aresetn             (rst_n),

        .s_axis_video_tdata  (v_tdata),
        .s_axis_video_tvalid (v_tvalid),
        .s_axis_video_tready (v_tready),
        .s_axis_video_tuser  (v_tuser),
        .s_axis_video_tlast  (v_tlast),
        .fid                 (1'b0),

        .vid_io_out_clk      (pclk),
        .vid_io_out_ce       (1'b1),
        .vid_io_out_reset    (~pclk_rst_n),
        .vid_active_video    (vid_active),
        .vid_vsync           (vid_vsync),
        .vid_hsync           (vid_hsync),
        .vid_vblank          (),
        .vid_hblank          (),
        .vid_field_id        (),
        .vid_data            (vid_data),

        .vtg_vsync           (vtc_vsync),
        .vtg_hsync           (vtc_hsync),
        .vtg_vblank          (vtc_vblank),
        .vtg_hblank          (vtc_hblank),
        .vtg_active_video    (vtc_active),
        .vtg_field_id        (1'b0),
        .vtg_ce              (vtg_ce),
        .sof_state_out       (vout_sof_state),   // name as in v_axi4s_vid_out_0.veo

        .locked              (vout_locked),
        .overflow            (vout_overflow),
        .underflow           (vout_underflow)
    );

    // ========================================================================
    // 5. LCD pins : one register stage in the IOBs (all signals delayed equally)
    //    Use the Video Out syncs (not the VTC syncs): they are aligned with vid_data.
    //    Keep every VTC polarity Active High; the panel polarity is applied here.
    //    vid_data order (Xilinx RGB): [23:16] R, [15:8] B, [7:0] G
    // ========================================================================
    (* IOB = "TRUE" *) reg [7:0] r_q, g_q, b_q;
    (* IOB = "TRUE" *) reg       de_q, hs_q, vs_q;

    always @(posedge pclk) begin
        r_q  <= vid_data[23:16];
        b_q  <= vid_data[15:8];
        g_q  <= vid_data[7:0];
        de_q <= vid_active;
        hs_q <= HS_ACTIVE_LOW ? ~vid_hsync : vid_hsync;
        vs_q <= VS_ACTIVE_LOW ? ~vid_vsync : vid_vsync;
    end

    assign lcd_r     = r_q;
    assign lcd_g     = g_q;
    assign lcd_b     = b_q;
    assign lcd_de    = de_q;
    assign lcd_hsync = hs_q;
    assign lcd_vsync = vs_q;

    // ========================================================================
    // 6. DCLK : data changes on the pclk rising edge.
    //    DCLK_INVERT = 1 puts the DCLK rising edge in the middle of each pixel.
    // ========================================================================
    generate
        if (USE_ODDR) begin : g_oddr
            ODDR #(
                .DDR_CLK_EDGE ("SAME_EDGE"),
                .INIT         (1'b0),
                .SRTYPE       ("SYNC")
            ) u_oddr_dclk (
                .Q  (lcd_dclk),
                .C  (pclk),
                .CE (1'b1),
                .D1 (DCLK_INVERT ? 1'b0 : 1'b1),
                .D2 (DCLK_INVERT ? 1'b1 : 1'b0),
                .R  (1'b0),
                .S  (1'b0)
            );
        end else begin : g_sim_dclk
            assign lcd_dclk = DCLK_INVERT ? ~pclk : pclk;
        end
    endgenerate

endmodule
