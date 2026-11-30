`timescale 1ns / 1ps
// ============================================================================
// Phase 3 : Ping-pong transpose buffer (corner turn)
//
//   row IFFT (Phase 2)  --AXI4-Stream-->  [ bank 0 | bank 1 ]  --AXI4-Stream-->  column IFFT (Phase 4)
//
//   Write side : row order    addr = {bank, row, col}, col is the fast index
//   Read side  : column order addr = {bank, row, col}, row is the fast index
//                -> reading with the counters swapped performs the transpose
//
//   Two banks of 128 x 128 x 32 bits (one inferred simple dual-port block RAM,
//   32768 x 32, bank = address MSB).
//   full[b] = 1 : bank b holds a complete frame that has not been read yet.
//     - the writer fills bank wr_bank only while it is not full (s_tready = !full[wr_bank])
//     - the reader drains bank rd_bank only while it is full
//     -> writing frame n+1 and reading frame n happen at the same time in different banks
//
//   Read latency of the RAM is 1 clock. When the downstream stalls (m_tready = 0),
//   the address of the sample held in stage 1 is issued again, so the RAM output
//   does not change and no sample is lost or duplicated (same scheme as Phase 1).
// ============================================================================
module phase3_pingpong #(
    parameter N_BITS = 7,                 // 128 = 2^7
    parameter DATA_W = 32                 // {IM[31:16], RE[15:0]}
)(
    input  wire              clk,         // 100 MHz
    input  wire              rst_n,       // active-low, synchronous

    // ---------------- from row IFFT (Phase 2) ----------------
    input  wire [DATA_W-1:0] s_tdata,     // <- phase2_ifft_row.ifft1_data
    input  wire              s_tvalid,    // <- phase2_ifft_row.ifft1_valid
    output wire              s_tready,    // -> phase2_ifft_row.pong_ready
    input  wire              s_tlast,     // <- phase2_ifft_row.ifft1_last (checked only)

    // ---------------- to column IFFT (Phase 4) ----------------
    output reg  [DATA_W-1:0] m_tdata,     // -> column IFFT data input
    output reg               m_tvalid,
    input  wire              m_tready,
    output reg               m_tlast,     // last sample of a column (128th)
    output reg               m_tuser,     // first sample of a frame (start of frame)

    // ---------------- status ----------------
    output wire [1:0]        bank_full,   // which banks hold a complete frame
    output wire              wr_frame_done, // 1-clock pulse: a frame has been written
    output wire              rd_frame_done, // 1-clock pulse: a frame has been read out
    output reg               tlast_err    // sticky: input TLAST not on the 128th sample
);

    localparam N    = 1 << N_BITS;        // 128
    localparam LAST = N - 1;              // 127
    localparam AW   = 2 * N_BITS + 1;     // 15 address bits: {bank, row, col}

    // ========================================================================
    // 1. RAM : 2 banks x 16384 words (inferred block RAM, 1-clock read latency)
    // ========================================================================
    (* ram_style = "block" *) reg [DATA_W-1:0] mem [0:(1 << AW) - 1];

    integer i;
    initial begin
        for (i = 0; i < (1 << AW); i = i + 1) mem[i] = {DATA_W{1'b0}};
    end

    reg [1:0] full;                       // full[b]: bank b holds an unread frame
    assign bank_full = full;

    // ========================================================================
    // 2. Write side (row order)
    // ========================================================================
    reg              wr_bank;
    reg [N_BITS-1:0] wr_row, wr_col;      // col = fast index

    assign s_tready = !full[wr_bank];
    wire   wr_beat  = s_tvalid && s_tready;
    wire   wr_last  = (wr_row == LAST) && (wr_col == LAST);
    assign wr_frame_done = wr_beat && wr_last;

    always @(posedge clk) begin
        if (wr_beat) mem[{wr_bank, wr_row, wr_col}] <= s_tdata;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_bank   <= 1'b0;
            wr_row    <= 0;
            wr_col    <= 0;
            tlast_err <= 1'b0;
        end else if (wr_beat) begin
            if (s_tlast != (wr_col == LAST)) tlast_err <= 1'b1;
            if (wr_col == LAST) begin
                wr_col <= 0;
                if (wr_row == LAST) begin
                    wr_row  <= 0;
                    wr_bank <= ~wr_bank;          // next frame goes to the other bank
                end else begin
                    wr_row  <= wr_row + 1'b1;
                end
            end else begin
                wr_col <= wr_col + 1'b1;
            end
        end
    end

    // ========================================================================
    // 3. Read side (column order)
    //    [read counters] -> [stage 1 : sample being read from RAM] -> [output register]
    // ========================================================================
    reg              rd_bank;
    reg [N_BITS-1:0] rd_row, rd_col;      // row = fast index -> transpose
    reg              rd_issued_all;       // all 16384 addresses of this frame issued

    reg              v1;                  // stage 1 valid
    reg              b1;                  // stage 1 bank
    reg [N_BITS-1:0] r1, c1;              // stage 1 address
    reg              sof1, eol1, eof1;    // stage 1 flags: first / end of column / end of frame
    reg [DATA_W-1:0] rd_data;             // RAM output = data of stage 1
    reg              m_eof;               // output register holds the last sample of the frame

    wire out_ce    = !m_tvalid || m_tready;          // output register can take a new value
    wire can_issue = full[rd_bank] && !rd_issued_all;
    wire adv1      = can_issue && (out_ce || !v1);   // stage 1 can take a new address

    // Advance: next address. Stall: re-issue the stage 1 address so rd_data holds.
    wire [AW-1:0] rd_addr = adv1 ? {rd_bank, rd_row, rd_col} : {b1, r1, c1};

    always @(posedge clk) begin
        rd_data <= mem[rd_addr];
    end

    wire rd_last_issue = (rd_row == LAST) && (rd_col == LAST);
    assign rd_frame_done = m_tvalid && m_tready && m_eof;

    always @(posedge clk) begin
        if (!rst_n) begin
            rd_bank       <= 1'b0;
            rd_row        <= 0;
            rd_col        <= 0;
            rd_issued_all <= 1'b0;
            v1   <= 1'b0; b1   <= 1'b0; r1   <= 0; c1 <= 0;
            sof1 <= 1'b0; eol1 <= 1'b0; eof1 <= 1'b0;
            m_tdata  <= {DATA_W{1'b0}};
            m_tvalid <= 1'b0;
            m_tlast  <= 1'b0;
            m_tuser  <= 1'b0;
            m_eof    <= 1'b0;
        end else begin
            // ---- output register ----
            if (out_ce) begin
                m_tvalid <= v1;
                m_tdata  <= rd_data;
                m_tlast  <= v1 && eol1;
                m_tuser  <= v1 && sof1;
                m_eof    <= v1 && eof1;
            end

            // ---- stage 1 + read counters ----
            if (adv1) begin
                v1   <= 1'b1;
                b1   <= rd_bank;
                r1   <= rd_row;
                c1   <= rd_col;
                sof1 <= (rd_row == 0) && (rd_col == 0);
                eol1 <= (rd_row == LAST);
                eof1 <= rd_last_issue;
                if (rd_row == LAST) begin
                    rd_row <= 0;
                    rd_col <= rd_col + 1'b1;      // wraps 127 -> 0
                end else begin
                    rd_row <= rd_row + 1'b1;
                end
                if (rd_last_issue) rd_issued_all <= 1'b1;
            end else if (out_ce) begin
                v1 <= 1'b0;                       // nothing new -> stage 1 empties
            end

            // ---- frame fully sent: move to the other bank ----
            if (rd_frame_done) begin
                rd_bank       <= ~rd_bank;
                rd_issued_all <= 1'b0;
            end
        end
    end

    // ========================================================================
    // 4. Bank status (writer sets, reader clears; always different banks)
    // ========================================================================
    always @(posedge clk) begin
        if (!rst_n) begin
            full <= 2'b00;
        end else begin
            if (wr_frame_done) full[wr_bank] <= 1'b1;
            if (rd_frame_done) full[rd_bank] <= 1'b0;
        end
    end

endmodule
