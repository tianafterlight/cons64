// Mechanically generated cluster-level bind file for `cons64_cache` (Section III.E).
// Checks in simulation/parent FV that real neighbours obey `cons64_cache`'s input assumptions.
bind cons64_cache cons64_cache_assumptions #(.LAW(LAW), .LW(LW), .SETS(SETS), .WAYS(WAYS), .LATENCY(LATENCY), .AS_ASSERT(1)) u_cons64_cache_cluster_assm (
    .clk(clk), .rst(rst), .u_req(u_req), .u_we(u_we), .u_laddr(u_laddr), .u_wmask(u_wmask), .u_wline(u_wline), .u_ack(u_ack), .u_rline(u_rline), .p_req(p_req), .p_laddr(p_laddr), .p_ack(p_ack), .d_req(d_req), .d_we(d_we), .d_laddr(d_laddr), .d_wline(d_wline), .d_ack(d_ack), .d_rline(d_rline), .st_acc(st_acc), .st_miss(st_miss), .st_pf(st_pf), .st_pf_used(st_pf_used)
);
