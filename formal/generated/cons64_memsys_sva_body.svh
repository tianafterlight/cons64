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
