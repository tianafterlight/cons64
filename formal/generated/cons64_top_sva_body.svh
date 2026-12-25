    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_top) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire m_own0 = c_any && (sel == 1'd0);
    wire m_own1 = c_any && (sel == 1'd1);
    wire m_stop_all = (|c_halted) || (|c_trapped);
    wire m_g_first = g_lock || ((g_re || g_we) && (|gc_waiting));
    reg _sva_past_0 = 0;
    reg _sva_past_1 = 0;
    reg _sva_past_2 = 0;
    reg _sva_past_3 = 0;
    reg [(64)-1:0] _sva_past_4 = 0;
    reg _sva_past_5 = 0;
    reg _sva_past_6 = 0;
    reg _sva_past_7 = 0;
    reg [(32)-1:0] _sva_past_8 = 0;
    reg _sva_past_9 = 0;
    reg [(32)-1:0] _sva_past_10 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= c_any && !mem_stall;
        _sva_past_1 <= sel;
        _sva_past_2 <= rr;
        _sva_past_3 <= first_acc && !bump_any;
        _sva_past_4 <= start_now;
        _sva_past_5 <= asker;
        _sva_past_6 <= gc_last;
        _sva_past_7 <= c_stall[0] && !rst;
        _sva_past_8 <= g_cpu[0].rom_q;
        _sva_past_9 <= c_stall[1] && !rst;
        _sva_past_10 <= g_cpu[1].rom_q;
    end
    cons64_top_assumptions #(.AW(AW), .PCW(PCW), .NCPU(NCPU), .LINEARIZE(LINEARIZE), .CONCURRENT(CONCURRENT), .GC_EAGER(GC_EAGER), .START_SHIFT(START_SHIFT), .VECTOR(VECTOR), .SEC_CHECK(SEC_CHECK), .CACHE(CACHE), .PREFETCH(PREFETCH), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .halted(halted), .trapped(trapped), .cause(cause), .retire(retire), .gc_count(gc_count), .cells_copied(cells_copied), .gc_pause(gc_pause), .gc_done(gc_done), .l1_acc(l1_acc), .l1_miss(l1_miss), .l2_acc(l2_acc), .l2_miss(l2_miss), .l3_acc(l3_acc), .l3_miss(l3_miss), .pf_issued(pf_issued), .pf_used(pf_used), .out_valid(out_valid), .out_data(out_data), .world_ns(world_ns));
`ifdef FORMAL
    // [reset] top_rst_coord: Top coordinator resets rr=0, alloc_busy=0, cst=C_IDLE, cinit=0, gc_last=0, bar_owner=0
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : top_rst_coord
        assert((rr == 1'd0) && !alloc_busy && (alloc_owner == 1'd0) && (cst == 2'd0) && (cinit == 1'd0) && (gc_last == 1'd0) && (bar_owner == 1'd0));
    end
    // [output] top_out_port_mutex: Rule 1: Heap port serves at most one core or GC; unserved requesters stall; GC goes first on g_lock or gc_waiting
    always @(posedge clk) if (_sva_past_valid && !rst) begin : top_out_port_mutex
        assert(!(m_own0 && m_own1) && (m_g_first ? !c_any : 1'b1) && (c_any ? ((g_re || g_we) ? g_stall : 1'b1) : 1'b1) && (c_stall[0] == (c_rq[0] && !(m_own0 && !mem_stall))) && (c_stall[1] == (c_rq[1] && !(m_own1 && !mem_stall))));
    end
    // [update] top_upd_rr_arbiter: Rule 1b: Round-robin pointer rr updates to served core sel and prefers ~rr when both eligible
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : top_upd_rr_arbiter
        assert((_sva_past_0 ? (rr == _sva_past_1) : (rr == _sva_past_2)) && ((elig[0] && elig[1]) ? (sel == ~rr) : 1'b1));
    end
    // [action] top_act_two_write_cell_atomic: Rule 2: alloc_busy blocks non-owner cores from starting a cell allocation between car and cdr writes (catches two-cells-at-once)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : top_act_two_write_cell_atomic
        assert((alloc_busy ? (((alloc_owner != 1'd0) && c_alloc[0] ? !elig[0] : 1'b1) && ((alloc_owner != 1'd1) && c_alloc[1] ? !elig[1] : 1'b1)) : 1'b1) && (_sva_past_3 ? (alloc_busy && (alloc_owner == _sva_past_1)) : 1'b1));
    end
    // [action] top_act_xchg_atomic_lock: Rule 3: While a core holds c_lock (XCHG read-modify-write), no other core is eligible and at most one core holds c_lock (catches xchg-without-lock!)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : top_act_xchg_atomic_lock
        assert(!(c_lock[0] && c_lock[1]) && (c_lock[0] ? !elig[1] : 1'b1) && (c_lock[1] ? !elig[0] : 1'b1));
    end
    // [action] top_act_gc_waits_for_parked: Rule 4: Collection never starts until every non-asking core is parked between instructions, and hold keeps others parked through C_STOP/C_RUN (catches collection-does-not-wait)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : top_act_gc_waits_for_parked
        assert((start_now ? ((cst != 2'd2) && gc_start[asker] && ((asker == 1'd0) ? parked[1] : parked[0])) : (gc_ack == 2'b00)) && ((cst != 2'd0) ? ((cinit == 1'd0) ? hold[1] : hold[0]) : 1'b1));
    end
    // [update] top_upd_gc_turn_order: Rule 5: Simultaneous gc_start requests are served in round-robin turn after gc_last, and wish_any implies !all_parked (catches requests-not-in-turn)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : top_upd_gc_turn_order
        assert(((gc_start == 2'b11) ? (req_next == ~gc_last) : 1'b1) && (_sva_past_4 ? (gc_last == _sva_past_5) : (gc_last == _sva_past_6)) && ((wish_any && gc_start[asker]) ? !all_parked : 1'b1));
    end
    // [output] top_out_sec_map_gate: Rule 6: Normal-world non-allocating access to a sec_map cell raises mem_fault and drops c_rq before reaching memory (catches memory-opens-secure-cells)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : top_out_sec_map_gate
        assert(((((SEC_CHECK & 2) != 0) && world_ns[0] && (c_re[0] || c_we[0]) && !c_alloc[0] && sec_map[c_addr[AW-1:1]]) ? (mem_fault[0] && !c_rq[0] && !elig[0]) : !mem_fault[0]) && ((((SEC_CHECK & 2) != 0) && world_ns[1] && (c_re[1] || c_we[1]) && !c_alloc[1] && sec_map[c_addr[2*AW-1:AW+1]]) ? (mem_fault[1] && !c_rq[1] && !elig[1]) : !mem_fault[1]));
    end
    // [output] top_out_global_stop_status: Rule 7: halted, trapped, cause, gc_pause, and global stop hold match proved model
    always @(posedge clk) if (_sva_past_valid && !rst) begin : top_out_global_stop_status
        assert((halted == (|c_halted)) && (trapped == (|c_trapped)) && (m_stop_all ? (hold == 2'b11) : 1'b1) && (cause == (c_trapped[0] ? c_cause[3:0] : (c_trapped[1] ? c_cause[7:4] : c_cause[3:0]))) && (gc_pause[0] == (gc_waiting[0] || (c_rq[0] && g_lock))) && (gc_pause[1] == (gc_waiting[1] || (c_rq[1] && g_lock))) && ((CACHE == 0) ? ((l1_acc == 32'd0) && (l1_miss == 32'd0) && (l2_acc == 32'd0) && (l2_miss == 32'd0) && (l3_acc == 32'd0) && (l3_miss == 32'd0) && (pf_issued == 32'd0) && (pf_used == 32'd0)) : 1'b1));
    end
    // [action] top_sub_gc_start_when_idle: Compositional check: cons64_top satisfies cons64_gc's gc_assm_start_when_idle assumption
    always @(posedge clk) if (_sva_past_valid && !rst) begin : top_sub_gc_start_when_idle
        assert(start_now ? (gc_idle && !bump_any && !g_stall) : 1'b1);
    end
    // [action] top_sub_core_rom_stable_on_stall: Compositional check: cons64_top's per-core ROM output register satisfies cons64_core's core_assm_rom_stable_on_stall assumption
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : top_sub_core_rom_stable_on_stall
        assert((_sva_past_7 ? (g_cpu[0].rom_q == _sva_past_8) : 1'b1) && (_sva_past_9 ? (g_cpu[1].rom_q == _sva_past_10) : 1'b1));
    end
    // [cover] top_cov_dual_core_boot_and_retire: Cover: Core 0 boots Core 1 and Core 1 retires instructions
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : top_cov_dual_core_boot_and_retire
        cover(retire[1]);
    end
    // [cover] top_cov_xchg_contention: Cover: One core holds XCHG lock while the other core contends for the heap port
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : top_cov_xchg_contention
        cover((c_lock[0] && c_rq[1] && c_stall[1]) || (c_lock[1] && c_rq[0] && c_stall[0]));
    end
    // [cover] top_cov_alloc_busy_contention: Cover: Two cores contend on CONS cell creation and alloc_busy serializes their two writes
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : top_cov_alloc_busy_contention
        cover(alloc_busy && ((alloc_owner == 1'd0) ? (c_alloc[1] && !elig[1]) : (c_alloc[0] && !elig[0])));
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !((rr == 1'd0) && !alloc_busy && (alloc_owner == 1'd0) && (cst == 2'd0) && (cinit == 1'd0) && (gc_last == 1'd0) && (bar_owner == 1'd0))) begin
        $display("ASSERTALL_FAIL top_rst_coord at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(!(m_own0 && m_own1) && (m_g_first ? !c_any : 1'b1) && (c_any ? ((g_re || g_we) ? g_stall : 1'b1) : 1'b1) && (c_stall[0] == (c_rq[0] && !(m_own0 && !mem_stall))) && (c_stall[1] == (c_rq[1] && !(m_own1 && !mem_stall))))) begin
        $display("ASSERTALL_FAIL top_out_port_mutex at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_0 ? (rr == _sva_past_1) : (rr == _sva_past_2)) && ((elig[0] && elig[1]) ? (sel == ~rr) : 1'b1))) begin
        $display("ASSERTALL_FAIL top_upd_rr_arbiter at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((alloc_busy ? (((alloc_owner != 1'd0) && c_alloc[0] ? !elig[0] : 1'b1) && ((alloc_owner != 1'd1) && c_alloc[1] ? !elig[1] : 1'b1)) : 1'b1) && (_sva_past_3 ? (alloc_busy && (alloc_owner == _sva_past_1)) : 1'b1))) begin
        $display("ASSERTALL_FAIL top_act_two_write_cell_atomic at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(!(c_lock[0] && c_lock[1]) && (c_lock[0] ? !elig[1] : 1'b1) && (c_lock[1] ? !elig[0] : 1'b1))) begin
        $display("ASSERTALL_FAIL top_act_xchg_atomic_lock at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((start_now ? ((cst != 2'd2) && gc_start[asker] && ((asker == 1'd0) ? parked[1] : parked[0])) : (gc_ack == 2'b00)) && ((cst != 2'd0) ? ((cinit == 1'd0) ? hold[1] : hold[0]) : 1'b1))) begin
        $display("ASSERTALL_FAIL top_act_gc_waits_for_parked at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(((gc_start == 2'b11) ? (req_next == ~gc_last) : 1'b1) && (_sva_past_4 ? (gc_last == _sva_past_5) : (gc_last == _sva_past_6)) && ((wish_any && gc_start[asker]) ? !all_parked : 1'b1))) begin
        $display("ASSERTALL_FAIL top_upd_gc_turn_order at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(((((SEC_CHECK & 2) != 0) && world_ns[0] && (c_re[0] || c_we[0]) && !c_alloc[0] && sec_map[c_addr[AW-1:1]]) ? (mem_fault[0] && !c_rq[0] && !elig[0]) : !mem_fault[0]) && ((((SEC_CHECK & 2) != 0) && world_ns[1] && (c_re[1] || c_we[1]) && !c_alloc[1] && sec_map[c_addr[2*AW-1:AW+1]]) ? (mem_fault[1] && !c_rq[1] && !elig[1]) : !mem_fault[1]))) begin
        $display("ASSERTALL_FAIL top_out_sec_map_gate at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((halted == (|c_halted)) && (trapped == (|c_trapped)) && (m_stop_all ? (hold == 2'b11) : 1'b1) && (cause == (c_trapped[0] ? c_cause[3:0] : (c_trapped[1] ? c_cause[7:4] : c_cause[3:0]))) && (gc_pause[0] == (gc_waiting[0] || (c_rq[0] && g_lock))) && (gc_pause[1] == (gc_waiting[1] || (c_rq[1] && g_lock))) && ((CACHE == 0) ? ((l1_acc == 32'd0) && (l1_miss == 32'd0) && (l2_acc == 32'd0) && (l2_miss == 32'd0) && (l3_acc == 32'd0) && (l3_miss == 32'd0) && (pf_issued == 32'd0) && (pf_used == 32'd0)) : 1'b1))) begin
        $display("ASSERTALL_FAIL top_out_global_stop_status at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(start_now ? (gc_idle && !bump_any && !g_stall) : 1'b1)) begin
        $display("ASSERTALL_FAIL top_sub_gc_start_when_idle at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_7 ? (g_cpu[0].rom_q == _sva_past_8) : 1'b1) && (_sva_past_9 ? (g_cpu[1].rom_q == _sva_past_10) : 1'b1))) begin
        $display("ASSERTALL_FAIL top_sub_core_rom_stable_on_stall at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_top) ====
