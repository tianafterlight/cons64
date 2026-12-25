// Mechanically generated cluster-level bind file for `cons64_top` (Section III.E).
// Checks in simulation/parent FV that real neighbours obey `cons64_top`'s input assumptions.
bind cons64_top cons64_top_assumptions #(.AW(AW), .PCW(PCW), .NCPU(NCPU), .LINEARIZE(LINEARIZE), .CONCURRENT(CONCURRENT), .GC_EAGER(GC_EAGER), .START_SHIFT(START_SHIFT), .VECTOR(VECTOR), .SEC_CHECK(SEC_CHECK), .CACHE(CACHE), .PREFETCH(PREFETCH), .AS_ASSERT(1)) u_cons64_top_cluster_assm (
    .clk(clk), .rst(rst), .halted(halted), .trapped(trapped), .cause(cause), .retire(retire), .gc_count(gc_count), .cells_copied(cells_copied), .gc_pause(gc_pause), .gc_done(gc_done), .l1_acc(l1_acc), .l1_miss(l1_miss), .l2_acc(l2_acc), .l2_miss(l2_miss), .l3_acc(l3_acc), .l3_miss(l3_miss), .pf_issued(pf_issued), .pf_used(pf_used), .out_valid(out_valid), .out_data(out_data), .world_ns(world_ns)
);
