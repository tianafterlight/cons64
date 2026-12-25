    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_gc) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire [(AW)-1:0] m_halfa = {1'b1, {(AW-1){1'b0}}};
    wire [(AW)-1:0] m_floor = amode ? ufloor : free_off;
    wire [(AW)-1:0] m_room = atop_off - m_floor;
    wire [(AW)-1:0] m_avail = (m_room > reserve) ? (m_room - reserve) : {AW{1'b0}};
    wire [(AW)-1:0] m_avail2 = (m_avail >= 5'd2) ? (m_avail - 5'd2) : {AW{1'b0}};
    wire [(2*AW+2)-1:0] m_reach = {{(AW+1){1'b0}}, m_avail2, 1'b0} << pshift;
    wire [(AW+1)-1:0] m_wrem = {1'b0, ufloor - scan_off} + {1'b0, ufloor - free_off};
    wire m_roots_end = (state == 4'd1) && (root_i == (second ? 6'd33 : 6'd32));
    reg _sva_past_0 = 0;
    reg _sva_past_1 = 0;
    reg _sva_past_2 = 0;
    reg _sva_past_3 = 0;
    reg [((AW-1)-(1)+1)-1:0] _sva_past_4 = 0;
    reg [(AW)-1:0] _sva_past_5 = 0;
    reg _sva_past_6 = 0;
    reg _sva_past_7 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= (state == 4'd0) && start && !stall;
        _sva_past_1 <= start_cpu;
        _sva_past_2 <= space;
        _sva_past_3 <= (state == 4'd9) && !stall && !(!full && bar_req) && !(!full && chase_pend) && (scan_off == free_off) && full && !second;
        _sva_past_4 <= free_off[AW-1:1];
        _sva_past_5 <= ulive;
        _sva_past_6 <= amode && core_we && (dest == 2'd1) && (core_addr == dest_addr) && !((state == 4'd9) && !stall && !(!full && bar_req) && (chase_pend || (scan_off != free_off)));
        _sva_past_7 <= (state == 4'd4) && !stall;
    end
    cons64_gc_assumptions #(.AW(AW), .NCPU(NCPU), .LINEARIZE(LINEARIZE), .CONCURRENT(CONCURRENT), .START_SHIFT(START_SHIFT), .CROWD_SHIFT(CROWD_SHIFT), .GC_EAGER(GC_EAGER), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .start(start), .start_full(start_full), .start_cpu(start_cpu), .idle(idle), .go(go), .done(done), .lock(lock), .core_we(core_we), .core_addr(core_addr), .bar_req(bar_req), .bar_word(bar_word), .bar_take(bar_take), .bar_done(bar_done), .bar_res(bar_res), .cur_space(cur_space), .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low), .want(want), .slow(slow), .ulive(ulive), .reserve(reserve), .alloc_bump(alloc_bump), .alloc_mid(alloc_mid), .core_stall(core_stall), .stall(stall), .mem_addr(mem_addr), .mem_re(mem_re), .mem_we(mem_we), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_alloc(mem_alloc), .mem_sec(mem_sec), .root_cpu(root_cpu), .root_idx(root_idx), .root_rdata(root_rdata), .root_we(root_we), .root_wdata(root_wdata), .gc_count(gc_count), .cells_copied(cells_copied));
`ifdef FORMAL
    // [reset] gc_rst_state: Collector resets to G_IDLE, space=0, free_off=0, scan_off=0, atop_off=HALFA, amode=0
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : gc_rst_state
        assert((state == 4'd0) && !space && (free_off == {AW{1'b0}}) && (scan_off == {AW{1'b0}}) && (atop_off == m_halfa) && !amode && !full && (ulive == {AW{1'b0}}));
    end
    // [output] gc_out_flags: idle, go, done, lock, and cur_space match proved model
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_flags
        assert((idle == (state == 4'd0)) && (go == (full ? (state == 4'd11) : (m_roots_end && second))) && (done == ((state == 4'd11) && (full || !alloc_mid))) && (lock == ((state == 4'd3) || (state == 4'd4))) && (cur_space == space));
    end
    // [output] gc_out_alloc_reserve: alloc_ptr, alloc_full, alloc_low (reserve check), and slow (Baker pacing) match proved model (catches reserve-off-by-one)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_alloc_reserve
        assert((alloc_full == (m_room < 5'd2)) && (alloc_low == (({1'b0, m_floor} + {1'b0, reserve}) >= {1'b0, atop_off})) && (slow == (amode && ({{(AW+1){1'b0}}, m_wrem} > m_reach))) && (alloc_ptr == (amode ? {space, atop_nxt[AW-2:0]} : {space, free_off[AW-2:0]})));
    end
    // [output] gc_out_mem_sec_tag: Moved cell preserves secure mark from pointer tag (catches moved-cells-lose-mark)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_mem_sec_tag
        assert(mem_sec == (cur[63:60] == 4'd5));
    end
    // [output] gc_out_dirty_suppresses_we: Mutator write-watch dirty bit suppresses G_WRDEST writeback
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_dirty_suppresses_we
        assert(((state == 4'd7) && (dest == 2'd1)) ? (mem_we == !dirty) : 1'b1);
    end
    // [action] gc_inv_regions_disjoint: Disjoint semispace invariant: scan_off <= free_off <= (amode ? ufloor : atop_off) <= atop_off <= HALFA
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_inv_regions_disjoint
        assert((scan_off <= free_off) && (amode ? ((free_off <= ufloor) && (ufloor <= atop_off)) : (free_off <= atop_off)) && (atop_off <= m_halfa));
    end
    // [action] gc_inv_even_alignment: Both allocation pointers stay 2-word cell aligned (even)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_inv_even_alignment
        assert((free_off[0] == 1'b0) && (atop_off[0] == 1'b0));
    end
    // [update] gc_upd_flip_start_cpu: Collection flip starts root scan on start_cpu normal-world r16 (catches ulive-of-cpu0)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_upd_flip_start_cpu
        assert(_sva_past_0 ? ((root_c == _sva_past_1) && (scpu == _sva_past_1) && (root_i == 6'd16) && (space == !_sva_past_2)) : 1'b1);
    end
    // [update] gc_upd_ulive_in_cells: Full collection pass-1 records ulive in 2-word cells, not words (catches ulive-in-words)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_upd_ulive_in_cells
        assert(_sva_past_3 ? (ulive == {1'b0, _sva_past_4}) : (ulive == _sva_past_5));
    end
    // [update] gc_upd_dirty_watch: Concurrent core write to dest_addr sets dirty flag
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_upd_dirty_watch
        assert(_sva_past_6 ? dirty : 1'b1);
    end
    // [liveness] gc_live_lock_at_most_2_steps: Collector port lock holds across G_FWD2 -> G_COPY1 only and releases on G_COPY2/G_WRDEST
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_live_lock_at_most_2_steps
        assert(_sva_past_7 ? !lock : 1'b1);
    end
    // [cover] gc_cov_bg_collection_done: Cover: full cycle of a concurrent background collection reaching G_DONE
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_cov_bg_collection_done
        cover(done && amode);
    end
    // [cover] gc_cov_full_ulive: Cover: full collection measuring non-zero ulive and completing
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_cov_full_ulive
        cover(done && full && (ulive > 5'd0));
    end
    // [cover] gc_cov_dirty_abort: Cover: concurrent mutator write hits collector dest_addr and aborts stale writeback
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_cov_dirty_abort
        cover((state == 4'd7) && (dest == 2'd1) && dirty && !mem_we);
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !((state == 4'd0) && !space && (free_off == {AW{1'b0}}) && (scan_off == {AW{1'b0}}) && (atop_off == m_halfa) && !amode && !full && (ulive == {AW{1'b0}}))) begin
        $display("ASSERTALL_FAIL gc_rst_state at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((idle == (state == 4'd0)) && (go == (full ? (state == 4'd11) : (m_roots_end && second))) && (done == ((state == 4'd11) && (full || !alloc_mid))) && (lock == ((state == 4'd3) || (state == 4'd4))) && (cur_space == space))) begin
        $display("ASSERTALL_FAIL gc_out_flags at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((alloc_full == (m_room < 5'd2)) && (alloc_low == (({1'b0, m_floor} + {1'b0, reserve}) >= {1'b0, atop_off})) && (slow == (amode && ({{(AW+1){1'b0}}, m_wrem} > m_reach))) && (alloc_ptr == (amode ? {space, atop_nxt[AW-2:0]} : {space, free_off[AW-2:0]})))) begin
        $display("ASSERTALL_FAIL gc_out_alloc_reserve at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(mem_sec == (cur[63:60] == 4'd5))) begin
        $display("ASSERTALL_FAIL gc_out_mem_sec_tag at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(((state == 4'd7) && (dest == 2'd1)) ? (mem_we == !dirty) : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_out_dirty_suppresses_we at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((scan_off <= free_off) && (amode ? ((free_off <= ufloor) && (ufloor <= atop_off)) : (free_off <= atop_off)) && (atop_off <= m_halfa))) begin
        $display("ASSERTALL_FAIL gc_inv_regions_disjoint at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((free_off[0] == 1'b0) && (atop_off[0] == 1'b0))) begin
        $display("ASSERTALL_FAIL gc_inv_even_alignment at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_0 ? ((root_c == _sva_past_1) && (scpu == _sva_past_1) && (root_i == 6'd16) && (space == !_sva_past_2)) : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_upd_flip_start_cpu at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_3 ? (ulive == {1'b0, _sva_past_4}) : (ulive == _sva_past_5))) begin
        $display("ASSERTALL_FAIL gc_upd_ulive_in_cells at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_6 ? dirty : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_upd_dirty_watch at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_7 ? !lock : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_live_lock_at_most_2_steps at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_gc) ====
