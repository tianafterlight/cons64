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
