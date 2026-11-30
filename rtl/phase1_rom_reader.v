`timescale 1ns / 1ps
// ============================================================================
// Phase 1 : k-space ROM + ROM 리더
//
//   [blk_mem_gen_0 : .coe 탑재 ROM, 32 x 16384, Read Latency 1]
//        |  rom_addr / rom_dout (모듈 내부 연결)
//   [리더 : 주소 생성 + backpressure + 체커보드 부호(fftshift)]
//        |  AXI4-Stream (m_tdata / m_tvalid / m_tready)
//        v
//   Phase 2 (phase2_ifft_row) 의 kspace_data / data_valid / rom_ready
//
//   - ROM 주소 0 -> 16383 (행 우선, {row, col}) 순서로 읽어 16384개를 내보냄
//   - 하류(FFT IP)가 m_tready = 0이면 멈추고, 멈춘 동안 같은 주소를 다시 읽어 데이터 유지
//   - (row[0] ^ col[0]) = 1 위치에서 I, Q 부호 반전 -> (-1)^(r+c) : k=0이 (64,64)인
//     중앙 정렬 k-space를 FFT IP 규약(0번 = k0)에 맞춤
//   - AUTO_START = 1 : 리셋이 풀리면 자동으로 한 번 시작 (보드용)
//     AUTO_START = 0 : start 입력에 1클록 펄스를 줘야 시작
// ============================================================================
module phase1_rom_reader #(
    parameter N_BITS       = 7,      // 128 = 2^7
    parameter REPEAT       = 0,      // 1 : 프레임을 계속 반복해서 내보냄
    parameter CHECKER_SIGN = 1,      // 1 : (-1)^(r+c) 부호 적용
    parameter AUTO_START   = 1       // 1 : 리셋 해제 후 자동 시작
)(
    input  wire        clk,          // 100 MHz
    input  wire        rst_n,        // Active-Low (동기 처리)
    input  wire        start,        // AUTO_START = 0일 때 사용

    // ---------------- Phase 2로 가는 AXI4-Stream ----------------
    output reg  [31:0] m_tdata,      // {Q[31:16], I[15:0]} -> phase2_ifft_row.kspace_data
    output reg         m_tvalid,     //                     -> phase2_ifft_row.data_valid
    input  wire        m_tready,     //                     <- phase2_ifft_row.rom_ready
    output reg         m_tlast,      // 각 행의 마지막 (디버그용, Phase 2는 자체 TLAST 사용)

    output reg         busy,
    output reg         frame_done    // 마지막 데이터가 넘어간 클록에 1클록 펄스
);

    localparam N    = 1 << N_BITS;   // 128
    localparam LAST = N - 1;         // 127

    // ========================================================================
    // 1. k-space ROM (앞 단계에서 만든 .coe 탑재 Block Memory)
    //    IP 이름이 다르면 아래 모듈 이름만 바꿀 것 (예: kspace_rom)
    // ========================================================================
    wire [2*N_BITS-1:0] rom_addr;    // {row, col}
    wire [31:0]         rom_dout;    // rom_addr 인가 1클록 뒤 유효

    blk_mem_gen_0 u_rom (
        .clka  (clk),
        .addra (rom_addr),
        .douta (rom_dout)
    );

    // ========================================================================
    // 2. 시작 신호 (AUTO_START면 리셋 해제 후 한 번 자동 발생)
    // ========================================================================
    reg auto_done;
    always @(posedge clk) begin
        if (!rst_n) auto_done <= 1'b0;
        else        auto_done <= 1'b1;
    end
    wire start_req = AUTO_START ? (rst_n && !auto_done) : start;

    // ========================================================================
    // 3. 파이프라인 레지스터
    //    [좌표 카운터] -> [stage1 : ROM이 읽고 있는 데이터의 좌표] -> [출력 레지스터]
    // ========================================================================
    reg [N_BITS-1:0] row_cnt, col_cnt;   // 다음에 읽을 좌표
    reg              issuing;            // 아직 읽을 데이터가 남아 있음

    reg              v1;                 // stage1 유효
    reg [N_BITS-1:0] r1, c1;             // stage1 좌표 (= 지금 rom_dout의 좌표)

    reg              m_tdata_is_last;    // 출력 레지스터의 데이터가 프레임의 마지막인가

    // ---------------- 핸드셰이크 ----------------
    wire out_ce = !m_tvalid || m_tready;          // 출력 레지스터가 새 값을 받을 수 있음
    wire adv1   = issuing && (out_ce || !v1);     // stage1이 새 좌표를 받을 수 있음

    // 진행할 때는 카운터 주소, 멈출 때는 stage1 주소를 다시 읽어 rom_dout 유지
    assign rom_addr = adv1 ? {row_cnt, col_cnt} : {r1, c1};

    // ========================================================================
    // 4. 체커보드 부호 반전 (2의 보수, -32768은 +32767로 포화)
    // ========================================================================
    function [15:0] neg16;
        input [15:0] x;
        begin
            neg16 = (x == 16'h8000) ? 16'h7FFF : (~x + 16'd1);
        end
    endfunction

    wire        flip  = CHECKER_SIGN && (r1[0] ^ c1[0]);
    wire [15:0] i_in  = rom_dout[15:0];
    wire [15:0] q_in  = rom_dout[31:16];
    wire [31:0] data1 = flip ? {neg16(q_in), neg16(i_in)} : rom_dout;

    wire last_issue = (row_cnt == LAST) && (col_cnt == LAST);

    // ========================================================================
    // 5. 제어 로직
    // ========================================================================
    always @(posedge clk) begin
        if (!rst_n) begin
            row_cnt <= 0; col_cnt <= 0;
            issuing <= 1'b0;
            v1 <= 1'b0; r1 <= 0; c1 <= 0;
            m_tdata <= 32'd0; m_tvalid <= 1'b0; m_tlast <= 1'b0;
            m_tdata_is_last <= 1'b0;
            busy <= 1'b0; frame_done <= 1'b0;
        end else begin
            frame_done <= 1'b0;

            // ---- 시작 (대기 중일 때만) ----
            if (start_req && !issuing && !busy) begin
                issuing <= 1'b1;
                busy    <= 1'b1;
                row_cnt <= 0;
                col_cnt <= 0;
            end

            // ---- 출력 레지스터 ----
            if (out_ce) begin
                m_tvalid        <= v1;
                m_tdata         <= data1;
                m_tlast         <= v1 && (c1 == LAST);
                m_tdata_is_last <= v1 && (r1 == LAST) && (c1 == LAST);
            end

            // ---- 마지막 데이터가 Phase 2로 넘어가는 클록 ----
            if (m_tvalid && m_tready && m_tdata_is_last) begin
                frame_done <= 1'b1;
                if (!REPEAT) busy <= 1'b0;
            end

            // ---- stage1 + 좌표 카운터 ----
            if (adv1) begin
                v1 <= 1'b1;
                r1 <= row_cnt;
                c1 <= col_cnt;
                if (col_cnt == LAST) begin
                    col_cnt <= 0;
                    row_cnt <= row_cnt + 1'b1;          // 127 -> 0 자동 래핑
                end else begin
                    col_cnt <= col_cnt + 1'b1;
                end
                if (last_issue && !REPEAT) issuing <= 1'b0;
            end else if (out_ce) begin
                v1 <= 1'b0;                             // 더 읽을 데이터 없음 -> stage1 비움
            end
        end
    end

endmodule


// ============================================================================
// Phase 1 + Phase 2 연결 (ROM -> 리더 -> 행 IFFT)
//   출력은 Phase 3 (Ping-Pong BRAM)으로 연결
// ============================================================================
module phase12_top (
    input  wire        clk,            // 100 MHz
    input  wire        rst_n,

    // ---------------- 행 IFFT 결과 -> Phase 3 ----------------
    output wire [31:0] ifft1_data,     // {IM[31:16], RE[15:0]}
    output wire        ifft1_valid,
    output wire        ifft1_last,     // 행(128개)의 마지막
    input  wire        pong_ready,     // Phase 3가 받을 준비가 됨 (아직 없으면 1'b1)

    // ---------------- 상태 (LED 연결용) ----------------
    output wire        p1_busy,
    output wire        p1_done,
    output wire        ovflo_flag,
    output wire        tlast_err_flag
);

    wire [31:0] k_tdata;
    wire        k_tvalid, k_tready;

    phase1_rom_reader #(
        .REPEAT       (0),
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

    phase2_ifft_row u_phase2 (
        .clk            (clk),
        .rst_n          (rst_n),
        .kspace_data    (k_tdata),
        .data_valid     (k_tvalid),
        .rom_ready      (k_tready),
        .ifft1_data     (ifft1_data),
        .ifft1_valid    (ifft1_valid),
        .ifft1_last     (ifft1_last),
        .pong_ready     (pong_ready),
        .ovflo_flag     (ovflo_flag),
        .tlast_err_flag (tlast_err_flag)
    );

endmodule
