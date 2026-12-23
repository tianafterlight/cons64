// cons64 top level: core + collector + heap memory system + code ROM.
`include "cons64_defs.vh"

module cons64_top #(
    parameter AW         = 12,   // heap = 2^AW words, split into two semispaces
    parameter PCW        = 14,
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
    output wire        halted,
    output wire        trapped,
    output wire [3:0]  cause,
    output wire        retire,        // pulses once per completed instruction
    output wire [31:0] gc_count,
    output wire [31:0] cells_copied,
    output wire        gc_pause,      // the processor is waiting for the collector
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
    // console: one word each time the kernel executes OUT
    output wire        out_valid,
    output wire [63:0] out_data,
    output wire        world_ns       // 1 while in the normal world
);
    // The core and the collector share the heap's one port. Each has its own
    // stall: whichever is not being served holds still, with its instruction
    // register, and keeps asking.
    wire mem_stall;                   // the heap has not accepted this request
    wire c_stall, g_stall;

    // ---- code ROM ----
    reg  [31:0]    rom [0:(1<<PCW)-1];
    reg  [31:0]    rom_q;
    wire [PCW-1:0] rom_addr;
    initial if (ROM_FILE != "") $readmemh(ROM_FILE, rom);
    always @(posedge clk) if (!c_stall) rom_q <= rom[rom_addr];

    wire [63:0]    mem_rdata;
    wire [AW-1:0]  c_addr, g_addr, alloc_ptr;
    wire           c_re, c_we, g_re, g_we;
    wire [63:0]    c_wdata, g_wdata;
    wire           alloc_full, alloc_bump;
    wire           gc_start, gc_full, gc_idle, gc_go, gc_want, gc_slow;
    wire           gc_space, gc_waiting, g_lock;
    wire           bar_req, bar_done;
    wire [63:0]    bar_word, bar_res;
    wire [5:0]     root_idx;
    wire [63:0]    root_rdata, root_wdata;
    wire           root_we;
    wire [PCW-1:0] cur_pc;
    wire           c_alloc, c_sec, g_alloc, g_sec, alloc_low;
    wire [AW-1:0]  reserve, ulive;

    // ---- secure memory ----
    // One bit per cell says whether the cell belongs to the secure world.
    // The bit is written when the cell is created, by SCONS or CONS or by
    // the collector moving it, and at no other time. Every other request is
    // checked against it: the normal world gets a fault, and the request
    // never reaches the caches or the RAM. This repeats, at the memory, the
    // check the core already makes on the pointer's tag.
    reg  sec_map [0:(1<<(AW-1))-1];
    wire [AW-2:0] c_cell    = c_addr[AW-1:1];
    wire          mem_fault = ((SEC_CHECK & 2) != 0) && world_ns &&
                              (c_re || c_we) && !c_alloc && sec_map[c_cell];

    // The core's request goes ahead of the collector's, except in the two
    // cycles of a step where the collector still needs the word it has just
    // read to stay on the read-data lines (`g_lock`).
    wire          c_rq    = (c_re || c_we) && !mem_fault;
    wire          g_rq    = g_re || g_we;
    wire          c_own   = c_rq && !g_lock;
    wire [AW-1:0] m_addr  = c_own ? c_addr  : g_addr;
    wire          m_re    = c_own ? c_re    : g_re;
    wire          m_we    = c_own ? c_we    : g_we;
    wire [63:0]   m_wdata = c_own ? c_wdata : g_wdata;
    wire          m_alloc = c_own ? c_alloc : g_alloc;
    wire          m_sec   = c_own ? c_sec   : g_sec;
    assign c_stall  = c_rq && (g_lock || mem_stall);
    assign g_stall  = g_rq && (c_own || mem_stall);
    assign gc_pause = gc_waiting || (c_rq && g_lock);

    integer si;
    initial for (si = 0; si < (1 << (AW-1)); si = si + 1) sec_map[si] = 1'b0;
    always @(posedge clk)
        if (!mem_stall && m_we && m_alloc) sec_map[m_addr[AW-1:1]] <= m_sec;

    cons64_core #(.AW(AW), .PCW(PCW), .VECTOR(VECTOR), .SEC_CHECK(SEC_CHECK)) core (
        .clk(clk), .rst(rst),
        .rom_addr(rom_addr), .rom_q(rom_q),
        .stall(c_stall),
        .mem_addr(c_addr), .mem_re(c_re), .mem_we(c_we), .mem_wdata(c_wdata),
        .mem_rdata(mem_rdata),
        .mem_alloc(c_alloc), .mem_sec(c_sec), .mem_fault(mem_fault),
        .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low),
        .ulive(ulive), .reserve(reserve), .alloc_bump(alloc_bump),
        .gc_start(gc_start), .gc_full(gc_full), .gc_idle(gc_idle),
        .gc_go(gc_go), .gc_want(gc_want), .gc_slow(gc_slow), .gc_space(gc_space),
        .gc_waiting(gc_waiting),
        .bar_req(bar_req), .bar_word(bar_word),
        .bar_done(bar_done), .bar_res(bar_res),
        .root_idx(root_idx), .root_rdata(root_rdata),
        .root_we(root_we), .root_wdata(root_wdata),
        .halted(halted), .trapped(trapped), .cause(cause), .retire(retire),
        .cur_pc(cur_pc), .world_ns(world_ns),
        .out_valid(out_valid), .out_data(out_data)
    );

    cons64_gc #(.AW(AW), .LINEARIZE(LINEARIZE), .CONCURRENT(CONCURRENT),
                .GC_EAGER(GC_EAGER), .START_SHIFT(START_SHIFT)) gc (
        .clk(clk), .rst(rst),
        .start(gc_start), .start_full(gc_full), .idle(gc_idle),
        .go(gc_go), .done(gc_done), .lock(g_lock),
        .core_we(c_own && c_we && !mem_stall), .core_addr(c_addr),
        .bar_req(bar_req), .bar_word(bar_word),
        .bar_done(bar_done), .bar_res(bar_res), .cur_space(gc_space),
        .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low),
        .want(gc_want), .slow(gc_slow),
        .ulive(ulive), .reserve(reserve), .alloc_bump(alloc_bump),
        .alloc_mid(c_alloc), .core_stall(c_stall),
        .stall(g_stall),
        .mem_addr(g_addr), .mem_re(g_re), .mem_we(g_we), .mem_wdata(g_wdata),
        .mem_rdata(mem_rdata),
        .mem_alloc(g_alloc), .mem_sec(g_sec),
        .root_idx(root_idx), .root_rdata(root_rdata),
        .root_we(root_we), .root_wdata(root_wdata),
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
        .is_gc(!c_own), .pc(cur_pc),
        .l1_acc(l1_acc), .l1_miss(l1_miss),
        .l2_acc(l2_acc), .l2_miss(l2_miss),
        .l3_acc(l3_acc), .l3_miss(l3_miss),
        .pf_issued(pf_issued), .pf_used(pf_used)
    );
endmodule
