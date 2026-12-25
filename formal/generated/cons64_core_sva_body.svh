    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_core) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire [(6)-1:0] m_op = rom_q[31:26];
    wire [(4)-1:0] m_rd = rom_q[25:22];
    wire [(4)-1:0] m_ra = rom_q[21:18];
    wire [(4)-1:0] m_rb = rom_q[17:14];
    wire [(18)-1:0] m_imm18 = rom_q[17:0];
    wire [(14)-1:0] m_imm14 = rom_q[13:0];
    wire m_abank = (m_op == 6'h1D) ? 1'b1 : ns;
    wire [(64)-1:0] m_vd = regs[{ns, m_rd}];
    wire [(64)-1:0] m_va = regs[{m_abank, m_ra}];
    wire [(64)-1:0] m_vb = regs[{ns, m_rb}];
    wire m_in_sec = ({1'b0, pc} < seclimit);
    wire m_priv_op = (m_op == 6'h01) || (m_op == 6'h18) || (m_op == 6'h1A) || (m_op == 6'h1B) || (m_op == 6'h1C) || (m_op == 6'h1D) || (m_op == 6'h1E) || (m_op == 6'h1F);
    wire m_exec_go = (state == 4'd1) && !hold && !(ns && tpend) && !(ns == m_in_sec) && !(ns && m_priv_op);
    wire m_load_old = ((mem_rdata[63:60] == 4'd1) || (mem_rdata[63:60] == 4'd5)) && (mem_rdata[AW-1] != gc_space);
    wire m_full_now = alloc_full || (ns && alloc_low);
    reg _sva_past_0 = 0;
    reg [(32)-1:0] _sva_past_1 = 0;
    reg _sva_past_2 = 0;
    reg _sva_past_3 = 0;
    reg [(PCW)-1:0] _sva_past_4 = 0;
    reg _sva_past_5 = 0;
    reg _sva_past_6 = 0;
    reg _sva_past_7 = 0;
    reg _sva_past_8 = 0;
    reg [(32)-1:0] _sva_past_9 = 0;
    reg _sva_past_10 = 0;
    reg _sva_past_11 = 0;
    reg [(PCW)-1:0] _sva_past_12 = 0;
    reg _sva_past_13 = 0;
    reg [(4)-1:0] _sva_past_14 = 0;
    reg [(4)-1:0] _sva_past_15 = 0;
    reg _sva_past_16 = 0;
    reg [(64)-1:0] _sva_past_17 = 0;
    reg _sva_past_18 = 0;
    reg [(64)-1:0] _sva_past_19 = 0;
    reg _sva_past_20 = 0;
    reg _sva_past_21 = 0;
    reg _sva_past_22 = 0;
    reg _sva_past_23 = 0;
    reg [(4)-1:0] _sva_past_24 = 0;
    reg _sva_past_25 = 0;
    reg _sva_past_26 = 0;
    reg _sva_past_27 = 0;
    reg [(18)-1:0] _sva_past_28 = 0;
    reg _sva_past_29 = 0;
    reg _sva_past_30 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_31 = 0;
    reg _sva_past_32 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_33 = 0;
    reg _sva_past_34 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_35 = 0;
    reg _sva_past_36 = 0;
    reg [(60)-1:0] _sva_past_37 = 0;
    reg _sva_past_38 = 0;
    reg _sva_past_39 = 0;
    reg _sva_past_40 = 0;
    reg _sva_past_41 = 0;
    reg _sva_past_42 = 0;
    reg [((PCW-1)-(0)+1)-1:0] _sva_past_43 = 0;
    reg _sva_past_44 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_45 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_46 = 0;
    reg _sva_past_47 = 0;
    reg _sva_past_48 = 0;
    reg _sva_past_49 = 0;
    reg _sva_past_50 = 0;
    reg [(64)-1:0] _sva_past_51 = 0;
    reg _sva_past_52 = 0;
    reg [(64)-1:0] _sva_past_53 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= stall && !rst;
        _sva_past_1 <= rom_q;
        _sva_past_2 <= (state == 4'd1) && !stall && !hold && !(ns && tpend) && (ns == m_in_sec);
        _sva_past_3 <= ns;
        _sva_past_4 <= pc;
        _sva_past_5 <= (state == 4'd1) && !stall && !hold && !(ns && tpend) && !(ns == m_in_sec) && ns && m_priv_op;
        _sva_past_6 <= (state == 4'd1) && !stall && !hold && ns && tpend && (spi_we == {NCPU{1'b0}});
        _sva_past_7 <= !stall && !(sp_we && (m_rd == 4'd3));
        _sva_past_8 <= fin && ns && (timer != 32'd0);
        _sva_past_9 <= timer;
        _sva_past_10 <= m_exec_go && !stall && (m_op == 6'h19) && ns;
        _sva_past_11 <= m_exec_go && !stall && (m_op == 6'h1A);
        _sva_past_12 <= epc;
        _sva_past_13 <= m_exec_go && !stall && (m_op == 6'h1B) && (m_ra == 4'd1) && (m_rd != 4'd0) && !root_we;
        _sva_past_14 <= m_rd;
        _sva_past_15 <= ecause;
        _sva_past_16 <= m_exec_go && !stall && (m_op == 6'h1D) && (m_rd != 4'd0) && !root_we;
        _sva_past_17 <= regs[{1'b1, m_ra}];
        _sva_past_18 <= m_exec_go && !stall && (m_op == 6'h1E) && (m_rd != 4'd0) && !root_we;
        _sva_past_19 <= regs[{1'b0, m_ra}];
        _sva_past_20 <= m_exec_go && !stall && (m_op == 6'h1C) && (m_rd == 4'd4) && (m_va[63:60] != 4'd0);
        _sva_past_21 <= m_exec_go && !stall && (m_op == 6'h1C) && (m_rd == 4'd11) && !tpend && (spi_we == {NCPU{1'b0}});
        _sva_past_22 <= (spi_we == ({{(NCPU-1){1'b0}}, 1'b1} << CPU)) && (spi_idx[4*CPU +: 4] == 4'd10) && !tpend && !(fin && ns && (timer == 32'd1));
        _sva_past_23 <= (state != 4'd10) && stall && (spi_we != {NCPU{1'b0}});
        _sva_past_24 <= state;
        _sva_past_25 <= m_exec_go && !stall && !root_we && (m_rd != 4'd0);
        _sva_past_26 <= m_op == 6'h02;
        _sva_past_27 <= m_imm18[17];
        _sva_past_28 <= m_imm18;
        _sva_past_29 <= m_op == 6'h03;
        _sva_past_30 <= (m_op == 6'h05) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0);
        _sva_past_31 <= m_va[59:0] + m_vb[59:0];
        _sva_past_32 <= (m_op == 6'h06) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0);
        _sva_past_33 <= m_va[59:0] - m_vb[59:0];
        _sva_past_34 <= (m_op == 6'h07) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0);
        _sva_past_35 <= m_va[59:0] * m_vb[59:0];
        _sva_past_36 <= (m_op == 6'h08) && (m_va[63:60] == 4'd0);
        _sva_past_37 <= m_va[59:0] + {{46{m_imm14[13]}}, m_imm14};
        _sva_past_38 <= m_exec_go && !stall && ((m_op == 6'h05) || (m_op == 6'h06) || (m_op == 6'h07)) && !((m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0));
        _sva_past_39 <= m_exec_go && !stall && (m_op == 6'h0F) && !root_we && (m_rd != 4'd0);
        _sva_past_40 <= m_exec_go && !stall && (m_op == 6'h10) && (m_va[63:60] != 4'd4);
        _sva_past_41 <= m_exec_go && !stall && (m_op == 6'h11);
        _sva_past_42 <= m_vd == m_va;
        _sva_past_43 <= m_imm14[PCW-1:0];
        _sva_past_44 <= m_exec_go && !stall && (m_op == 6'h13) && (m_vd[63:60] == 4'd0) && (m_va[63:60] == 4'd0);
        _sva_past_45 <= m_vd[59:0];
        _sva_past_46 <= m_va[59:0];
        _sva_past_47 <= m_exec_go && !stall && (m_op == 6'h15);
        _sva_past_48 <= m_vd[63:60] != m_ra;
        _sva_past_49 <= (state == 4'd2) && !stall && m_load_old;
        _sva_past_50 <= bar_req;
        _sva_past_51 <= fin;
        _sva_past_52 <= (state == 4'd11) && !stall && !root_we && (m_rd != 4'd0);
        _sva_past_53 <= bar_hold;
    end
    cons64_core_assumptions #(.AW(AW), .PCW(PCW), .CPU(CPU), .NCPU(NCPU), .VECTOR(VECTOR), .SEC_CHECK(SEC_CHECK), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .rom_addr(rom_addr), .rom_q(rom_q), .stall(stall), .mem_addr(mem_addr), .mem_re(mem_re), .mem_we(mem_we), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_alloc(mem_alloc), .mem_sec(mem_sec), .mem_fault(mem_fault), .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low), .ulive(ulive), .reserve(reserve), .alloc_bump(alloc_bump), .gc_start(gc_start), .gc_full(gc_full), .gc_ack(gc_ack), .gc_idle(gc_idle), .gc_go(gc_go), .gc_want(gc_want), .gc_slow(gc_slow), .gc_space(gc_space), .gc_waiting(gc_waiting), .gc_wish(gc_wish), .bar_req(bar_req), .bar_word(bar_word), .bar_done(bar_done), .bar_res(bar_res), .hold(hold), .parked(parked), .mem_lock(mem_lock), .spw_we(spw_we), .spw_idx(spw_idx), .spw_data(spw_data), .spi_we(spi_we), .spi_idx(spi_idx), .spi_data(spi_data), .root_idx(root_idx), .root_rdata(root_rdata), .root_we(root_we), .root_wdata(root_wdata), .halted(halted), .trapped(trapped), .cause(cause), .retire(retire), .cur_pc(cur_pc), .world_ns(world_ns), .out_valid(out_valid), .out_data(out_data));
`ifdef FORMAL
    // [reset] core_rst_state: Core resets to S_FETCH (CPU 0) or S_PARK, secure world ns=0, all seclimit secure, r0=NIL
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : core_rst_state
        assert((state == ((CPU == 0) ? 4'd0 : 4'd10)) && !ns && (pc == {PCW{1'b0}}) && (seclimit == {1'b1, {PCW{1'b0}}}) && (regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000) && !tpend && (timer == 32'd0));
    end
    // [action] core_inv_r0_always_nil: Secure r0 and normal r0 always read WORD_NIL (catches r0-writable)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_inv_r0_always_nil
        assert((regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000));
    end
    // [output] core_out_status_ports: parked, mem_lock, gc_wish, halted, trapped, cur_pc, world_ns, and reserve match proved model
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_out_status_ports
        assert((parked == (((state == 4'd1) && hold) || (state == 4'd10) || (state == 4'd6) || (state == 4'd7))) && (mem_lock == ((m_op == 6'h20) && ((state == 4'd2) || (state == 4'd8) || (state == 4'd11)))) && (gc_wish == (state == 4'd9)) && (halted == (state == 4'd6)) && (trapped == (state == 4'd7)) && (cur_pc == pc) && (world_ns == ns) && (reserve == reserve_r));
    end
    // [output] core_out_rom_addr: rom_addr fetches pc+1 on retiring cycle and holds pc otherwise
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_out_rom_addr
        assert(rom_addr == (fin ? (pc + 1'b1) : pc));
    end
    // [update] core_upd_fault_priority_code_world: Executing wrong-world code raises CAUSE_PROT before opcode/privilege checks (catches no-code-check)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_fault_priority_code_world
        assert(_sva_past_2 ? (_sva_past_3 ? (!ns && (ecause == 4'd5) && (pc == VECTOR[PCW-1:0]) && (epc == _sva_past_4)) : ((state == 4'd7) && (cause == 4'd5))) : 1'b1);
    end
    // [update] core_upd_fault_priority_priv: Privileged opcodes (incl. OUT) in normal world raise CAUSE_PRIV (catches out-unprivileged)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_fault_priority_priv
        assert(_sva_past_5 ? (!ns && (ecause == 4'd6) && (pc == VECTOR[PCW-1:0])) : 1'b1);
    end
    // [update] core_upd_timer_interrupt_clears_tpend: Taking normal-world timer interrupt enters VECTOR with CAUSE_TIMER and clears tpend unless simultaneously kicked (catches interrupt-stays-pending)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_timer_interrupt_clears_tpend
        assert(_sva_past_6 ? (!ns && (ecause == 4'd9) && (pc == VECTOR[PCW-1:0]) && !tpend) : 1'b1);
    end
    // [update] core_upd_timer_counts_normal_only: Timer decrements exclusively on completed normal-world instructions (catches timer-counts-kernel)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_timer_counts_normal_only
        assert(_sva_past_7 ? (_sva_past_8 ? (timer == (_sva_past_9 - 32'd1)) : (timer == _sva_past_9)) : 1'b1);
    end
    // [update] core_upd_svc_and_eret: Normal SVC saves pc+1 in epc and enters secure world; ERET jumps to epc and enters normal world (catches svc-returns-to-itself, eret-stays-secure)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_svc_and_eret
        assert((_sva_past_10 ? (!ns && (ecause == 4'd8) && (epc == (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_11 ? (ns && (pc == _sva_past_12)) : 1'b1));
    end
    // [update] core_upd_mfs_mts_getu_setu: MFS CAUSE reads ecause, GETU/SETU cross world banks, and SECLIMIT requires FIXNUM tag (catches mfs-cause-wrong, getu-reads-secure, setu-writes-secure, seclimit-any-tag)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_mfs_mts_getu_setu
        assert((_sva_past_13 ? (regs[{1'b0, _sva_past_14}] == {4'd0, 56'd0, _sva_past_15}) : 1'b1) && (_sva_past_16 ? (regs[{1'b0, _sva_past_14}] == _sva_past_17) : 1'b1) && (_sva_past_18 ? (regs[{1'b1, _sva_past_14}] == _sva_past_19) : 1'b1) && (_sva_past_20 ? ((state == 4'd7) && (cause == 4'd1)) : 1'b1));
    end
    // [update] core_upd_wait_kick_boot: MTS WAIT pauses until tpend; KICK ignores self; BOOT only starts S_PARK cores (catches wait-does-not-wait, kick-interrupts-self, boot-restarts)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_wait_kick_boot
        assert((_sva_past_21 ? ((state == 4'd1) && (pc == _sva_past_4)) : 1'b1) && (_sva_past_22 ? !tpend : 1'b1) && (_sva_past_23 ? (state == _sva_past_24) : 1'b1));
    end
    // [update] core_upd_alu_and_immediates: LI/ADDI sign-extend, LSYM zero-extends, ADD/SUB/MUL check both fixnum tags and compute full 60-bit result (catches add-half-checked, sub-reversed, mul-59-bits, addi-unsigned, li-unsigned, lsym-signed)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_alu_and_immediates
        assert((_sva_past_25) ? ((_sva_past_26 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, {42{_sva_past_27}}, _sva_past_28}) : 1'b1) && (_sva_past_29 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd3, 42'd0, _sva_past_28}) : 1'b1) && (_sva_past_30 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_31}) : 1'b1) && (_sva_past_32 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_33}) : 1'b1) && (_sva_past_34 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_35}) : 1'b1) && (_sva_past_36 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_37}) : 1'b1)) : 1'b1);
    end
    // [update] core_upd_alu_tag_fault: ADD/SUB/MUL trap unless BOTH operands are TAG_FIXNUM (catches add-half-checked)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_alu_tag_fault
        assert(_sva_past_38 ? (_sva_past_3 ? (!ns && (ecause == 4'd1)) : ((state == 4'd7) && (cause == 4'd1))) : 1'b1);
    end
    // [update] core_upd_branches_and_jumps: JAL saves pc+1, JR requires TAG_CODE, BEQ/BNE compare full 64-bit word, BLT compares signed 60-bit fixnums, BTAG/BNTAG test tag (catches jal-saves-own-address, jr-any-tag, beq-ignores-tag, blt-unsigned, bntag-is-btag)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_branches_and_jumps
        assert((_sva_past_39 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd4, {(60-PCW){1'b0}}, (_sva_past_4 + 1'b1)}) : 1'b1) && (_sva_past_40 ? (_sva_past_3 ? (ecause == 4'd4) : (cause == 4'd4)) : 1'b1) && (_sva_past_41 ? (pc == ((_sva_past_42) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_44 ? (pc == (($signed(_sva_past_45) < $signed(_sva_past_46)) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_47 ? (pc == ((_sva_past_48) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1));
    end
    // [action] core_out_cell_ops_and_sec_check: CAR/CDR of NIL returns NIL, CDR/SETCDR set bit 0, normal-world SCONS deref faults CAUSE_PROT, and CONS checks reserve exclusively in normal world (catches car-nil-faults, cdr-reads-car, setcdr-writes-car, core-opens-secure-cells, reserve-ignored, reserve-for-everyone)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_out_cell_ops_and_sec_check
        assert((m_exec_go ? ((((m_op == 6'h0A) || (m_op == 6'h0B)) && (m_va[63:60] == 4'd2)) ? (fin && !trap && (rd_wdata == 64'h2000000000000000)) : 1'b1) && (((m_op == 6'h0B) && (m_va[63:60] == 4'd1) && !mem_fault) ? (mem_re && (mem_addr == (m_va[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && (((m_op == 6'h0D) && (m_vd[63:60] == 4'd1) && !mem_fault) ? (mem_we && (mem_addr == (m_vd[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && ((((m_op == 6'h0A) || (m_op == 6'h0B) || (m_op == 6'h20)) && ns && ((SEC_CHECK & 1) != 0) && (m_va[63:60] == 4'd5)) ? (trap && (trap_cause == 4'd5) && !mem_re) : 1'b1) && (((m_op == 6'h09) && !alloc_full && alloc_low) ? (ns ? (gc_start || (nstate == 4'd9)) : (!gc_start || gc_want)) : 1'b1) : 1'b1));
    end
    // [update] core_upd_read_barrier_and_xchg: S_LOAD diverts old-space pointers to S_BAR, and S_XW writes bar_hold into rd while writing old vd to memory (catches no-read-barrier, xchg-returns-new)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_read_barrier_and_xchg
        assert((_sva_past_49 ? ((state == 4'd8) && _sva_past_50 && !_sva_past_51) : 1'b1) && (_sva_past_52 ? (regs[{_sva_past_3, _sva_past_14}] == _sva_past_53) : 1'b1));
    end
    // [cover] core_cov_normal_retire: Cover: instruction retires in normal world after ERET
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_cov_normal_retire
        cover(retire && ns);
    end
    // [cover] core_cov_read_barrier_redirect: Cover: read barrier redirects old-space pointer in S_BAR
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_cov_read_barrier_redirect
        cover((state == 4'd8) && bar_done && retire);
    end
    // [cover] core_cov_xchg_complete: Cover: atomic XCHG completes write phase S_XW
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_cov_xchg_complete
        cover((state == 4'd11) && retire);
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !((state == ((CPU == 0) ? 4'd0 : 4'd10)) && !ns && (pc == {PCW{1'b0}}) && (seclimit == {1'b1, {PCW{1'b0}}}) && (regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000) && !tpend && (timer == 32'd0))) begin
        $display("ASSERTALL_FAIL core_rst_state at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000))) begin
        $display("ASSERTALL_FAIL core_inv_r0_always_nil at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((parked == (((state == 4'd1) && hold) || (state == 4'd10) || (state == 4'd6) || (state == 4'd7))) && (mem_lock == ((m_op == 6'h20) && ((state == 4'd2) || (state == 4'd8) || (state == 4'd11)))) && (gc_wish == (state == 4'd9)) && (halted == (state == 4'd6)) && (trapped == (state == 4'd7)) && (cur_pc == pc) && (world_ns == ns) && (reserve == reserve_r))) begin
        $display("ASSERTALL_FAIL core_out_status_ports at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(rom_addr == (fin ? (pc + 1'b1) : pc))) begin
        $display("ASSERTALL_FAIL core_out_rom_addr at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_2 ? (_sva_past_3 ? (!ns && (ecause == 4'd5) && (pc == VECTOR[PCW-1:0]) && (epc == _sva_past_4)) : ((state == 4'd7) && (cause == 4'd5))) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_fault_priority_code_world at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_5 ? (!ns && (ecause == 4'd6) && (pc == VECTOR[PCW-1:0])) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_fault_priority_priv at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_6 ? (!ns && (ecause == 4'd9) && (pc == VECTOR[PCW-1:0]) && !tpend) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_timer_interrupt_clears_tpend at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_7 ? (_sva_past_8 ? (timer == (_sva_past_9 - 32'd1)) : (timer == _sva_past_9)) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_timer_counts_normal_only at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_10 ? (!ns && (ecause == 4'd8) && (epc == (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_11 ? (ns && (pc == _sva_past_12)) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_svc_and_eret at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_13 ? (regs[{1'b0, _sva_past_14}] == {4'd0, 56'd0, _sva_past_15}) : 1'b1) && (_sva_past_16 ? (regs[{1'b0, _sva_past_14}] == _sva_past_17) : 1'b1) && (_sva_past_18 ? (regs[{1'b1, _sva_past_14}] == _sva_past_19) : 1'b1) && (_sva_past_20 ? ((state == 4'd7) && (cause == 4'd1)) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_mfs_mts_getu_setu at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_21 ? ((state == 4'd1) && (pc == _sva_past_4)) : 1'b1) && (_sva_past_22 ? !tpend : 1'b1) && (_sva_past_23 ? (state == _sva_past_24) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_wait_kick_boot at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_25) ? ((_sva_past_26 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, {42{_sva_past_27}}, _sva_past_28}) : 1'b1) && (_sva_past_29 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd3, 42'd0, _sva_past_28}) : 1'b1) && (_sva_past_30 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_31}) : 1'b1) && (_sva_past_32 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_33}) : 1'b1) && (_sva_past_34 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_35}) : 1'b1) && (_sva_past_36 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_37}) : 1'b1)) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_alu_and_immediates at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_38 ? (_sva_past_3 ? (!ns && (ecause == 4'd1)) : ((state == 4'd7) && (cause == 4'd1))) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_alu_tag_fault at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_39 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd4, {(60-PCW){1'b0}}, (_sva_past_4 + 1'b1)}) : 1'b1) && (_sva_past_40 ? (_sva_past_3 ? (ecause == 4'd4) : (cause == 4'd4)) : 1'b1) && (_sva_past_41 ? (pc == ((_sva_past_42) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_44 ? (pc == (($signed(_sva_past_45) < $signed(_sva_past_46)) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_47 ? (pc == ((_sva_past_48) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_branches_and_jumps at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((m_exec_go ? ((((m_op == 6'h0A) || (m_op == 6'h0B)) && (m_va[63:60] == 4'd2)) ? (fin && !trap && (rd_wdata == 64'h2000000000000000)) : 1'b1) && (((m_op == 6'h0B) && (m_va[63:60] == 4'd1) && !mem_fault) ? (mem_re && (mem_addr == (m_va[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && (((m_op == 6'h0D) && (m_vd[63:60] == 4'd1) && !mem_fault) ? (mem_we && (mem_addr == (m_vd[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && ((((m_op == 6'h0A) || (m_op == 6'h0B) || (m_op == 6'h20)) && ns && ((SEC_CHECK & 1) != 0) && (m_va[63:60] == 4'd5)) ? (trap && (trap_cause == 4'd5) && !mem_re) : 1'b1) && (((m_op == 6'h09) && !alloc_full && alloc_low) ? (ns ? (gc_start || (nstate == 4'd9)) : (!gc_start || gc_want)) : 1'b1) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_out_cell_ops_and_sec_check at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_49 ? ((state == 4'd8) && _sva_past_50 && !_sva_past_51) : 1'b1) && (_sva_past_52 ? (regs[{_sva_past_3, _sva_past_14}] == _sva_past_53) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_read_barrier_and_xchg at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_core) ====
