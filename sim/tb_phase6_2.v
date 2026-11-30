`timescale 1ns / 1ps
// ============================================================================
// Testbench : phase6_display  (version 2, with diagnostics)
//
//   The frame buffer is preloaded with frame_init.hex, so no Phase 1-5 is needed.
//
//   Diagnostics printed early (independent of Video Out lock):
//     [D1] frame buffer content right after start (is the image loaded?)
//     [D2] first frame sent by the generator on the AXI4-Stream (pixels, EOLs, nonzero)
//     [D3] timing measured directly at the VTC outputs (H active, H period, V active, frame)
//     [D4] every change of vout_locked, first underflow / overflow events
//
//   Main check (after a stable lock):
//     one complete frame on the LCD pins (DE = 1): 480 lines x 800 pixels,
//     H period = H_TOTAL, frame period = H_TOTAL * V_TOTAL, R = G = B,
//     every pixel = expected screen (image in x 336..463, y 176..303, black outside).
//     If the lock is lost during the capture, the capture restarts.
//   Output : lcd_frame.txt (800 x 480, row-major) for view_lcd_frame.py
//   Run    : Run Behavioral Simulation, then "Run All" (F3).
// ============================================================================
module tb_phase6;

    // ---------------- Settings (must match the VTC settings) ----------------
    localparam H_ACTIVE   = 800;
    localparam V_ACTIVE   = 480;
    localparam H_TOTAL    = 1056;
    localparam V_TOTAL    = 525;
    localparam X0         = 336;
    localparam Y0         = 176;
    localparam INIT_FILE  = "D:/MRIproject/frame_init.hex";
    localparam OUT_FILE   = "D:/MRIproject/lcd_frame.txt";
    localparam TIMEOUT_NS = 250000000;          // 250 ms

    // ---------------- Clocks / resets ----------------
    reg clk  = 1'b0;
    reg pclk = 1'b0;
    always #5  clk  = ~clk;                     // 100 MHz
    always #15 pclk = ~pclk;                    // 33.333 MHz

    reg rst_n      = 1'b0;
    reg pclk_rst_n = 1'b0;
    initial begin
        repeat (20) @(posedge clk);
        rst_n <= 1'b1;
    end
    initial begin
        repeat (10) @(posedge pclk);
        pclk_rst_n <= 1'b1;
    end

    // ---------------- DUT ----------------
    wire       lcd_dclk, lcd_de, lcd_hsync, lcd_vsync;
    wire [7:0] lcd_r, lcd_g, lcd_b;
    wire       vout_locked, vout_underflow, vout_overflow;

    phase6_display #(
        .COL_MAJOR   (1),
        .INIT_FILE   (INIT_FILE),
        .USE_ODDR    (0),
        .DCLK_INVERT (0)
    ) u_dut (
        .clk            (clk),
        .rst_n          (rst_n),
        .pclk           (pclk),
        .pclk_rst_n     (pclk_rst_n),
        .s_tdata        (8'd0),
        .s_tvalid       (1'b0),
        .s_tuser        (1'b0),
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

    // ---------------- Expected image ----------------
    reg [7:0] init_mem [0:16383];
    initial $readmemh(INIT_FILE, init_mem);

    function [7:0] expected_pixel;
        input integer x;
        input integer y;
        begin
            if (x >= X0 && x < X0 + 128 && y >= Y0 && y < Y0 + 128)
                expected_pixel = init_mem[(y - Y0) * 128 + (x - X0)];
            else
                expected_pixel = 8'd0;
        end
    endfunction

    // ========================================================================
    // [D1] Frame buffer content at start
    // ========================================================================
    integer k, nz_dut, nz_ref;
    initial begin
        #1;
        nz_dut = 0;
        nz_ref = 0;
        for (k = 0; k < 16384; k = k + 1) begin
            if (u_dut.u_fb.mem[k] != 8'd0) nz_dut = nz_dut + 1;
            if (init_mem[k]       != 8'd0) nz_ref = nz_ref + 1;
        end
        $display("[D1] frame buffer : %0d / 16384 nonzero (file: %0d), mem[8256] = %0d (file: %0d)",
                 nz_dut, nz_ref, u_dut.u_fb.mem[8256], init_mem[8256]);
        if (nz_dut == 0)
            $display("     -> frame buffer is EMPTY: INIT_FILE was not loaded into the DUT");
    end

    // ========================================================================
    // [D2] First complete frame on the generator AXI4-Stream (100 MHz side)
    // ========================================================================
    wire g_beat = u_dut.v_tvalid && u_dut.v_tready;
    integer g_frames = 0, g_beats = 0, g_eol = 0, g_nz = 0;
    reg     g_done = 1'b0;

    always @(posedge clk) begin
        if (rst_n && g_beat) begin
            if (u_dut.v_tuser) begin
                if (g_frames == 1 && !g_done) begin
                    $display("[D2] generator frame : %0d beats (384000), %0d EOL (480), %0d nonzero (%0d)",
                             g_beats, g_eol, g_nz, nz_ref);
                    g_done = 1'b1;
                end
                g_frames = g_frames + 1;
                g_beats  = 0;
                g_eol    = 0;
                g_nz     = 0;
            end
            g_beats = g_beats + 1;
            if (u_dut.v_tlast)               g_eol = g_eol + 1;
            if (u_dut.v_tdata[23:16] != 0)   g_nz  = g_nz + 1;
        end
    end

    // ========================================================================
    // [D3] Timing measured at the VTC outputs (pixel clock side)
    // ========================================================================
    wire    vt_act = u_dut.vtc_active;
    reg     va_d = 1'b0;
    integer vt_cnt = 0, va_run = 0, va_idle = 0, va_last_rise = 0;
    integer vt_hact = -1, vt_hper = -1, vt_lines = 0, vt_vact = -1;
    integer vt_frames = 0, vt_fstart = 0, vt_fper = -1;
    reg     vt_done = 1'b0;

    always @(posedge pclk) begin
        vt_cnt = vt_cnt + 1;
        if (vt_act && !va_d) begin
            if (va_idle > 2 * H_TOTAL) begin                    // first active line of a frame
                if (vt_frames >= 1) begin
                    vt_vact = vt_lines;
                    vt_fper = vt_cnt - vt_fstart;
                end
                vt_frames = vt_frames + 1;
                vt_fstart = vt_cnt;
                vt_lines  = 0;
            end else if (va_last_rise != 0) begin
                vt_hper = vt_cnt - va_last_rise;
            end
            va_last_rise = vt_cnt;
            va_run = 0;
        end
        if (vt_act) begin
            va_run  = va_run + 1;
            va_idle = 0;
        end else begin
            if (va_d) begin
                vt_hact  = va_run;
                vt_lines = vt_lines + 1;
            end
            va_idle = va_idle + 1;
        end
        if (vt_frames == 3 && !vt_done) begin
            $display("[D3] VTC timing : H active %0d (%0d), H period %0d (%0d), V active %0d (%0d), frame %0d pclk (%0d)",
                     vt_hact, H_ACTIVE, vt_hper, H_TOTAL, vt_vact, V_ACTIVE, vt_fper, H_TOTAL * V_TOTAL);
            if (vt_hact != H_ACTIVE || vt_hper != H_TOTAL || vt_vact != V_ACTIVE || vt_fper != H_TOTAL * V_TOTAL)
                $display("     -> VTC settings do not match 800x480 / 1056x525: re-customize v_tc_0 (Video Mode = Custom)");
            vt_done = 1'b1;
        end
        va_d = vt_act;
    end

    // ========================================================================
    // [D4] Lock changes, underflow / overflow events
    // ========================================================================
    reg     lk_d = 1'b0, uf_d = 1'b0, of_d = 1'b0;
    integer lk_changes = 0, n_uf = 0, n_of = 0;

    always @(posedge pclk) begin
        if (vout_locked !== lk_d) begin
            lk_changes = lk_changes + 1;
            if (lk_changes <= 10) $display("[D4] locked -> %b at %0d us", vout_locked, $time / 1000);
        end
        if (vout_underflow && !uf_d) begin
            n_uf = n_uf + 1;
            if (n_uf <= 5) $display("[D4] underflow at %0d us", $time / 1000);
        end
        if (vout_overflow && !of_d) begin
            n_of = n_of + 1;
            if (n_of <= 5) $display("[D4] overflow at %0d us", $time / 1000);
        end
        lk_d = vout_locked;
        uf_d = vout_underflow;
        of_d = vout_overflow;
    end

    // ========================================================================
    // Main check : one complete frame on the LCD pins after a stable lock
    // ========================================================================
    integer fd;
    reg     de_d        = 1'b0;
    integer pcnt        = 0;
    integer idle        = 0;    // pixel clocks with DE = 0, counted only after the lock
    integer state       = 0;    // 0 wait lock, 1 wait frame start, 2 capture, 3 measure frame, 4 done
    integer x = 0, y = 0;
    integer n_mis = 0, n_rgb = 0, n_line = 0, n_hper = 0, n_restart = 0;
    integer last_rise = 0, hper = 0;
    integer frame_start = 0, frame_len = 0, lock_time = 0;
    reg     new_frame, de_rise, de_fall;
    reg [7:0] exp_v;

    always @(posedge pclk) begin
        pcnt      = pcnt + 1;
        de_rise   = lcd_de && !de_d;
        de_fall   = !lcd_de && de_d;
        new_frame = de_rise && (idle > H_TOTAL);

        // lock lost before the check is finished -> start again
        if (state >= 1 && state <= 3 && !vout_locked) begin
            n_restart = n_restart + 1;
            $display("lock lost at %0d us (state %0d, line %0d) -> capture restarts", $time / 1000, state, y);
            state = 0;
        end

        // horizontal period inside the captured frame
        if (de_rise) begin
            if (state == 2 && !new_frame) begin
                hper = pcnt - last_rise;
                if (hper != H_TOTAL) begin
                    n_hper = n_hper + 1;
                    if (n_hper <= 5) $display("H period %0d at line %0d (expected %0d)", hper, y, H_TOTAL);
                end
            end
            last_rise = pcnt;
        end

        case (state)
            0: if (vout_locked) begin
                   state     = 1;
                   idle      = 0;
                   lock_time = $time / 1000;
               end
            1: if (new_frame) begin
                   state = 2; x = 0; y = 0; frame_start = pcnt;
                   n_mis = 0; n_rgb = 0; n_line = 0; n_hper = 0;
                   if (fd != 0) $fclose(fd);
                   fd = $fopen(OUT_FILE, "w");
                   $display("capture starts at %0d us", $time / 1000);
               end
            3: if (new_frame) begin
                   frame_len = pcnt - frame_start;
                   state = 4;
               end
        endcase

        if (state == 2) begin
            if (lcd_de) begin
                exp_v = expected_pixel(x, y);
                if (lcd_r !== exp_v) begin
                    n_mis = n_mis + 1;
                    if (n_mis <= 10)
                        $display("PIXEL MISMATCH x %0d y %0d : got %0d exp %0d", x, y, lcd_r, exp_v);
                end
                if (lcd_r !== lcd_g || lcd_r !== lcd_b) n_rgb = n_rgb + 1;
                if (fd != 0) $fwrite(fd, "%02h\n", lcd_r);
                x = x + 1;
            end else if (de_fall) begin
                if (x != H_ACTIVE) begin
                    n_line = n_line + 1;
                    if (n_line <= 5) $display("line %0d has %0d DE pixels", y, x);
                end
                x = 0;
                y = y + 1;
                if (y == V_ACTIVE) state = 3;
            end
        end

        if (state == 4) begin
            $display("==========================================================");
            $display(" first lock / restarts : %0d us / %0d", lock_time, n_restart);
            $display(" lock changes          : %0d,  underflow %0d,  overflow %0d", lk_changes, n_uf, n_of);
            $display(" active lines          : %0d / %0d", y, V_ACTIVE);
            $display(" lines != 800 pixels   : %0d", n_line);
            $display(" wrong H periods       : %0d  (H total %0d)", n_hper, H_TOTAL);
            $display(" frame length          : %0d pclk  (expected %0d)", frame_len, H_TOTAL * V_TOTAL);
            $display(" pixel mismatches      : %0d / %0d", n_mis, H_ACTIVE * V_ACTIVE);
            $display(" R/G/B not equal       : %0d", n_rgb);
            $display(" dump                  : %s", OUT_FILE);
            if (y == V_ACTIVE && n_line == 0 && n_hper == 0 && frame_len == H_TOTAL * V_TOTAL &&
                n_mis == 0 && n_rgb == 0)
                $display(" RESULT PHASE 6        : PASS  (LCD timing and image OK)");
            else
                $display(" RESULT PHASE 6        : FAIL");
            $display("==========================================================");
            if (fd != 0) $fclose(fd);
            $finish;
        end

        if (state >= 1) begin
            if (lcd_de) idle = 0; else idle = idle + 1;
        end
        de_d = lcd_de;
    end

    initial fd = 0;

    // ---------------- Timeout ----------------
    initial begin
        #(TIMEOUT_NS);
        $display("TIMEOUT at %0d ms : state %0d, locked %b, line %0d, lock changes %0d, restarts %0d",
                 TIMEOUT_NS / 1000000, state, vout_locked, y, lk_changes, n_restart);
        $finish;
    end

endmodule
