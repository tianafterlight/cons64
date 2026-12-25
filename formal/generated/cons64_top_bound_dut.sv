// cons64 top level: NCPU cores + collector + heap memory system + code ROM.
//
// The cores share everything that is memory: one code ROM, one heap, one
// collector, one set of caches. Each has its own registers. What keeps them
// out of each other's way is all in this file:
//
//   - The heap has one port. Each cycle it serves one request: a core's, in
//     turn, or the collector's.
//   - A cell is created by two writes. From a core's first to its second, no
//     other core may begin one.
//   - XCHG reads a word and writes it. From the read to the write, no other
//     core is served at all.
//   - A collection starts with every core between two instructions. The core
//     that asks for one waits until the others have got there and stopped,
//     and they stay stopped until the collector lets the program go on: at
//     the end of a full collection, or once the roots of a background one
//     have been redirected.
//   - Cores that ask for a collection in the same cycle get theirs in turn,
//     and one that has been waiting for the collector to be free is not
//     overtaken by one that arrives as it becomes free.
//   - HALT, or a fault in the secure world, on any core stops them all.
`include "cons64_defs.vh"

module cons64_top #(
    parameter AW         = 12,   // heap = 2^AW words, split into two semispaces
    parameter PCW        = 14,
    parameter NCPU       = 1,    // processors, 1 to 8
    parameter LINEARIZE  = 1,
    parameter CONCURRENT = 1,    // 0 = the collector always stops the processor
    parameter GC_EAGER   = 0,    // testing only; see cons64_gc.v
    parameter START_SHIFT = 2,   // when a background collection starts; see cons64_gc.v
    parameter ROM_FILE   = "",
    parameter VECTOR     = 1,    // where the normal world enters the secure world
    parameter SEC_CHECK  = 3,    // testing only; see cons64_core.v
    // heap memory system; see cons64_memsys.v
    parameter CACHE      = 1,    // 0 = ideal one-cycle heap, no caches
    parameter PREFETCH   = 1,    // 0 = caches without the stride predictor
    parameter LINE_WORDS = 8,
    parameter L1_SETS    = 4,
    parameter L1_WAYS    = 2,
    parameter L2_SETS    = 16,
    parameter L2_WAYS    = 2,
    parameter L2_LAT     = 2,
    parameter L3_SETS    = 64,
    parameter L3_WAYS    = 2,
    parameter L3_LAT     = 6,
    parameter MEM_LAT    = 30,
    parameter PF_DIST    = 2
) (
    input  wire        clk,
    input  wire        rst,
    output wire        halted,        // some core executed HALT
    output wire        trapped,       // some core faulted in the secure world
    output wire [3:0]  cause,         // ... the lowest-numbered such core's reason
    output wire [NCPU-1:0] retire,    // per core: an instruction completed
    output wire [31:0] gc_count,
    output wire [31:0] cells_copied,
    output wire [NCPU-1:0] gc_pause,  // per core: waiting for the collector
    output wire        gc_done,       // a collection ends this cycle
    // cache counters, all zero when CACHE = 0
    output wire [31:0] l1_acc,
    output wire [31:0] l1_miss,
    output wire [31:0] l2_acc,
    output wire [31:0] l2_miss,
    output wire [31:0] l3_acc,
    output wire [31:0] l3_miss,
    output wire [31:0] pf_issued,
    output wire [31:0] pf_used,
    // console, per core: one word each time the kernel executes OUT
    output wire [NCPU-1:0]    out_valid,
    output wire [64*NCPU-1:0] out_data,
    output wire [NCPU-1:0]    world_ns   // per core: 1 while in the normal world
);
    localparam CW = (NCPU > 1) ? $clog2(NCPU) : 1;

    wire mem_stall;                   // the heap has not accepted this request
    wire g_stall;

    // ---- code ROM: one memory, a read port for each core ----
    reg  [31:0]    rom [0:(1<<PCW)-1];
    initial if (ROM_FILE != "") $readmemh(ROM_FILE, rom);

    // ---- per core ----
    wire [NCPU-1:0]     c_stall;
    wire [AW*NCPU-1:0]  c_addr;
    wire [NCPU-1:0]     c_re, c_we, c_alloc, c_sec, c_lock;
    wire [64*NCPU-1:0]  c_wdata;
    wire [NCPU-1:0]     mem_fault;
    wire [NCPU-1:0]     alloc_bump;
    wire [NCPU-1:0]     gc_start, gc_full, gc_ack, gc_waiting, gc_wish;
    wire [NCPU-1:0]     bar_req, bar_done;
    wire [64*NCPU-1:0]  bar_word;
    wire [64*NCPU-1:0]  root_rdata;
    wire [NCPU-1:0]     root_we;
    wire [NCPU-1:0]     hold, parked;
    wire [NCPU-1:0]     c_halted, c_trapped;
    wire [4*NCPU-1:0]   c_cause;
    wire [PCW*NCPU-1:0] cur_pc;
    wire [NCPU-1:0]     spw_we;
    wire [4*NCPU-1:0]   spw_idx;
    wire [64*NCPU-1:0]  spw_data;
    wire [AW*NCPU-1:0]  c_reserve;     // every core's copy; they are all the same

    // ---- shared ----
    wire [63:0]    mem_rdata;
    wire [AW-1:0]  g_addr, alloc_ptr;
    wire           g_re, g_we, g_alloc, g_sec, g_lock;
    wire [63:0]    g_wdata;
    wire           alloc_full, alloc_low;
    wire           gc_idle, gc_go, gc_want, gc_slow, gc_space;
    wire           g_bar_take, g_bar_done;
    wire [63:0]    bar_res;
    wire [CW-1:0]  root_cpu;
    wire [5:0]     root_idx;
    wire [63:0]    root_wdata;
    wire           g_root_we;
    wire [AW-1:0]  ulive;

    // The lowest-numbered core with its bit set.
    function [CW-1:0] lowest;
        input [NCPU-1:0] v;
        integer n;
        begin
            lowest = {CW{1'b0}};
            for (n = NCPU - 1; n >= 0; n = n - 1)
                if (v[n]) lowest = n[CW-1:0];
        end
    endfunction

    // ---- secure memory ----
    // One bit per cell says whether the cell belongs to the secure world.
    // The bit is written when the cell is created, by SCONS or CONS or by
    // the collector moving it, and at no other time. Every other request is
    // checked against it: the normal world gets a fault, and the request
    // never reaches the caches or the RAM. This repeats, at the memory, the
    // check the core already makes on the pointer's tag.
    reg  sec_map [0:(1<<(AW-1))-1];

    // ---- who gets the heap this cycle ----
    // A core's request goes ahead of the collector's, except in the two
    // cycles of a step where the collector still needs the word it has just
    // read to stay on the read-data lines (`g_lock`), and except while some
    // core is waiting for the collector: with several cores, the ones that
    // are not waiting could otherwise keep it from ever finishing.
    // Among the cores it is round robin, from the one after the last served.
    reg  [CW-1:0]   rr;
    reg             alloc_busy;       // a core is between the two writes of a cell
    reg  [CW-1:0]   alloc_owner;
    wire [NCPU-1:0] c_rq, elig;
    wire            lock_any  = |c_lock;
    wire            g_rq      = g_re || g_we;
    wire            g_first   = g_lock || (g_rq && (|gc_waiting));
    wire            c_any     = (|elig) && !g_first;

    reg [CW-1:0] sel;
    integer p;
    always @* begin
        sel = lowest(elig);
        for (p = NCPU - 1; p >= 0; p = p - 1)
            if (elig[p] && (p[CW-1:0] > rr)) sel = p[CW-1:0];
    end

    wire [AW-1:0] m_addr  = c_any ? c_addr[AW*sel +: AW]   : g_addr;
    wire          m_re    = c_any ? c_re[sel]              : g_re;
    wire          m_we    = c_any ? c_we[sel]              : g_we;
    wire [63:0]   m_wdata = c_any ? c_wdata[64*sel +: 64]  : g_wdata;
    wire          m_alloc = c_any ? c_alloc[sel]           : g_alloc;
    wire          m_sec   = c_any ? c_sec[sel]             : g_sec;
    wire [PCW-1:0] sel_pc = cur_pc[PCW*sel +: PCW];
    // The stride predictor follows streams by program counter; two cores at
    // the same address are two streams.
    wire [PCW-1:0] m_pc   = sel_pc ^ {{(PCW-CW-2){1'b0}}, sel, 2'b00};
    assign g_stall = g_rq && (c_any || mem_stall);

    wire first_acc = c_any && m_we && m_alloc && !mem_stall && !alloc_bump[sel];
    wire bump_any  = |(alloc_bump & ~c_stall);

    integer si;
    initial for (si = 0; si < (1 << (AW-1)); si = si + 1) sec_map[si] = 1'b0;
    always @(posedge clk) begin
        if (!mem_stall && m_we && m_alloc) sec_map[m_addr[AW-1:1]] <= m_sec;
        if (rst) begin
            rr          <= {CW{1'b0}};
            alloc_busy  <= 1'b0;
            alloc_owner <= {CW{1'b0}};
        end else begin
            if (c_any && !mem_stall) rr <= sel;
            if (bump_any) alloc_busy <= 1'b0;
            else if (first_acc) begin
                alloc_busy  <= 1'b1;
                alloc_owner <= sel;
            end
        end
    end

    // ---- starting a collection ----
    // C_IDLE: nobody has asked. C_STOP: `cinit` has asked and the others are
    // on their way to the end of their instructions. C_RUN: the collector is
    // running with the others stopped. A core that asks while every other
    // core is already stopped (not started yet, say) gets its collection at
    // once, as a single core always does.
    //
    // Two rules keep one core from being kept waiting by the others for
    // ever. Of several that ask in one cycle, the one chosen is the next in
    // order after the core that was served last (tests/mp_gc_turn.s). And a
    // core that found the collector busy takes a cycle, once it is free, to
    // come back and ask (`gc_wish`); nobody's request is taken in that
    // cycle, or a core that asks the moment the collector is free, every
    // time, would always be ahead of it. The second rule is a precaution:
    // no test has needed it yet.
    localparam C_IDLE = 2'd0, C_STOP = 2'd1, C_RUN = 2'd2;
    reg  [1:0]      cst;
    reg  [CW-1:0]   cinit;
    reg  [CW-1:0]   gc_last;          // whose collection ran last
    wire            stop_all = (|c_halted) || (|c_trapped);
    wire            wish_any = |gc_wish;
    reg  [CW-1:0]   req_next;
    integer q;
    always @* begin
        req_next = lowest(gc_start);
        for (q = NCPU - 1; q >= 0; q = q - 1)
            if (gc_start[q] && (q[CW-1:0] > gc_last)) req_next = q[CW-1:0];
    end
    wire [CW-1:0]   asker    = (cst == C_IDLE) ? req_next : cinit;
    wire [NCPU-1:0] asker_1h = {{(NCPU-1){1'b0}}, 1'b1} << asker;
    wire            all_parked = &(parked | asker_1h);
    wire            start_now  = (cst != C_RUN) && gc_start[asker] && all_parked && !wish_any;
    assign gc_ack = start_now ? asker_1h : {NCPU{1'b0}};
    assign hold   = {NCPU{stop_all}} |
                    ((cst == C_IDLE) ? {NCPU{1'b0}} : ~({{(NCPU-1){1'b0}}, 1'b1} << cinit));

    always @(posedge clk) begin
        if (rst) begin
            cst     <= C_IDLE;
            cinit   <= {CW{1'b0}};
            gc_last <= {CW{1'b0}};
        end else begin
            if (start_now) gc_last <= asker;
            case (cst)
            C_IDLE: if ((|gc_start) && !wish_any) begin
                        cinit <= req_next;
                        cst   <= start_now ? C_RUN : C_STOP;
                    end
            C_STOP: if (!gc_start[cinit]) cst <= C_IDLE;
                    else if (start_now)   cst <= C_RUN;
            C_RUN:  if (gc_go) cst <= C_IDLE;
            default: cst <= C_IDLE;
            endcase
        end
    end

    // ---- the read barrier serves one core at a time ----
    reg  [CW-1:0] bar_owner;
    wire [CW-1:0] bar_pick = lowest(bar_req);
    always @(posedge clk) begin
        if (rst) bar_owner <= {CW{1'b0}};
        else if (g_bar_take) bar_owner <= bar_pick;
    end

    genvar gi;
    generate
    for (gi = 0; gi < NCPU; gi = gi + 1) begin : g_cpu
        localparam [CW-1:0] ME = gi;
        reg  [31:0]    rom_q;
        wire [PCW-1:0] rom_addr;
        always @(posedge clk) if (!c_stall[gi]) rom_q <= rom[rom_addr];

        wire [AW-2:0] cidx = c_addr[AW*gi + 1 +: AW-1];
        assign mem_fault[gi] = ((SEC_CHECK & 2) != 0) && world_ns[gi] &&
                               (c_re[gi] || c_we[gi]) && !c_alloc[gi] && sec_map[cidx];
        assign c_rq[gi]  = (c_re[gi] || c_we[gi]) && !mem_fault[gi];
        assign elig[gi]  = c_rq[gi] &&
                           !(lock_any && !c_lock[gi]) &&
                           !(c_alloc[gi] && alloc_busy && (alloc_owner != ME));
        wire own = c_any && (sel == ME);
        assign c_stall[gi]  = c_rq[gi] && !(own && !mem_stall);
        assign gc_pause[gi] = gc_waiting[gi] || (c_rq[gi] && g_lock);
        assign bar_done[gi] = g_bar_done && (bar_owner == ME);
        assign root_we[gi]  = g_root_we && (root_idx[5] || (root_cpu == ME));

        cons64_core #(.AW(AW), .PCW(PCW), .CPU(gi), .NCPU(NCPU),
                      .VECTOR(VECTOR), .SEC_CHECK(SEC_CHECK)) core (
            .clk(clk), .rst(rst),
            .rom_addr(rom_addr), .rom_q(rom_q),
            .stall(c_stall[gi]),
            .mem_addr(c_addr[AW*gi +: AW]), .mem_re(c_re[gi]), .mem_we(c_we[gi]),
            .mem_wdata(c_wdata[64*gi +: 64]), .mem_rdata(mem_rdata),
            .mem_alloc(c_alloc[gi]), .mem_sec(c_sec[gi]), .mem_fault(mem_fault[gi]),
            .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low),
            .ulive(ulive), .reserve(c_reserve[AW*gi +: AW]), .alloc_bump(alloc_bump[gi]),
            .gc_start(gc_start[gi]), .gc_full(gc_full[gi]), .gc_ack(gc_ack[gi]),
            .gc_idle(gc_idle), .gc_go(gc_go), .gc_want(gc_want), .gc_slow(gc_slow),
            .gc_space(gc_space), .gc_waiting(gc_waiting[gi]), .gc_wish(gc_wish[gi]),
            .bar_req(bar_req[gi]), .bar_word(bar_word[64*gi +: 64]),
            .bar_done(bar_done[gi]), .bar_res(bar_res),
            .hold(hold[gi]), .parked(parked[gi]), .mem_lock(c_lock[gi]),
            .spw_we(spw_we[gi]), .spw_idx(spw_idx[4*gi +: 4]),
            .spw_data(spw_data[64*gi +: 64]),
            .spi_we(spw_we), .spi_idx(spw_idx), .spi_data(spw_data),
            .root_idx(root_idx), .root_rdata(root_rdata[64*gi +: 64]),
            .root_we(root_we[gi]), .root_wdata(root_wdata),
            .halted(c_halted[gi]), .trapped(c_trapped[gi]),
            .cause(c_cause[4*gi +: 4]), .retire(retire[gi]),
            .cur_pc(cur_pc[PCW*gi +: PCW]), .world_ns(world_ns[gi]),
            .out_valid(out_valid[gi]), .out_data(out_data[64*gi +: 64])
        );
    end
    endgenerate

    assign halted  = |c_halted;
    assign trapped = |c_trapped;
    assign cause   = c_cause[4*lowest(c_trapped) +: 4];

    cons64_gc #(.AW(AW), .NCPU(NCPU), .LINEARIZE(LINEARIZE), .CONCURRENT(CONCURRENT),
                .GC_EAGER(GC_EAGER), .START_SHIFT(START_SHIFT)) gc (
        .clk(clk), .rst(rst),
        .start(start_now), .start_full(gc_full[asker]), .start_cpu(asker),
        .idle(gc_idle),
        .go(gc_go), .done(gc_done), .lock(g_lock),
        .core_we(c_any && m_we && !mem_stall), .core_addr(m_addr),
        .bar_req(|bar_req), .bar_word(bar_word[64*bar_pick +: 64]),
        .bar_take(g_bar_take), .bar_done(g_bar_done), .bar_res(bar_res),
        .cur_space(gc_space),
        .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low),
        .want(gc_want), .slow(gc_slow),
        .ulive(ulive), .reserve(c_reserve[AW-1:0]), .alloc_bump(bump_any),
        .alloc_mid(|c_alloc), .core_stall(1'b0),
        .stall(g_stall),
        .mem_addr(g_addr), .mem_re(g_re), .mem_we(g_we), .mem_wdata(g_wdata),
        .mem_rdata(mem_rdata),
        .mem_alloc(g_alloc), .mem_sec(g_sec),
        .root_cpu(root_cpu), .root_idx(root_idx),
        .root_rdata(root_rdata[64*root_cpu +: 64]),
        .root_we(g_root_we), .root_wdata(root_wdata),
        .gc_count(gc_count), .cells_copied(cells_copied)
    );

    cons64_memsys #(
        .AW(AW), .PCW(PCW), .CACHE(CACHE), .PREFETCH(PREFETCH),
        .LINE_WORDS(LINE_WORDS),
        .L1_SETS(L1_SETS), .L1_WAYS(L1_WAYS),
        .L2_SETS(L2_SETS), .L2_WAYS(L2_WAYS), .L2_LAT(L2_LAT),
        .L3_SETS(L3_SETS), .L3_WAYS(L3_WAYS), .L3_LAT(L3_LAT),
        .MEM_LAT(MEM_LAT), .PF_DIST(PF_DIST)
    ) memsys (
        .clk(clk), .rst(rst),
        .re(m_re), .we(m_we), .addr(m_addr), .wdata(m_wdata),
        .rdata(mem_rdata), .stall(mem_stall),
        .is_gc(!c_any), .pc(m_pc),
        .l1_acc(l1_acc), .l1_miss(l1_miss),
        .l2_acc(l2_acc), .l2_miss(l2_miss),
        .l3_acc(l3_acc), .l3_miss(l3_miss),
        .pf_issued(pf_issued), .pf_used(pf_used)
    );
    generate
    if (NCPU > 1) begin : g_spare
        wire unused = &{1'b0, c_reserve[AW*NCPU-1:AW]};
    end
    endgenerate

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

endmodule
