// Heap memory system: the heap RAM, and optionally three cache levels and a
// stride predictor in front of it.
//
// The processor and the collector see one word-wide port. A read's data is
// in `rdata` the cycle after the request is accepted. While `stall` is high
// the request has not been accepted and must be held; the top level freezes
// the core and the collector for that cycle.
//
// CACHE = 0  the heap answers every request in one cycle and never stalls.
//            This is the ideal memory the design started with.
// CACHE = 1  the heap RAM takes MEM_LAT cycles per line, and L1, L2 and L3
//            sit in front of it. An L1 hit still takes one cycle, so the
//            core's timing is unchanged whenever the data is in L1.
module cons64_memsys #(
    parameter AW         = 12,
    parameter PCW        = 14,
    parameter CACHE      = 1,
    parameter PREFETCH   = 1,
    parameter LINE_WORDS = 8,    // words per cache line: 2, 4, 8 or 16
    parameter L1_SETS    = 4,
    parameter L1_WAYS    = 2,
    parameter L2_SETS    = 16,
    parameter L2_WAYS    = 2,
    parameter L2_LAT     = 2,
    parameter L3_SETS    = 64,
    parameter L3_WAYS    = 2,
    parameter L3_LAT     = 6,
    parameter MEM_LAT    = 30,   // cycles for the heap RAM to move one line
    parameter PF_DIST    = 2
) (
    input  wire           clk,
    input  wire           rst,
    input  wire           re,
    input  wire           we,
    input  wire [AW-1:0]  addr,
    input  wire [63:0]    wdata,
    output reg  [63:0]    rdata,
    output wire           stall,
    // what is asking, for the stride predictor
    input  wire           is_gc,
    input  wire [PCW-1:0] pc,
    // counters, all zero when CACHE = 0
    output wire [31:0]    l1_acc,
    output wire [31:0]    l1_miss,
    output wire [31:0]    l2_acc,
    output wire [31:0]    l2_miss,
    output wire [31:0]    l3_acc,
    output wire [31:0]    l3_miss,
    output wire [31:0]    pf_issued,
    output wire [31:0]    pf_used
);
    reg [63:0] mem [0:(1<<AW)-1];

    generate
    if (CACHE == 0) begin : g_ideal
        always @(posedge clk) begin
            if (we) mem[addr] <= wdata;
            if (re) rdata <= mem[addr];
        end
        assign stall     = 1'b0;
        assign l1_acc    = 32'd0;
        assign l1_miss   = 32'd0;
        assign l2_acc    = 32'd0;
        assign l2_miss   = 32'd0;
        assign l3_acc    = 32'd0;
        assign l3_miss   = 32'd0;
        assign pf_issued = 32'd0;
        assign pf_used   = 32'd0;

        wire unused = &{1'b0, rst, is_gc, pc};
    end else begin : g_cache
        localparam OW   = $clog2(LINE_WORDS);
        localparam LAW  = AW - OW;
        localparam LB   = LINE_WORDS * 64;
        // A cache cannot have more sets than half the lines in the heap.
        localparam MAXS = 1 << (LAW - 1);
        localparam L1S  = (L1_SETS > MAXS) ? MAXS : L1_SETS;
        localparam L2S  = (L2_SETS > MAXS) ? MAXS : L2_SETS;
        localparam L3S  = (L3_SETS > MAXS) ? MAXS : L3_SETS;

        wire            req   = re | we;
        wire [LAW-1:0]  laddr = addr[AW-1:OW];
        wire [OW-1:0]   off   = addr[OW-1:0];

        wire            l1_ack;
        wire [LB-1:0]   l1_rline;
        wire [LINE_WORDS-1:0] wmask = {{(LINE_WORDS-1){1'b0}}, 1'b1} << off;

        wire            pf_valid, pf_take;
        wire [AW-1:0]   pf_addr;

        wire            a_req, a_we, a_ack;      // L1 to L2
        wire [LAW-1:0]  a_laddr;
        wire [LB-1:0]   a_wline, a_rline;
        wire            b_req, b_we, b_ack;      // L2 to L3
        wire [LAW-1:0]  b_laddr;
        wire [LB-1:0]   b_wline, b_rline;
        wire            m_req, m_we;             // L3 to the heap RAM
        wire [LAW-1:0]  m_laddr;
        wire [LB-1:0]   m_wline, m_rline;

        wire [31:0]     nc0, nc1, nc2, nc3;
        wire            np2, np3;

        reg             m_busy;
        reg  [31:0]     m_cnt;
        wire            m_ack = m_busy && (m_cnt == 32'd0);

        assign stall = req && !l1_ack;

        always @(posedge clk)
            if (re && l1_ack) rdata <= l1_rline[{off, 6'd0} +: 64];

        cons64_cache #(.LAW(LAW), .LW(LINE_WORDS), .SETS(L1S), .WAYS(L1_WAYS),
                       .LATENCY(0)) l1 (
            .clk(clk), .rst(rst),
            .u_req(req), .u_we(we), .u_laddr(laddr),
            .u_wmask(wmask), .u_wline({LINE_WORDS{wdata}}),
            .u_ack(l1_ack), .u_rline(l1_rline),
            .p_req(pf_valid && (PREFETCH != 0)), .p_laddr(pf_addr[AW-1:OW]),
            .p_ack(pf_take),
            .d_req(a_req), .d_we(a_we), .d_laddr(a_laddr), .d_wline(a_wline),
            .d_ack(a_ack), .d_rline(a_rline),
            .st_acc(l1_acc), .st_miss(l1_miss),
            .st_pf(pf_issued), .st_pf_used(pf_used)
        );

        cons64_cache #(.LAW(LAW), .LW(LINE_WORDS), .SETS(L2S), .WAYS(L2_WAYS),
                       .LATENCY(L2_LAT)) l2 (
            .clk(clk), .rst(rst),
            .u_req(a_req), .u_we(a_we), .u_laddr(a_laddr),
            .u_wmask({LINE_WORDS{1'b1}}), .u_wline(a_wline),
            .u_ack(a_ack), .u_rline(a_rline),
            .p_req(1'b0), .p_laddr({LAW{1'b0}}), .p_ack(np2),
            .d_req(b_req), .d_we(b_we), .d_laddr(b_laddr), .d_wline(b_wline),
            .d_ack(b_ack), .d_rline(b_rline),
            .st_acc(l2_acc), .st_miss(l2_miss), .st_pf(nc0), .st_pf_used(nc1)
        );

        cons64_cache #(.LAW(LAW), .LW(LINE_WORDS), .SETS(L3S), .WAYS(L3_WAYS),
                       .LATENCY(L3_LAT)) l3 (
            .clk(clk), .rst(rst),
            .u_req(b_req), .u_we(b_we), .u_laddr(b_laddr),
            .u_wmask({LINE_WORDS{1'b1}}), .u_wline(b_wline),
            .u_ack(b_ack), .u_rline(b_rline),
            .p_req(1'b0), .p_laddr({LAW{1'b0}}), .p_ack(np3),
            .d_req(m_req), .d_we(m_we), .d_laddr(m_laddr), .d_wline(m_wline),
            .d_ack(m_ack), .d_rline(m_rline),
            .st_acc(l3_acc), .st_miss(l3_miss), .st_pf(nc2), .st_pf_used(nc3)
        );

        // The heap RAM itself: MEM_LAT cycles to read or write one line.
        genvar g;
        for (g = 0; g < LINE_WORDS; g = g + 1) begin : word
            localparam [OW-1:0] O = g;
            assign m_rline[g*64 +: 64] = mem[{m_laddr, O}];
            always @(posedge clk)
                if (m_ack && m_we) mem[{m_laddr, O}] <= m_wline[g*64 +: 64];
        end
        always @(posedge clk) begin
            if (rst) begin
                m_busy <= 1'b0;
                m_cnt  <= 32'd0;
            end else if (!m_busy) begin
                if (m_req) begin
                    m_busy <= 1'b1;
                    m_cnt  <= MEM_LAT - 1;
                end
            end else if (m_cnt == 32'd0) begin
                m_busy <= 1'b0;
            end else begin
                m_cnt <= m_cnt - 1'b1;
            end
        end

        cons64_stride #(.AW(AW), .PCW(PCW), .LINE_WORDS(LINE_WORDS),
                        .DIST(PF_DIST)) predictor (
            .clk(clk), .rst(rst),
            .obs(req && l1_ack), .obs_gc(is_gc), .obs_we(we),
            .obs_pc(pc), .obs_addr(addr),
            .pf_valid(pf_valid), .pf_addr(pf_addr), .pf_ack(pf_take)
        );

        wire unused = &{1'b0, nc0, nc1, nc2, nc3, np2, np3, pf_addr[OW-1:0]};
    end
    endgenerate
endmodule
