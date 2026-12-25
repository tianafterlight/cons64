// Mechanically generated cluster-level bind file for `cons64_memsys` (Section III.E).
// Checks in simulation/parent FV that real neighbours obey `cons64_memsys`'s input assumptions.
bind cons64_memsys cons64_memsys_assumptions #(.AW(AW), .PCW(PCW), .CACHE(CACHE), .PREFETCH(PREFETCH), .LINE_WORDS(LINE_WORDS), .L1_SETS(L1_SETS), .L1_WAYS(L1_WAYS), .L2_SETS(L2_SETS), .L2_WAYS(L2_WAYS), .L2_LAT(L2_LAT), .L3_SETS(L3_SETS), .L3_WAYS(L3_WAYS), .L3_LAT(L3_LAT), .MEM_LAT(MEM_LAT), .PF_DIST(PF_DIST), .AS_ASSERT(1)) u_cons64_memsys_cluster_assm (
    .clk(clk), .rst(rst), .re(re), .we(we), .addr(addr), .wdata(wdata), .rdata(rdata), .stall(stall), .is_gc(is_gc), .pc(pc), .l1_acc(l1_acc), .l1_miss(l1_miss), .l2_acc(l2_acc), .l2_miss(l2_miss), .l3_acc(l3_acc), .l3_miss(l3_miss), .pf_issued(pf_issued), .pf_used(pf_used)
);
