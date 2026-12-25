// Mechanically generated cluster-level bind file for `cons64_stride` (Section III.E).
// Checks in simulation/parent FV that real neighbours obey `cons64_stride`'s input assumptions.
bind cons64_stride cons64_stride_assumptions #(.AW(AW), .PCW(PCW), .LINE_WORDS(LINE_WORDS), .ENTRIES(ENTRIES), .DIST(DIST), .AS_ASSERT(1)) u_cons64_stride_cluster_assm (
    .clk(clk), .rst(rst), .obs(obs), .obs_gc(obs_gc), .obs_we(obs_we), .obs_pc(obs_pc), .obs_addr(obs_addr), .pf_valid(pf_valid), .pf_addr(pf_addr), .pf_ack(pf_ack)
);
