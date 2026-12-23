// Generic testbench: loads a program, runs to HALT or TRAP, prints one
// machine-readable RESULT line that tools/run_tests.py checks.
`timescale 1ns/1ps
`include "cons64_defs.vh"

module tb;
    parameter AW        = 12;
    parameter NCPU      = 1;
    parameter LINEARIZE = 1;
    parameter CONCURRENT = 1;
    parameter GC_EAGER   = 0;
    parameter START_SHIFT = 2;
    parameter CACHE      = 1;
    parameter PREFETCH   = 1;
    parameter LINE_WORDS = 8;
    parameter L1_SETS    = 4;
    parameter L1_WAYS    = 2;
    parameter L2_SETS    = 16;
    parameter L2_WAYS    = 2;
    parameter L2_LAT     = 2;
    parameter L3_SETS    = 64;
    parameter L3_WAYS    = 2;
    parameter L3_LAT     = 6;
    parameter MEM_LAT    = 30;
    parameter PF_DIST    = 2;
    parameter SEC_CHECK  = 3;
    localparam PCW      = 14;

    reg clk = 1'b0;
    reg rst = 1'b1;
    wire halted, trapped;
    wire [3:0]  cause;
    wire [31:0] gc_count, cells_copied;
    wire [31:0] l1_acc, l1_miss, l2_acc, l2_miss, l3_acc, l3_miss;
    wire [31:0] pf_issued, pf_used;
    wire        gc_done;
    // one bit, or one word, for each processor
    wire [NCPU-1:0]    retire, out_valid, world_ns, gc_pause;
    wire [64*NCPU-1:0] out_data;

    cons64_top #(
        .AW(AW), .PCW(PCW), .NCPU(NCPU), .LINEARIZE(LINEARIZE), .SEC_CHECK(SEC_CHECK),
        .CONCURRENT(CONCURRENT), .GC_EAGER(GC_EAGER), .START_SHIFT(START_SHIFT),
        .CACHE(CACHE), .PREFETCH(PREFETCH), .LINE_WORDS(LINE_WORDS),
        .L1_SETS(L1_SETS), .L1_WAYS(L1_WAYS),
        .L2_SETS(L2_SETS), .L2_WAYS(L2_WAYS), .L2_LAT(L2_LAT),
        .L3_SETS(L3_SETS), .L3_WAYS(L3_WAYS), .L3_LAT(L3_LAT),
        .MEM_LAT(MEM_LAT), .PF_DIST(PF_DIST)
    ) dut (
        .clk(clk), .rst(rst),
        .halted(halted), .trapped(trapped), .cause(cause), .retire(retire),
        .gc_count(gc_count), .cells_copied(cells_copied), .gc_pause(gc_pause),
        .gc_done(gc_done),
        .l1_acc(l1_acc), .l1_miss(l1_miss),
        .l2_acc(l2_acc), .l2_miss(l2_miss),
        .l3_acc(l3_acc), .l3_miss(l3_miss),
        .pf_issued(pf_issued), .pf_used(pf_used),
        .out_valid(out_valid), .out_data(out_data), .world_ns(world_ns)
    );

    // The current value of a heap word. With caches the newest copy may be
    // in any level, or in a dirty line on its way down, so look from L1 out.
    localparam OW = $clog2(LINE_WORDS);
    generate
    if (CACHE != 0) begin : pk
        function [63:0] peek;
            input [AW-1:0] a;
            reg [LINE_WORDS*64-1:0] ln;
            begin
                if (dut.memsys.g_cache.l1.probe_hit(a[AW-1:OW]))
                    ln = dut.memsys.g_cache.l1.probe_line(a[AW-1:OW]);
                else if (dut.memsys.g_cache.l2.probe_hit(a[AW-1:OW]))
                    ln = dut.memsys.g_cache.l2.probe_line(a[AW-1:OW]);
                else if (dut.memsys.g_cache.l3.probe_hit(a[AW-1:OW]))
                    ln = dut.memsys.g_cache.l3.probe_line(a[AW-1:OW]);
                else
                    ln = {LINE_WORDS{dut.memsys.mem[a]}};
                peek = ln[{a[OW-1:0], 6'd0} +: 64];
            end
        endfunction
    end else begin : pk
        function [63:0] peek;
            input [AW-1:0] a;
            peek = dut.memsys.mem[a];
        endfunction
    end
    endgenerate

    // Where a cell is now. While a collection is running in the background,
    // words in the heap may still point at a cell's old place; if the cell
    // has been moved, its old first word says where to.
    function [AW-1:0] at;
        input [63:0] w;
        reg [63:0] h;
        begin
            h  = pk.peek(w[AW-1:0]);
            at = (h[63:60] == `TAG_FWD) ? h[AW-1:0] : w[AW-1:0];
        end
    endfunction

    always #5 clk = ~clk;

    reg [8*512-1:0] hexfile;
    integer maxcycles;
    integer cycles    = 0;
    integer instrs    = 0;
    integer gc_cycles = 0;
    integer i;

    initial begin
        if (!$value$plusargs("hex=%s", hexfile)) begin
            $display("ERROR: no +hex=<file> given");
            $finish;
        end
        if (!$value$plusargs("max=%d", maxcycles)) maxcycles = 5000000;
        for (i = 0; i < (1 << PCW); i = i + 1) dut.rom[i] = 32'd0;
        $readmemh(hexfile, dut.rom);
        repeat (4) @(negedge clk);
        rst = 1'b0;
    end

    // Walk a list from a root and count its cells, and how many of them are
    // immediately followed in memory by the next cell of the list.
    task walk;
        input  [63:0] start;
        output integer cells;
        output integer adj;
        reg [63:0] w, nxt;
        integer guard;
        begin
            cells = 0; adj = 0; w = start; guard = 0;
            while (is_ptr(w) && guard < 100000) begin
                nxt   = pk.peek(at(w) | 1);
                cells = cells + 1;
                if (is_ptr(nxt) && nxt[AW-1:0] == w[AW-1:0] + 2)
                    adj = adj + 1;
                w = nxt;
                guard = guard + 1;
            end
        end
    endtask

    // Heap invariant, checked at the end of every collection: every pointer
    // held in a register of either world of any processor, in the kernel's
    // root pointer (of which every processor keeps the same copy) or in
    // the live part of the heap must point at a whole cell inside the live
    // part of the current space, no forwarding word may survive, and the
    // memory's record of which cells are secure must agree with the pointer.
    // The live part is the copies at the bottom of the space and the cells
    // the program created during the collection at the top.
    integer inv_fail = 0;
    integer k;
    function in_live;
        input [AW-1:0] off;
        in_live = (off < dut.gc.free_off) || (off >= dut.gc.atop_off);
    endfunction
    task check_word;
        input [63:0] w;
        begin
            if (w[63:60] == `TAG_FWD) inv_fail = inv_fail + 1;
            else if (is_ptr(w)) begin
                if (w[59:AW] != 0 || w[0] != 1'b0 ||
                    w[AW-1] != dut.gc.space ||
                    !in_live({1'b0, w[AW-2:0]}))
                    inv_fail = inv_fail + 1;
                else if (dut.sec_map[w[AW-1:1]] !== (w[63:60] == `TAG_SCONS))
                    inv_fail = inv_fail + 1;
            end
        end
    endtask

    always @(posedge clk) begin
        if (!rst && dut.gc_done) begin
            for (k = 0; k < (1 << (AW-1)); k = k + 1)
                if (in_live(k[AW-1:0]))
                    check_word(pk.peek({dut.gc.space, k[AW-2:0]}));
        end
    end

    // The rule a background collection depends on, checked as every
    // instruction completes: no register of either world, and not the
    // kernel's root pointer, holds a pointer into the half being vacated.
    integer ts_fail = 0;
    integer q;
    function stale;
        input [63:0] w;
        stale = is_ptr(w) && (w[AW-1] != dut.gc.space);
    endfunction
    integer print_budget;
    reg     print_secure;
    // Per processor: the two checks on its registers, how long it waits
    // for the collector, and what it sends to the console.
    integer pause_total = 0;
    integer pause_max   = 0;
    integer barriers    = 0;
    integer gc_waits    = 0;
    integer kentries    = 0;
    integer outs        = 0;
    integer port_lost   = 0;   // cycles a core asked for the heap and another core had it
    genvar gi;
    generate
    for (gi = 0; gi < NCPU; gi = gi + 1) begin : per
        integer kk;
        integer run    = 0;
        reg     w_bar  = 1'b0;
        reg     w_idle = 1'b0;
        reg     w_ns   = 1'b0;
        wire [3:0] st  = dut.g_cpu[gi].core.state;
        always @(posedge clk) begin
            if (!rst && dut.gc_done) begin
                for (kk = 0; kk < 32; kk = kk + 1)
                    check_word(dut.g_cpu[gi].core.regs[kk]);
                check_word(dut.g_cpu[gi].core.kstate);
                if (dut.g_cpu[gi].core.kstate !== dut.g_cpu[0].core.kstate)
                    inv_fail = inv_fail + 1;
            end
            if (!rst && retire[gi]) begin
                for (kk = 0; kk < 32; kk = kk + 1)
                    if (stale(dut.g_cpu[gi].core.regs[kk])) ts_fail = ts_fail + 1;
                if (stale(dut.g_cpu[gi].core.kstate)) ts_fail = ts_fail + 1;
            end
            if (!rst && !halted && !trapped) begin
                if (gc_pause[gi]) begin
                    pause_total = pause_total + 1;
                    run         = run + 1;
                    if (run > pause_max) pause_max = run;
                end else run = 0;
                if (st == 4'd8 && !w_bar)  barriers = barriers + 1;
                if (st == 4'd9 && !w_idle) gc_waits = gc_waits + 1;
                w_bar  = (st == 4'd8);
                w_idle = (st == 4'd9);
                if (dut.c_rq[gi] && dut.c_any && dut.sel != gi) port_lost = port_lost + 1;
            end
            if (!rst) begin
                if (w_ns && !world_ns[gi]) kentries = kentries + 1;
                w_ns = world_ns[gi];
                // Console: one line per word the kernel sends.
                if (out_valid[gi]) begin
                    outs = outs + 1;
                    $write("OUT ");
                    print_budget = 5000;
                    print_secure = 1'b0;
                    print_val(out_data[64*gi +: 64], 0);
                    $write("\n");
                end
            end
        end
    end
    endgenerate

    // How the collector's work shows up for the program: the cycles the
    // processor spent waiting for it, the longest unbroken wait, how often
    // the read barrier was used, and how often the program ran out of its
    // share of the heap and had to wait for a background collection to end.
    integer gc_bg       = 0;
    integer port_used   = 0;   // cycles the heap served a core
    // The waiting, by cause: a full collection; the roots of a background
    // one; the read barrier; the end of a background collection after the
    // program used up its share; a step in progress on the memory port.
    // These are processor 0's.
    integer p_full = 0, p_roots = 0, p_bar = 0, p_wall = 0, p_port = 0, p_pace = 0;
    wire [3:0] st0 = dut.g_cpu[0].core.state;
    always @(posedge clk) begin
        if (!rst && !halted && !trapped) begin
            if (st0 == 4'd4) begin
                if (dut.gc.full) p_full = p_full + 1; else p_roots = p_roots + 1;
            end
            else if (st0 == 4'd8) p_bar  = p_bar + 1;
            else if (st0 == 4'd9) p_wall = p_wall + 1;
            else if (dut.g_cpu[0].core.pacing) p_pace = p_pace + 1;
            else if (gc_pause[0])              p_port = p_port + 1;
            if (dut.start_now && !dut.gc_full[dut.asker]) gc_bg = gc_bg + 1;
            if (dut.c_any && !dut.mem_stall) port_used = port_used + 1;
        end
    end

    // Independent watch on the protection rule itself: count every request
    // the normal world gets through to a secure cell. It must stay at zero.
    integer sec_fail = 0;
    always @(posedge clk) begin
        if (!rst) begin
            if (dut.c_any && dut.world_ns[dut.sel] && (dut.m_re || dut.m_we) &&
                !dut.m_alloc && !dut.mem_stall && dut.sec_map[dut.m_addr[AW-1:1]] === 1'b1)
                sec_fail = sec_fail + 1;
        end
    end

    // Print a value the way Lisp would. Symbols print as #s<id>; the test
    // runner turns the ids back into names. The budget bounds the output if
    // a broken design leaves a heap full of cycles.
    // print_secure says whether to look inside secure cells. The console
    // never does: a secure pointer sent to it prints as #sealed.
    function is_ptr;
        input [63:0] w;
        is_ptr = (w[63:60] == `TAG_CONS) || (w[63:60] == `TAG_SCONS);
    endfunction
    function opens;
        input [63:0] w;
        opens = (w[63:60] == `TAG_CONS) || (w[63:60] == `TAG_SCONS && print_secure);
    endfunction
    task automatic print_val;
        input [63:0] w;
        input integer depth;
        reg [63:0] cur;
        integer n;
        begin
            case (w[63:60])
            `TAG_FIXNUM: $write("%0d", $signed(w[59:0]));
            `TAG_NIL:    $write("nil");
            `TAG_SYMBOL: $write("#s%0d", w[59:0]);
            `TAG_CODE:   $write("#code%0d", w[59:0]);
            `TAG_CONS, `TAG_SCONS: begin
                if (!opens(w)) $write("#sealed");
                else if (depth > 40) $write("...");
                else begin
                    $write("(");
                    cur = w; n = 0;
                    while (opens(cur) && n < 1000 && print_budget > 0) begin
                        print_budget = print_budget - 1;
                        if (n > 0) $write(" ");
                        print_val(pk.peek(at(cur)), depth + 1);
                        cur = pk.peek(at(cur) | 1);
                        n = n + 1;
                    end
                    if (opens(cur)) $write(" ...");
                    else if (cur[63:60] != `TAG_NIL) begin
                        $write(" . ");
                        print_val(cur, depth + 1);
                    end
                    $write(")");
                end
            end
            default: $write("#?");
            endcase
        end
    endtask

    // The result is in r1 and r2 of the processor that stopped the machine,
    // or processor 0's if it has not stopped.
    wire [63:0] res_r1 [0:NCPU-1];
    wire [63:0] res_r2 [0:NCPU-1];
    wire [NCPU-1:0] res_stop;
    generate
    for (gi = 0; gi < NCPU; gi = gi + 1) begin : resv
        assign res_r1[gi]   = dut.g_cpu[gi].core.regs[1];
        assign res_r2[gi]   = dut.g_cpu[gi].core.regs[2];
        assign res_stop[gi] = dut.c_halted[gi] | dut.c_trapped[gi];
    end
    endgenerate
    integer res_cpu;
    always @* begin
        res_cpu = 0;
        for (i = NCPU - 1; i >= 0; i = i - 1)
            if (res_stop[i]) res_cpu = i;
    end

    integer c1, a1, c2, a2;
    reg [63:0] r1, r2;
    reg timeout;
    integer drain = 0;
    reg     stopped = 1'b0;

    // The program's cycles are counted until it stops. A collection still
    // running in the background then is left to finish first, so the heap
    // that gets printed and checked is a settled one.
    always @(posedge clk) begin
        if (!rst) begin
            if (stopped) drain = drain + 1;
            else begin
                cycles = cycles + 1;
                for (i = 0; i < NCPU; i = i + 1)
                    if (retire[i]) instrs = instrs + 1;
                if (!dut.gc_idle) gc_cycles = gc_cycles + 1;
            end
            stopped = halted || trapped;
            timeout = (cycles >= maxcycles) || (drain >= maxcycles);
            if (((halted || trapped) && dut.gc_idle) || timeout) begin
                r1 = res_r1[res_cpu];
                r2 = res_r2[res_cpu];
                walk(r1, c1, a1);
                walk(r2, c2, a2);
                $write("VALUE ");
                print_budget = 5000;
                print_secure = 1'b1;
                print_val(r1, 0);
                $write("\n");
                $display("RESULT halted=%0d trapped=%0d cause=%0d timeout=%0d r1_tag=%0d r1_val=%0d r2_tag=%0d r2_val=%0d gc=%0d copied=%0d cycles=%0d instrs=%0d gc_cycles=%0d r1_cells=%0d r1_adj=%0d r2_cells=%0d r2_adj=%0d inv_fail=%0d ts_fail=%0d sec_fail=%0d kentries=%0d outs=%0d gc_bg=%0d barriers=%0d gc_waits=%0d pause_max=%0d pause_total=%0d p_full=%0d p_roots=%0d p_bar=%0d p_wall=%0d p_pace=%0d p_port=%0d l1_acc=%0d l1_miss=%0d l2_acc=%0d l2_miss=%0d l3_acc=%0d l3_miss=%0d pf=%0d pf_used=%0d ncpu=%0d port_used=%0d port_lost=%0d",
                    halted, trapped, cause, timeout,
                    r1[63:60], $signed(r1[59:0]), r2[63:60], $signed(r2[59:0]),
                    gc_count, cells_copied, cycles, instrs, gc_cycles,
                    c1, a1, c2, a2, inv_fail, ts_fail, sec_fail, kentries, outs,
                    gc_bg, barriers, gc_waits, pause_max, pause_total,
                    p_full, p_roots, p_bar, p_wall, p_pace, p_port,
                    l1_acc, l1_miss, l2_acc, l2_miss, l3_acc, l3_miss,
                    pf_issued, pf_used, NCPU, port_used, port_lost);
                $finish;
            end
        end
    end
endmodule
