// Stride predictor for heap accesses.
//
// It watches the address of every heap access, grouped into streams, and
// remembers the step between one access of a stream and the next. When the
// same step has repeated, it asks L1 to fetch the line that the stream will
// reach DIST steps from now.
//
// Streams:
//   - each CAR/CDR instruction is its own stream, keyed by its address in
//     the program. A loop that walks a list reads one cell per iteration, so
//     once the collector has laid the list out in order the step is one cell.
//   - all heap writes by the program form one stream. Almost all of them are
//     CONS filling the next free cell, so this stream follows the allocation
//     pointer, whichever instruction is allocating.
//   - the collector's reads and writes are four streams, one for reads and
//     one for writes in each half of the heap. It scans and allocates in
//     address order.
//
// A step shorter than a line is rounded up to a line, so the prediction
// always lands on a line other than the one being used.
module cons64_stride #(
    parameter AW         = 12,
    parameter PCW        = 14,
    parameter LINE_WORDS = 8,
    parameter ENTRIES    = 16,   // table slots for CAR/CDR instructions
    parameter DIST       = 2     // how many steps ahead to fetch
) (
    input  wire           clk,
    input  wire           rst,
    // one completed heap access
    input  wire           obs,
    input  wire           obs_gc,
    input  wire           obs_we,
    input  wire [PCW-1:0] obs_pc,
    input  wire [AW-1:0]  obs_addr,
    // the line to fetch next, held until L1 takes it or a newer one replaces it
    output reg            pf_valid,
    output reg  [AW-1:0]  pf_addr,
    input  wire           pf_ack
);
    localparam EB = $clog2(ENTRIES);
    localparam NT = ENTRIES + 5;         // plus the five fixed streams
    localparam XB = $clog2(NT);

    localparam [XB-1:0] X_WRITE = ENTRIES;
    localparam [XB-1:0] X_GC    = ENTRIES + 1;
    localparam [AW-1:0] LWA     = LINE_WORDS;
    localparam [AW-1:0] DISTA   = DIST;

    reg            e_valid  [0:NT-1];
    reg [PCW-1:0]  e_tag    [0:NT-1];
    reg [AW-1:0]   e_last   [0:NT-1];
    reg [AW-1:0]   e_stride [0:NT-1];
    reg [1:0]      e_conf   [0:NT-1];

    wire by_pc = !obs_gc && !obs_we;
    wire [XB-1:0] gc_slot = X_GC + {{(XB-2){1'b0}}, obs_we, obs_addr[AW-1]};
    wire [XB-1:0] idx = by_pc  ? {{(XB-EB){1'b0}}, obs_pc[EB-1:0]} :
                        obs_gc ? gc_slot : X_WRITE;
    wire [PCW-1:0] tg = by_pc ? obs_pc : {PCW{1'b0}};

    wire          match  = e_valid[idx] && (e_tag[idx] == tg);
    wire [AW-1:0] stride = e_stride[idx];
    wire [1:0]    conf   = e_conf[idx];
    wire [AW-1:0] d      = obs_addr - e_last[idx];
    wire          moved  = (d != {AW{1'b0}});
    wire          same   = (d == stride);
    wire [1:0]    nconf  = same ? ((conf == 2'd3) ? 2'd3 : conf + 2'd1)
                                : ((conf == 2'd0) ? 2'd0 : conf - 2'd1);

    wire          neg    = d[AW-1];
    wire [AW-1:0] absd   = neg ? (~d + 1'b1) : d;
    wire [AW-1:0] step   = (absd < LWA) ? (neg ? (~LWA + 1'b1) : LWA) : d;
    wire [AW-1:0] target = obs_addr + step * DISTA;

    // Fire only on a repeated step, and never across the two halves of the heap.
    wire fire = obs && match && moved && same && (nconf >= 2'd2) &&
                (target[AW-1] == obs_addr[AW-1]);

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            pf_valid <= 1'b0;
            pf_addr  <= {AW{1'b0}};
            for (i = 0; i < NT; i = i + 1) begin
                e_valid[i]  <= 1'b0;
                e_tag[i]    <= {PCW{1'b0}};
                e_last[i]   <= {AW{1'b0}};
                e_stride[i] <= {AW{1'b0}};
                e_conf[i]   <= 2'd0;
            end
        end else begin
            if (pf_ack) pf_valid <= 1'b0;
            if (obs) begin
                if (!match) begin
                    e_valid[idx]  <= 1'b1;
                    e_tag[idx]    <= tg;
                    e_last[idx]   <= obs_addr;
                    e_stride[idx] <= {AW{1'b0}};
                    e_conf[idx]   <= 2'd0;
                end else if (moved) begin
                    e_last[idx] <= obs_addr;
                    e_conf[idx] <= nconf;
                    if (!same && (conf <= 2'd1)) e_stride[idx] <= d;
                end
            end
            if (fire) begin
                pf_valid <= 1'b1;
                pf_addr  <= target;
            end
        end
    end

    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_stride) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire m_by_pc = (!obs_gc && !obs_we);
    wire [(4)-1:0] m_idx = m_by_pc ? {2'b00, obs_pc[1:0]} : (obs_gc ? (4'd5 + {2'b00, obs_we, obs_addr[AW-1]}) : 4'd4);
    wire [(PCW)-1:0] m_tg = m_by_pc ? obs_pc : {PCW{1'b0}};
    wire m_cur_valid = e_valid[m_idx];
    wire [(PCW)-1:0] m_cur_tag = e_tag[m_idx];
    wire [(AW)-1:0] m_cur_last = e_last[m_idx];
    wire [(AW)-1:0] m_cur_stride = e_stride[m_idx];
    wire [(2)-1:0] m_cur_conf = e_conf[m_idx];
    wire m_match = m_cur_valid && (m_cur_tag == m_tg);
    wire [(AW)-1:0] m_d = obs_addr - m_cur_last;
    wire m_moved = m_d != {AW{1'b0}};
    wire m_same = m_d == m_cur_stride;
    wire [(2)-1:0] m_nconf = m_same ? ((m_cur_conf == 2'd3) ? 2'd3 : (m_cur_conf + 2'd1)) : ((m_cur_conf == 2'd0) ? 2'd0 : (m_cur_conf - 2'd1));
    wire m_neg = m_d[AW-1];
    wire [(AW)-1:0] m_absd = m_neg ? (~m_d + 1'b1) : m_d;
    wire [(AW)-1:0] m_lwa = LINE_WORDS[AW-1:0];
    wire [(AW)-1:0] m_step = (m_absd < m_lwa) ? (m_neg ? (~m_lwa + 1'b1) : m_lwa) : m_d;
    wire [(AW)-1:0] m_target = obs_addr + (m_step * DIST[AW-1:0]);
    wire m_fire = obs && m_match && m_moved && m_same && (m_nconf >= 2'd2) && (m_target[AW-1] == obs_addr[AW-1]);
    wire m_pf_valid_next = m_fire ? 1'b1 : (pf_ack ? 1'b0 : pf_valid);
    wire [(AW)-1:0] m_pf_addr_next = m_fire ? m_target : pf_addr;
    reg _sva_past_0 = 0;
    reg [(AW)-1:0] _sva_past_1 = 0;
    reg _sva_past_2 = 0;
    reg _sva_past_3 = 0;
    reg _sva_past_4 = 0;
    reg [(PCW)-1:0] _sva_past_5 = 0;
    reg _sva_past_6 = 0;
    reg [(AW)-1:0] _sva_past_7 = 0;
    reg [(AW)-1:0] _sva_past_8 = 0;
    reg _sva_past_9 = 0;
    reg [(AW)-1:0] _sva_past_10 = 0;
    reg [(2)-1:0] _sva_past_11 = 0;
    reg _sva_past_12 = 0;
    reg [(AW)-1:0] _sva_past_13 = 0;
    reg _sva_past_14 = 0;
    reg [(AW)-1:0] _sva_past_15 = 0;
    reg [(2)-1:0] _sva_past_16 = 0;
    reg _sva_past_17 = 0;
    reg [(AW)-1:0] _sva_past_18 = 0;
    reg _sva_past_19 = 0;
    reg [(AW)-1:0] _sva_past_20 = 0;
    reg [(2)-1:0] _sva_past_21 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= m_pf_valid_next;
        _sva_past_1 <= m_pf_addr_next;
        _sva_past_2 <= m_fire;
        _sva_past_3 <= obs_addr[AW-1];
        _sva_past_4 <= obs && (m_idx == 4'd0);
        _sva_past_5 <= m_tg;
        _sva_past_6 <= !m_match || m_moved;
        _sva_past_7 <= obs_addr;
        _sva_past_8 <= e_last[0];
        _sva_past_9 <= e_valid[0];
        _sva_past_10 <= e_stride[0];
        _sva_past_11 <= e_conf[0];
        _sva_past_12 <= obs && (m_idx == 4'd4);
        _sva_past_13 <= e_last[4];
        _sva_past_14 <= e_valid[4];
        _sva_past_15 <= e_stride[4];
        _sva_past_16 <= e_conf[4];
        _sva_past_17 <= obs && (m_idx == 4'd5);
        _sva_past_18 <= e_last[5];
        _sva_past_19 <= e_valid[5];
        _sva_past_20 <= e_stride[5];
        _sva_past_21 <= e_conf[5];
    end
    cons64_stride_assumptions #(.AW(AW), .PCW(PCW), .LINE_WORDS(LINE_WORDS), .ENTRIES(ENTRIES), .DIST(DIST), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .obs(obs), .obs_gc(obs_gc), .obs_we(obs_we), .obs_pc(obs_pc), .obs_addr(obs_addr), .pf_valid(pf_valid), .pf_addr(pf_addr), .pf_ack(pf_ack));
`ifdef FORMAL
    // [reset] stride_rst_pf_valid: pf_valid clears to 0 on reset
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : stride_rst_pf_valid
        assert(pf_valid == 1'b0);
    end
    // [reset] stride_rst_pf_addr: pf_addr clears to 0 on reset
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : stride_rst_pf_addr
        assert(pf_addr == {AW{1'b0}});
    end
    // [reset] stride_rst_entries: All stream valid bits clear on reset
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : stride_rst_entries
        assert(!e_valid[0] && !e_valid[1] && !e_valid[2] && !e_valid[3] && !e_valid[4] && !e_valid[5] && !e_valid[6] && !e_valid[7] && !e_valid[8]);
    end
    // [update] stride_upd_pf_valid: pf_valid tracks proved model next-state
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_upd_pf_valid
        assert(pf_valid == _sva_past_0);
    end
    // [update] stride_upd_pf_addr: pf_addr tracks proved model target or holds stable
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_upd_pf_addr
        assert(pf_addr == _sva_past_1);
    end
    // [action] stride_out_semispace_safe: Fired prefetch never crosses heap semispace boundary
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_out_semispace_safe
        assert(_sva_past_2 ? (pf_valid && (pf_addr[AW-1] == _sva_past_3)) : 1'b1);
    end
    // [update] stride_upd_entry0: PC stream slot 0 updates valid/last/stride/conf per model
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_upd_entry0
        assert((_sva_past_4) ? (e_valid[0] && (e_tag[0] == _sva_past_5) && (_sva_past_6 ? (e_last[0] == _sva_past_7) : (e_last[0] == _sva_past_8))) : ((e_valid[0] == _sva_past_9) && (e_last[0] == _sva_past_8) && (e_stride[0] == _sva_past_10) && (e_conf[0] == _sva_past_11)));
    end
    // [update] stride_upd_write_stream: Unified program CONS write stream updates per model
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_upd_write_stream
        assert((_sva_past_12) ? (e_valid[4] && (_sva_past_6 ? (e_last[4] == _sva_past_7) : (e_last[4] == _sva_past_13))) : ((e_valid[4] == _sva_past_14) && (e_last[4] == _sva_past_13) && (e_stride[4] == _sva_past_15) && (e_conf[4] == _sva_past_16)));
    end
    // [update] stride_upd_gc_stream: GC semispace-0 read stream updates per model
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_upd_gc_stream
        assert((_sva_past_17) ? (e_valid[5] && (_sva_past_6 ? (e_last[5] == _sva_past_7) : (e_last[5] == _sva_past_18))) : ((e_valid[5] == _sva_past_19) && (e_last[5] == _sva_past_18) && (e_stride[5] == _sva_past_20) && (e_conf[5] == _sva_past_21)));
    end
    // [cover] stride_cov_fire_pc: Cover: PC-indexed CAR/CDR stream fires a prefetch
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_cov_fire_pc
        cover(m_fire && m_by_pc);
    end
    // [cover] stride_cov_fire_write: Cover: program write stream fires a prefetch
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_cov_fire_write
        cover(m_fire && !obs_gc && obs_we);
    end
    // [cover] stride_cov_fire_gc: Cover: GC stream fires a prefetch
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : stride_cov_fire_gc
        cover(m_fire && obs_gc);
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !(pf_valid == 1'b0)) begin
        $display("ASSERTALL_FAIL stride_rst_pf_valid at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !(pf_addr == {AW{1'b0}})) begin
        $display("ASSERTALL_FAIL stride_rst_pf_addr at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !(!e_valid[0] && !e_valid[1] && !e_valid[2] && !e_valid[3] && !e_valid[4] && !e_valid[5] && !e_valid[6] && !e_valid[7] && !e_valid[8])) begin
        $display("ASSERTALL_FAIL stride_rst_entries at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(pf_valid == _sva_past_0)) begin
        $display("ASSERTALL_FAIL stride_upd_pf_valid at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(pf_addr == _sva_past_1)) begin
        $display("ASSERTALL_FAIL stride_upd_pf_addr at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_2 ? (pf_valid && (pf_addr[AW-1] == _sva_past_3)) : 1'b1)) begin
        $display("ASSERTALL_FAIL stride_out_semispace_safe at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_4) ? (e_valid[0] && (e_tag[0] == _sva_past_5) && (_sva_past_6 ? (e_last[0] == _sva_past_7) : (e_last[0] == _sva_past_8))) : ((e_valid[0] == _sva_past_9) && (e_last[0] == _sva_past_8) && (e_stride[0] == _sva_past_10) && (e_conf[0] == _sva_past_11)))) begin
        $display("ASSERTALL_FAIL stride_upd_entry0 at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_12) ? (e_valid[4] && (_sva_past_6 ? (e_last[4] == _sva_past_7) : (e_last[4] == _sva_past_13))) : ((e_valid[4] == _sva_past_14) && (e_last[4] == _sva_past_13) && (e_stride[4] == _sva_past_15) && (e_conf[4] == _sva_past_16)))) begin
        $display("ASSERTALL_FAIL stride_upd_write_stream at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_17) ? (e_valid[5] && (_sva_past_6 ? (e_last[5] == _sva_past_7) : (e_last[5] == _sva_past_18))) : ((e_valid[5] == _sva_past_19) && (e_last[5] == _sva_past_18) && (e_stride[5] == _sva_past_20) && (e_conf[5] == _sva_past_21)))) begin
        $display("ASSERTALL_FAIL stride_upd_gc_stream at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_stride) ====

endmodule
