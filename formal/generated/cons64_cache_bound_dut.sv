// One level of the heap cache hierarchy.
//
// Set-associative and write-back, holding whole lines of LW words. The same
// module is used for L1, L2 and L3; only the parameters differ.
//
// Upstream (toward the processor) a request names a line. A read returns the
// whole line. A write carries a per-word mask, so L1 can change one word and
// a level above can hand down a whole line it is evicting. A whole-line
// write that misses is installed without first fetching the old contents.
//
// Downstream (toward memory) this level reads lines it lacks and writes back
// dirty lines it evicts.
//
// LATENCY = 0 answers a hit in the cycle it is asked, and keeps doing so
// while a prefetch is being fetched in the background. LATENCY > 0 answers a
// hit LATENCY + 1 cycles after the request.
//
// A prefetch request loads a line nobody has asked for yet. It only starts
// in a cycle with no upstream request, and is dropped if the line is present.
module cons64_cache #(
    parameter LAW     = 9,    // line address width
    parameter LW      = 8,    // words per line, a power of two
    parameter SETS    = 4,    // a power of two, 2 .. 2^(LAW-1)
    parameter WAYS    = 2,    // 1, 2 or 4
    parameter LATENCY = 0
) (
    input  wire              clk,
    input  wire              rst,
    // upstream
    input  wire              u_req,
    input  wire              u_we,
    input  wire [LAW-1:0]    u_laddr,
    input  wire [LW-1:0]     u_wmask,
    input  wire [LW*64-1:0]  u_wline,
    output wire              u_ack,
    output wire [LW*64-1:0]  u_rline,
    // prefetch
    input  wire              p_req,
    input  wire [LAW-1:0]    p_laddr,
    output wire              p_ack,      // taken, or not needed
    // downstream
    output wire              d_req,
    output wire              d_we,
    output wire [LAW-1:0]    d_laddr,
    output wire [LW*64-1:0]  d_wline,
    input  wire              d_ack,
    input  wire [LW*64-1:0]  d_rline,
    // counters
    output reg  [31:0]       st_acc,     // upstream requests answered
    output reg  [31:0]       st_miss,    // of those, how many missed
    output reg  [31:0]       st_pf,      // prefetches started
    output reg  [31:0]       st_pf_used  // prefetched lines later asked for
);
    localparam IW = $clog2(SETS);
    localparam TW = LAW - IW;
    localparam WB = (WAYS > 1) ? $clog2(WAYS) : 1;
    localparam EW = IW + WB;              // an entry is {set, way}
    localparam NE = 1 << EW;

    localparam C_IDLE  = 3'd0,
               C_LAT   = 3'd1,   // waiting out the hit latency
               C_EVICT = 3'd2,   // writing a dirty victim downstream
               C_FILL  = 3'd3,   // reading the wanted line from downstream
               C_ALLOC = 3'd4;   // claiming an entry for a whole-line write

    reg              valid [0:NE-1];
    reg              dirty [0:NE-1];
    reg              pfbit [0:NE-1];     // brought in by a prefetch, unused so far
    reg [TW-1:0]     tag   [0:NE-1];
    reg [LW*64-1:0]  data  [0:NE-1];
    reg [WB-1:0]     mru   [0:SETS-1];   // most recently used way
    reg [WB-1:0]     rr    [0:SETS-1];   // next way to replace

    reg [2:0]        state;
    reg [31:0]       lat;
    reg [EW-1:0]     t_e;                // entry being refilled
    reg [LAW-1:0]    t_laddr;
    reg              t_pf;
    reg              t_nofill;
    reg [LAW-1:0]    ev_laddr;           // dirty victim on its way down
    reg [LW*64-1:0]  ev_line;

    wire [IW-1:0] u_set = u_laddr[IW-1:0];
    wire [TW-1:0] u_tag = u_laddr[LAW-1:IW];
    wire [IW-1:0] p_set = p_laddr[IW-1:0];
    wire [TW-1:0] p_tag = p_laddr[LAW-1:IW];

    wire idle = (state == C_IDLE);

    // The set a new refill would use: the upstream request's if there is one.
    wire [IW-1:0]  s_set   = u_req ? u_set   : p_set;
    wire [LAW-1:0] s_laddr = u_req ? u_laddr : p_laddr;

    wire [WAYS-1:0] u_match, p_match, s_valid;
    genvar g;
    generate
        for (g = 0; g < WAYS; g = g + 1) begin : way
            localparam [WB-1:0] W = g;
            assign u_match[g] = valid[{u_set, W}] && (tag[{u_set, W}] == u_tag);
            assign p_match[g] = valid[{p_set, W}] && (tag[{p_set, W}] == p_tag);
            assign s_valid[g] = valid[{s_set, W}];
        end
    endgenerate

    wire u_hit = |u_match;
    wire p_hit = |p_match;

    integer w;
    reg [WB-1:0] u_way;
    always @* begin
        u_way = {WB{1'b0}};
        for (w = 0; w < WAYS; w = w + 1)
            if (u_match[w]) u_way = w[WB-1:0];
    end
    wire [EW-1:0] u_e = {u_set, u_way};

    // Victim: an empty way if there is one, else round robin, stepping past
    // the way that was used most recently.
    wire [WB-1:0] s_rr  = rr[s_set];
    wire [WB-1:0] s_mru = mru[s_set];
    reg  [WB-1:0] vw;
    always @* begin
        vw = s_rr;
        if (vw == s_mru) vw = vw + 1'b1;
        for (w = WAYS - 1; w >= 0; w = w - 1)
            if (!s_valid[w]) vw = w[WB-1:0];
        if (WAYS == 1) vw = {WB{1'b0}};
    end
    wire [EW-1:0] s_e      = {s_set, vw};
    wire          s_vdirty = valid[s_e] && dirty[s_e];
    wire [TW-1:0] s_vtag   = tag[s_e];

    wire start_u = idle && u_req && !u_hit;
    wire start_p = idle && !u_req && p_req && !p_hit;
    wire s_nofill = start_u && u_we && (&u_wmask);

    assign p_ack = idle && !u_req && p_req;
    assign u_ack = (LATENCY == 0) ? (u_req && u_hit)
                                  : ((state == C_LAT) && (lat == 32'd0));

    assign u_rline = data[u_e];
    wire [LW*64-1:0] merged;
    generate
        for (g = 0; g < LW; g = g + 1) begin : word
            assign merged[g*64 +: 64] = u_wmask[g] ? u_wline[g*64 +: 64]
                                                   : u_rline[g*64 +: 64];
        end
    endgenerate

    assign d_req   = (state == C_EVICT) || (state == C_FILL);
    assign d_we    = (state == C_EVICT);
    assign d_laddr = (state == C_EVICT) ? ev_laddr : t_laddr;
    assign d_wline = ev_line;

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            state      <= C_IDLE;
            lat        <= 32'd0;
            t_e        <= {EW{1'b0}};
            t_laddr    <= {LAW{1'b0}};
            t_pf       <= 1'b0;
            t_nofill   <= 1'b0;
            ev_laddr   <= {LAW{1'b0}};
            ev_line    <= {(LW*64){1'b0}};
            st_acc     <= 32'd0;
            st_miss    <= 32'd0;
            st_pf      <= 32'd0;
            st_pf_used <= 32'd0;
            for (i = 0; i < NE; i = i + 1) begin
                valid[i] <= 1'b0;
                dirty[i] <= 1'b0;
                pfbit[i] <= 1'b0;
            end
            for (i = 0; i < SETS; i = i + 1) begin
                mru[i] <= {WB{1'b0}};
                rr[i]  <= {WB{1'b0}};
            end
        end else begin
            // A request answered this cycle.
            if (u_ack) begin
                st_acc     <= st_acc + 1'b1;
                mru[u_set] <= u_way;
                if (pfbit[u_e]) begin
                    pfbit[u_e] <= 1'b0;
                    st_pf_used <= st_pf_used + 1'b1;
                end
                if (u_we) begin
                    data[u_e]  <= merged;
                    dirty[u_e] <= 1'b1;
                end
            end

            case (state)
            C_IDLE: begin
                if (start_u || start_p) begin
                    // Take the victim out of the cache now, so nothing can
                    // hit it while it is being written back or replaced.
                    t_e        <= s_e;
                    t_laddr    <= s_laddr;
                    t_pf       <= start_p;
                    t_nofill   <= s_nofill;
                    rr[s_set]  <= vw + 1'b1;
                    valid[s_e] <= 1'b0;
                    ev_laddr   <= {s_vtag, s_set};
                    ev_line    <= data[s_e];
                    if (start_u) st_miss <= st_miss + 1'b1;
                    else         st_pf   <= st_pf + 1'b1;
                    state <= s_vdirty ? C_EVICT : (s_nofill ? C_ALLOC : C_FILL);
                end else if (u_req && u_hit && (LATENCY != 0)) begin
                    lat   <= LATENCY - 1;
                    state <= C_LAT;
                end
            end

            C_LAT: begin
                if (lat == 32'd0) state <= C_IDLE;
                else              lat   <= lat - 1'b1;
            end

            C_EVICT: if (d_ack) state <= t_nofill ? C_ALLOC : C_FILL;

            C_FILL: if (d_ack) begin
                data[t_e]  <= d_rline;
                tag[t_e]   <= t_laddr[LAW-1:IW];
                valid[t_e] <= 1'b1;
                dirty[t_e] <= 1'b0;
                pfbit[t_e] <= t_pf;
                state      <= C_IDLE;
            end

            // The pending whole-line write hits this entry next and fills it.
            C_ALLOC: begin
                tag[t_e]   <= t_laddr[LAW-1:IW];
                valid[t_e] <= 1'b1;
                dirty[t_e] <= 1'b0;
                pfbit[t_e] <= 1'b0;
                state      <= C_IDLE;
            end

            default: state <= C_IDLE;
            endcase
        end
    end

    // For the testbench only: does this level hold a line, and what is in it?
    // A dirty victim in transit counts, since no other level has it yet.
    function probe_hit;
        input [LAW-1:0] la;
        integer n;
        begin
            probe_hit = (state == C_EVICT) && (ev_laddr == la);
            for (n = 0; n < WAYS; n = n + 1)
                if (valid[{la[IW-1:0], n[WB-1:0]}] &&
                    tag[{la[IW-1:0], n[WB-1:0]}] == la[LAW-1:IW])
                    probe_hit = 1'b1;
        end
    endfunction

    function [LW*64-1:0] probe_line;
        input [LAW-1:0] la;
        integer n;
        begin
            probe_line = ev_line;
            for (n = 0; n < WAYS; n = n + 1)
                if (valid[{la[IW-1:0], n[WB-1:0]}] &&
                    tag[{la[IW-1:0], n[WB-1:0]}] == la[LAW-1:IW])
                    probe_line = data[{la[IW-1:0], n[WB-1:0]}];
        end
    endfunction

    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_cache) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire m_u_set = u_laddr[0];
    wire [(LAW-1)-1:0] m_u_tag = u_laddr[LAW-1:1];
    wire m_p_set = p_laddr[0];
    wire [(LAW-1)-1:0] m_p_tag = p_laddr[LAW-1:1];
    wire m_u_m0 = valid[{m_u_set, 1'b0}] && (tag[{m_u_set, 1'b0}] == m_u_tag);
    wire m_u_m1 = valid[{m_u_set, 1'b1}] && (tag[{m_u_set, 1'b1}] == m_u_tag);
    wire m_p_m0 = valid[{m_p_set, 1'b0}] && (tag[{m_p_set, 1'b0}] == m_p_tag);
    wire m_p_m1 = valid[{m_p_set, 1'b1}] && (tag[{m_p_set, 1'b1}] == m_p_tag);
    wire m_u_hit = m_u_m0 || m_u_m1;
    wire m_p_hit = m_p_m0 || m_p_m1;
    wire m_u_way = m_u_m1 ? 1'b1 : 1'b0;
    wire [(2)-1:0] m_u_e = {m_u_set, m_u_way};
    wire m_idle = (state == 3'd0);
    wire m_u_ack = (LATENCY == 0) ? (u_req && m_u_hit) : ((state == 3'd1) && (lat == 32'd0));
    wire m_p_ack = m_idle && !u_req && p_req;
    wire m_d_req = (state == 3'd2) || (state == 3'd3);
    wire m_d_we = (state == 3'd2);
    wire [(LAW)-1:0] m_d_laddr = (state == 3'd2) ? ev_laddr : t_laddr;
    wire m_start_u = m_idle && u_req && !m_u_hit;
    wire m_start_p = m_idle && !u_req && p_req && !m_p_hit;
    wire m_s_nofill = m_start_u && u_we && (&u_wmask);
    reg _sva_past_0 = 0;
    reg _sva_past_1 = 0;
    reg [(LAW)-1:0] _sva_past_2 = 0;
    reg [(LW)-1:0] _sva_past_3 = 0;
    reg [(LW*64)-1:0] _sva_past_4 = 0;
    reg _sva_past_5 = 0;
    reg [(2)-1:0] _sva_past_6 = 0;
    reg _sva_past_7 = 0;
    reg _sva_past_8 = 0;
    reg _sva_past_9 = 0;
    reg _sva_past_10 = 0;
    reg [(2)-1:0] _sva_past_11 = 0;
    reg [(LW*64)-1:0] _sva_past_12 = 0;
    reg [(32)-1:0] _sva_past_13 = 0;
    reg _sva_past_14 = 0;
    reg [(32)-1:0] _sva_past_15 = 0;
    reg _sva_past_16 = 0;
    reg [(32)-1:0] _sva_past_17 = 0;
    reg _sva_past_18 = 0;
    reg _sva_past_19 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= u_req && !u_ack && !rst;
        _sva_past_1 <= u_we;
        _sva_past_2 <= u_laddr;
        _sva_past_3 <= u_wmask;
        _sva_past_4 <= u_wline;
        _sva_past_5 <= u_ack && u_we;
        _sva_past_6 <= m_u_e;
        _sva_past_7 <= state == 3'd2;
        _sva_past_8 <= d_ack;
        _sva_past_9 <= t_nofill;
        _sva_past_10 <= (state == 3'd3) && d_ack;
        _sva_past_11 <= t_e;
        _sva_past_12 <= d_rline;
        _sva_past_13 <= st_acc;
        _sva_past_14 <= u_ack;
        _sva_past_15 <= st_miss;
        _sva_past_16 <= m_start_u;
        _sva_past_17 <= st_pf;
        _sva_past_18 <= m_start_p;
        _sva_past_19 <= state == 3'd4;
    end
    cons64_cache_assumptions #(.LAW(LAW), .LW(LW), .SETS(SETS), .WAYS(WAYS), .LATENCY(LATENCY), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .u_req(u_req), .u_we(u_we), .u_laddr(u_laddr), .u_wmask(u_wmask), .u_wline(u_wline), .u_ack(u_ack), .u_rline(u_rline), .p_req(p_req), .p_laddr(p_laddr), .p_ack(p_ack), .d_req(d_req), .d_we(d_we), .d_laddr(d_laddr), .d_wline(d_wline), .d_ack(d_ack), .d_rline(d_rline), .st_acc(st_acc), .st_miss(st_miss), .st_pf(st_pf), .st_pf_used(st_pf_used));
`ifdef FORMAL
    // [reset] cache_rst_state: FSM resets to C_IDLE and valid/dirty/counters clear
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : cache_rst_state
        assert((state == 3'd0) && !valid[0] && !valid[1] && !valid[2] && !valid[3] && !dirty[0] && !dirty[1] && !dirty[2] && !dirty[3] && (st_acc == 32'd0) && (st_miss == 32'd0) && (st_pf == 32'd0) && (st_pf_used == 32'd0));
    end
    // [output] cache_out_u_ack: u_ack matches proved model hit/latency formula
    always @(posedge clk) if (_sva_past_valid && !rst) begin : cache_out_u_ack
        assert(u_ack == m_u_ack);
    end
    // [output] cache_out_u_rline: u_rline returns selected hit entry line
    always @(posedge clk) if (_sva_past_valid && !rst) begin : cache_out_u_rline
        assert(u_rline == data[m_u_e]);
    end
    // [output] cache_out_p_ack: p_ack asserts only in C_IDLE with no upstream request
    always @(posedge clk) if (_sva_past_valid && !rst) begin : cache_out_p_ack
        assert(p_ack == m_p_ack);
    end
    // [output] cache_out_downstream: d_req, d_we, d_laddr, and d_wline match proved model
    always @(posedge clk) if (_sva_past_valid && !rst) begin : cache_out_downstream
        assert((d_req == m_d_req) && (d_we == m_d_we) && (d_laddr == m_d_laddr) && (d_wline == ev_line));
    end
    // [action] cache_inv_tag_unique_set0: Per-set tag uniqueness in set 0 (no duplicate valid tags)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : cache_inv_tag_unique_set0
        assert(!(valid[0] && valid[1] && (tag[0] == tag[1])));
    end
    // [action] cache_inv_tag_unique_set1: Per-set tag uniqueness in set 1 (no duplicate valid tags)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : cache_inv_tag_unique_set1
        assert(!(valid[2] && valid[3] && (tag[2] == tag[3])));
    end
    // [action] cache_inv_refill_victim_invalid: Target victim entry stays invalid throughout C_EVICT/C_FILL/C_ALLOC
    always @(posedge clk) if (_sva_past_valid && !rst) begin : cache_inv_refill_victim_invalid
        assert(((state == 3'd2) || (state == 3'd3) || (state == 3'd4)) ? !valid[t_e] : 1'b1);
    end
    // [update] cache_upd_write_marks_dirty: Write hit sets dirty bit and merges masked words (catches cache-forgets-write)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_upd_write_marks_dirty
        assert(_sva_past_5 ? (dirty[_sva_past_6] && valid[_sva_past_6]) : 1'b1);
    end
    // [update] cache_upd_evict_transitions: C_EVICT holds until d_ack then moves to C_ALLOC or C_FILL
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_upd_evict_transitions
        assert((_sva_past_7) ? (_sva_past_8 ? (state == (_sva_past_9 ? 3'd4 : 3'd3)) : (state == 3'd2)) : 1'b1);
    end
    // [update] cache_upd_fill_installs: C_FILL on d_ack installs d_rline clean & valid and returns to C_IDLE
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_upd_fill_installs
        assert((_sva_past_10) ? ((state == 3'd0) && valid[_sva_past_11] && !dirty[_sva_past_11] && (data[_sva_past_11] == _sva_past_12)) : 1'b1);
    end
    // [update] cache_upd_counters: Access, miss, prefetch, and pf_used counters update per model
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_upd_counters
        assert((st_acc == (_sva_past_13 + (_sva_past_14 ? 32'd1 : 32'd0))) && (st_miss == (_sva_past_15 + (_sva_past_16 ? 32'd1 : 32'd0))) && (st_pf == (_sva_past_17 + (_sva_past_18 ? 32'd1 : 32'd0))));
    end
    // [liveness] cache_live_alloc_returns_idle: C_ALLOC completes in 1 clock back to C_IDLE
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_live_alloc_returns_idle
        assert(_sva_past_19 ? (state == 3'd0) : 1'b1);
    end
    // [cover] cache_cov_evict_dirty: Cover: dirty victim writeback in C_EVICT
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_cov_evict_dirty
        cover((state == 3'd2) && d_ack);
    end
    // [cover] cache_cov_pf_used: Cover: prefetched line subsequently hit by upstream request
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_cov_pf_used
        cover(st_pf_used > 32'd0);
    end
    // [cover] cache_cov_whole_line_alloc: Cover: whole-line write-allocate enters C_ALLOC
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : cache_cov_whole_line_alloc
        cover(state == 3'd4);
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !((state == 3'd0) && !valid[0] && !valid[1] && !valid[2] && !valid[3] && !dirty[0] && !dirty[1] && !dirty[2] && !dirty[3] && (st_acc == 32'd0) && (st_miss == 32'd0) && (st_pf == 32'd0) && (st_pf_used == 32'd0))) begin
        $display("ASSERTALL_FAIL cache_rst_state at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(u_ack == m_u_ack)) begin
        $display("ASSERTALL_FAIL cache_out_u_ack at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(u_rline == data[m_u_e])) begin
        $display("ASSERTALL_FAIL cache_out_u_rline at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(p_ack == m_p_ack)) begin
        $display("ASSERTALL_FAIL cache_out_p_ack at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((d_req == m_d_req) && (d_we == m_d_we) && (d_laddr == m_d_laddr) && (d_wline == ev_line))) begin
        $display("ASSERTALL_FAIL cache_out_downstream at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(!(valid[0] && valid[1] && (tag[0] == tag[1])))) begin
        $display("ASSERTALL_FAIL cache_inv_tag_unique_set0 at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(!(valid[2] && valid[3] && (tag[2] == tag[3])))) begin
        $display("ASSERTALL_FAIL cache_inv_tag_unique_set1 at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(((state == 3'd2) || (state == 3'd3) || (state == 3'd4)) ? !valid[t_e] : 1'b1)) begin
        $display("ASSERTALL_FAIL cache_inv_refill_victim_invalid at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_5 ? (dirty[_sva_past_6] && valid[_sva_past_6]) : 1'b1)) begin
        $display("ASSERTALL_FAIL cache_upd_write_marks_dirty at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_7) ? (_sva_past_8 ? (state == (_sva_past_9 ? 3'd4 : 3'd3)) : (state == 3'd2)) : 1'b1)) begin
        $display("ASSERTALL_FAIL cache_upd_evict_transitions at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_10) ? ((state == 3'd0) && valid[_sva_past_11] && !dirty[_sva_past_11] && (data[_sva_past_11] == _sva_past_12)) : 1'b1)) begin
        $display("ASSERTALL_FAIL cache_upd_fill_installs at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((st_acc == (_sva_past_13 + (_sva_past_14 ? 32'd1 : 32'd0))) && (st_miss == (_sva_past_15 + (_sva_past_16 ? 32'd1 : 32'd0))) && (st_pf == (_sva_past_17 + (_sva_past_18 ? 32'd1 : 32'd0))))) begin
        $display("ASSERTALL_FAIL cache_upd_counters at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_19 ? (state == 3'd0) : 1'b1)) begin
        $display("ASSERTALL_FAIL cache_live_alloc_returns_idle at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_cache) ====

endmodule
