// cons64 top level: core + collector + heap memory system + code ROM.
`include "cons64_defs.vh"

module cons64_top #(
    parameter AW         = 12,   // heap = 2^AW words, split into two semispaces
    parameter PCW        = 14,
    parameter LINEARIZE  = 1,
    parameter ROM_FILE   = "",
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
    // cache counters, all zero when CACHE = 0
    output wire [31:0] l1_acc,
    output wire [31:0] l1_miss,
    output wire [31:0] l2_acc,
    output wire [31:0] l2_miss,
    output wire [31:0] l3_acc,
    output wire [31:0] l3_miss,
    output wire [31:0] pf_issued,
    output wire [31:0] pf_used
);
    // While the heap has not accepted a request, everything holds still:
    // the core, the collector and the instruction register.
    wire stall;

    // ---- code ROM ----
    reg  [31:0]    rom [0:(1<<PCW)-1];
    reg  [31:0]    rom_q;
    wire [PCW-1:0] rom_addr;
    initial if (ROM_FILE != "") $readmemh(ROM_FILE, rom);
    always @(posedge clk) if (!stall) rom_q <= rom[rom_addr];

    wire [63:0]    mem_rdata;
    wire [AW-1:0]  c_addr, g_addr, alloc_ptr;
    wire           c_re, c_we, g_re, g_we;
    wire [63:0]    c_wdata, g_wdata;
    wire           alloc_full, alloc_bump;
    wire           gc_start, gc_busy, gc_done;
    wire [3:0]     root_idx;
    wire [63:0]    root_rdata, root_wdata;
    wire           root_we;
    wire [PCW-1:0] cur_pc;

    // The collector owns the memory port while it runs.
    wire [AW-1:0] m_addr  = gc_busy ? g_addr  : c_addr;
    wire          m_re    = gc_busy ? g_re    : c_re;
    wire          m_we    = gc_busy ? g_we    : c_we;
    wire [63:0]   m_wdata = gc_busy ? g_wdata : c_wdata;

    cons64_core #(.AW(AW), .PCW(PCW)) core (
        .clk(clk), .rst(rst),
        .rom_addr(rom_addr), .rom_q(rom_q),
        .stall(stall),
        .mem_addr(c_addr), .mem_re(c_re), .mem_we(c_we), .mem_wdata(c_wdata),
        .mem_rdata(mem_rdata),
        .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_bump(alloc_bump),
        .gc_start(gc_start), .gc_done(gc_done),
        .root_idx(root_idx), .root_rdata(root_rdata),
        .root_we(root_we), .root_wdata(root_wdata),
        .halted(halted), .trapped(trapped), .cause(cause), .retire(retire),
        .cur_pc(cur_pc)
    );

    cons64_gc #(.AW(AW), .LINEARIZE(LINEARIZE)) gc (
        .clk(clk), .rst(rst),
        .start(gc_start), .busy(gc_busy), .done(gc_done),
        .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_bump(alloc_bump),
        .stall(stall),
        .mem_addr(g_addr), .mem_re(g_re), .mem_we(g_we), .mem_wdata(g_wdata),
        .mem_rdata(mem_rdata),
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
        .rdata(mem_rdata), .stall(stall),
        .is_gc(gc_busy), .pc(cur_pc),
        .l1_acc(l1_acc), .l1_miss(l1_miss),
        .l2_acc(l2_acc), .l2_miss(l2_miss),
        .l3_acc(l3_acc), .l3_miss(l3_miss),
        .pf_issued(pf_issued), .pf_used(pf_used)
    );
endmodule
