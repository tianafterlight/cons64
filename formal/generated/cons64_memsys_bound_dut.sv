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

    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_memsys) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire m_req_up = (re | we);
    wire m_stall_exp = (re | we) && !g_cache.l1_ack;
    wire m_ack_exp = g_cache.m_busy && (g_cache.m_cnt == 32'd0);
    wire [(64)-1:0] m_sel_word = g_cache.l1_rline[{g_cache.off, 6'd0} +: 64];
    reg _sva_past_0 = 0;
    reg _sva_past_1 = 0;
    reg _sva_past_2 = 0;
    reg [(AW)-1:0] _sva_past_3 = 0;
    reg [(64)-1:0] _sva_past_4 = 0;
    reg _sva_past_5 = 0;
    reg [(PCW)-1:0] _sva_past_6 = 0;
    reg _sva_past_7 = 0;
    reg [(64)-1:0] _sva_past_8 = 0;
    reg [(64)-1:0] _sva_past_9 = 0;
    reg _sva_past_10 = 0;
    reg _sva_past_11 = 0;
    reg _sva_past_12 = 0;
    reg [(32)-1:0] _sva_past_13 = 0;
    reg _sva_past_14 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= stall && !rst;
        _sva_past_1 <= re;
        _sva_past_2 <= we;
        _sva_past_3 <= addr;
        _sva_past_4 <= wdata;
        _sva_past_5 <= is_gc;
        _sva_past_6 <= pc;
        _sva_past_7 <= re && g_cache.l1_ack;
        _sva_past_8 <= m_sel_word;
        _sva_past_9 <= rdata;
        _sva_past_10 <= !g_cache.m_busy;
        _sva_past_11 <= g_cache.m_req;
        _sva_past_12 <= g_cache.m_cnt == 32'd0;
        _sva_past_13 <= g_cache.m_cnt;
        _sva_past_14 <= g_cache.m_busy;
    end
    cons64_memsys_assumptions #(.AW(AW), .PCW(PCW), .CACHE(CACHE), .PREFETCH(PREFETCH), .LINE_WORDS(LINE_WORDS), .L1_SETS(L1_SETS), .L1_WAYS(L1_WAYS), .L2_SETS(L2_SETS), .L2_WAYS(L2_WAYS), .L2_LAT(L2_LAT), .L3_SETS(L3_SETS), .L3_WAYS(L3_WAYS), .L3_LAT(L3_LAT), .MEM_LAT(MEM_LAT), .PF_DIST(PF_DIST), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .re(re), .we(we), .addr(addr), .wdata(wdata), .rdata(rdata), .stall(stall), .is_gc(is_gc), .pc(pc), .l1_acc(l1_acc), .l1_miss(l1_miss), .l2_acc(l2_acc), .l2_miss(l2_miss), .l3_acc(l3_acc), .l3_miss(l3_miss), .pf_issued(pf_issued), .pf_used(pf_used));
`ifdef FORMAL
    // [reset] memsys_rst_ram_ctrl: RAM controller resets m_busy and m_cnt to 0
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : memsys_rst_ram_ctrl
        assert(!g_cache.m_busy && (g_cache.m_cnt == 32'd0));
    end
    // [output] memsys_out_stall: stall equals (re || we) && !l1_ack
    always @(posedge clk) if (_sva_past_valid && !rst) begin : memsys_out_stall
        assert(stall == m_stall_exp);
    end
    // [update] memsys_upd_rdata: rdata captures selected word lane on re && l1_ack and holds otherwise
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : memsys_upd_rdata
        assert(_sva_past_7 ? (rdata == _sva_past_8) : (rdata == _sva_past_9));
    end
    // [update] memsys_upd_ram_fsm: Backing RAM controller m_busy and m_cnt follow proved countdown model
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : memsys_upd_ram_fsm
        assert(_sva_past_10 ? (_sva_past_11 ? (g_cache.m_busy && (g_cache.m_cnt == (MEM_LAT - 1))) : !g_cache.m_busy) : (_sva_past_12 ? !g_cache.m_busy : (g_cache.m_busy && (g_cache.m_cnt == (_sva_past_13 - 32'd1)))));
    end
    // [action] memsys_sub_l1_wmask_onehot: L1 write mask is always one-hot (never all-ones), discharging L1 C_ALLOC waiver
    always @(posedge clk) if (_sva_past_valid && !rst) begin : memsys_sub_l1_wmask_onehot
        assert((&g_cache.wmask) == 1'b0);
    end
    // [action] memsys_sub_l2_d_ack_legal: Compositional neighbour check: L2 a_ack obeys L1 d_ack -> d_req assumption
    always @(posedge clk) if (_sva_past_valid && !rst) begin : memsys_sub_l2_d_ack_legal
        assert(g_cache.a_ack ? g_cache.a_req : 1'b1);
    end
    // [action] memsys_sub_l3_d_ack_legal: Compositional neighbour check: L3 b_ack obeys L2 d_ack -> d_req assumption
    always @(posedge clk) if (_sva_past_valid && !rst) begin : memsys_sub_l3_d_ack_legal
        assert(g_cache.b_ack ? g_cache.b_req : 1'b1);
    end
    // [action] memsys_sub_ram_d_ack_legal: Compositional neighbour check: RAM m_ack obeys L3 d_ack -> d_req assumption
    always @(posedge clk) if (_sva_past_valid && !rst) begin : memsys_sub_ram_d_ack_legal
        assert(g_cache.m_ack ? g_cache.m_req : 1'b1);
    end
    // [liveness] memsys_live_ram_countdown: Busy RAM transfer strictly decreases m_cnt or finishes on every clock
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : memsys_live_ram_countdown
        assert(_sva_past_14 ? (!g_cache.m_busy || (g_cache.m_cnt < _sva_past_13)) : 1'b1);
    end
    // [cover] memsys_cov_ram_fill: Cover: miss reaches backing RAM and completes m_ack
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : memsys_cov_ram_fill
        cover(g_cache.m_ack);
    end
    // [cover] memsys_cov_hit_after_fill: Cover: upstream request hits in L1 after refill
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : memsys_cov_hit_after_fill
        cover((l1_acc > 32'd1) && (l1_miss > 32'd0) && !stall && (re || we));
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !(!g_cache.m_busy && (g_cache.m_cnt == 32'd0))) begin
        $display("ASSERTALL_FAIL memsys_rst_ram_ctrl at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(stall == m_stall_exp)) begin
        $display("ASSERTALL_FAIL memsys_out_stall at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_7 ? (rdata == _sva_past_8) : (rdata == _sva_past_9))) begin
        $display("ASSERTALL_FAIL memsys_upd_rdata at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_10 ? (_sva_past_11 ? (g_cache.m_busy && (g_cache.m_cnt == (MEM_LAT - 1))) : !g_cache.m_busy) : (_sva_past_12 ? !g_cache.m_busy : (g_cache.m_busy && (g_cache.m_cnt == (_sva_past_13 - 32'd1)))))) begin
        $display("ASSERTALL_FAIL memsys_upd_ram_fsm at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((&g_cache.wmask) == 1'b0)) begin
        $display("ASSERTALL_FAIL memsys_sub_l1_wmask_onehot at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(g_cache.a_ack ? g_cache.a_req : 1'b1)) begin
        $display("ASSERTALL_FAIL memsys_sub_l2_d_ack_legal at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(g_cache.b_ack ? g_cache.b_req : 1'b1)) begin
        $display("ASSERTALL_FAIL memsys_sub_l3_d_ack_legal at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(g_cache.m_ack ? g_cache.m_req : 1'b1)) begin
        $display("ASSERTALL_FAIL memsys_sub_ram_d_ack_legal at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_14 ? (!g_cache.m_busy || (g_cache.m_cnt < _sva_past_13)) : 1'b1)) begin
        $display("ASSERTALL_FAIL memsys_live_ram_countdown at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_memsys) ====

endmodule
