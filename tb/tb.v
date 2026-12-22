// Generic testbench: loads a program, runs to HALT or TRAP, prints one
// machine-readable RESULT line that tools/run_tests.py checks.
`timescale 1ns/1ps
`include "cons64_defs.vh"

module tb;
    parameter AW        = 12;
    parameter LINEARIZE = 1;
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
    wire halted, trapped, retire;
    wire [3:0]  cause;
    wire [31:0] gc_count, cells_copied;
    wire [31:0] l1_acc, l1_miss, l2_acc, l2_miss, l3_acc, l3_miss;
    wire [31:0] pf_issued, pf_used;
    wire        out_valid, world_ns;
    wire [63:0] out_data;

    cons64_top #(
        .AW(AW), .PCW(PCW), .LINEARIZE(LINEARIZE), .SEC_CHECK(SEC_CHECK),
        .CACHE(CACHE), .PREFETCH(PREFETCH), .LINE_WORDS(LINE_WORDS),
        .L1_SETS(L1_SETS), .L1_WAYS(L1_WAYS),
        .L2_SETS(L2_SETS), .L2_WAYS(L2_WAYS), .L2_LAT(L2_LAT),
        .L3_SETS(L3_SETS), .L3_WAYS(L3_WAYS), .L3_LAT(L3_LAT),
        .MEM_LAT(MEM_LAT), .PF_DIST(PF_DIST)
    ) dut (
        .clk(clk), .rst(rst),
        .halted(halted), .trapped(trapped), .cause(cause), .retire(retire),
        .gc_count(gc_count), .cells_copied(cells_copied),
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
                nxt   = pk.peek(w[AW-1:0] | 1);
                cells = cells + 1;
                if (is_ptr(nxt) && nxt[AW-1:0] == w[AW-1:0] + 2)
                    adj = adj + 1;
                w = nxt;
                guard = guard + 1;
            end
        end
    endtask

    // Heap invariant, checked at the end of every collection: every pointer
    // held in a register of either world, in the kernel's root pointer or in
    // the live part of the heap must point at a whole cell inside the live
    // part of the current space, no forwarding word may survive, and the
    // memory's record of which cells are secure must agree with the pointer.
    integer inv_fail = 0;
    integer k;
    task check_word;
        input [63:0] w;
        begin
            if (w[63:60] == `TAG_FWD) inv_fail = inv_fail + 1;
            else if (is_ptr(w)) begin
                if (w[59:AW] != 0 || w[0] != 1'b0 ||
                    w[AW-1] != dut.gc.space ||
                    {1'b0, w[AW-2:0]} >= dut.gc.free_off)
                    inv_fail = inv_fail + 1;
                else if (dut.sec_map[w[AW-1:1]] !== (w[63:60] == `TAG_SCONS))
                    inv_fail = inv_fail + 1;
            end
        end
    endtask

    always @(posedge clk) begin
        if (!rst && dut.gc_done) begin
            for (k = 0; k < 32; k = k + 1) check_word(dut.core.regs[k]);
            check_word(dut.core.kstate);
            for (k = 0; k < dut.gc.free_off; k = k + 1)
                check_word(pk.peek({dut.gc.space, k[AW-2:0]}));
        end
    end

    // Independent watch on the protection rule itself: count every request
    // the normal world gets through to a secure cell. It must stay at zero.
    integer sec_fail = 0;
    integer kentries = 0;
    integer outs     = 0;
    reg     was_ns   = 1'b0;
    always @(posedge clk) begin
        if (!rst) begin
            if (world_ns && !dut.gc_busy && (dut.m_re || dut.m_we) &&
                !dut.m_alloc && !dut.stall && dut.sec_map[dut.m_addr[AW-1:1]] === 1'b1)
                sec_fail = sec_fail + 1;
            if (was_ns && !world_ns) kentries = kentries + 1;
            was_ns = world_ns;
        end
    end

    // Print a value the way Lisp would. Symbols print as #s<id>; the test
    // runner turns the ids back into names. The budget bounds the output if
    // a broken design leaves a heap full of cycles.
    // print_secure says whether to look inside secure cells. The console
    // never does: a secure pointer sent to it prints as #sealed.
    integer print_budget;
    reg     print_secure;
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
                        print_val(pk.peek(cur[AW-1:0]), depth + 1);
                        cur = pk.peek(cur[AW-1:0] | 1);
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

    // Console: one line per word the kernel sends.
    always @(posedge clk) begin
        if (!rst && out_valid) begin
            outs = outs + 1;
            $write("OUT ");
            print_budget = 5000;
            print_secure = 1'b0;
            print_val(out_data, 0);
            $write("\n");
        end
    end

    integer c1, a1, c2, a2;
    reg [63:0] r1, r2;
    reg timeout;

    always @(posedge clk) begin
        if (!rst) begin
            cycles = cycles + 1;
            if (retire)  instrs    = instrs + 1;
            if (dut.gc_busy) gc_cycles = gc_cycles + 1;
            timeout = (cycles >= maxcycles);
            if (halted || trapped || timeout) begin
                r1 = dut.core.regs[1];
                r2 = dut.core.regs[2];
                walk(r1, c1, a1);
                walk(r2, c2, a2);
                $write("VALUE ");
                print_budget = 5000;
                print_secure = 1'b1;
                print_val(r1, 0);
                $write("\n");
                $display("RESULT halted=%0d trapped=%0d cause=%0d timeout=%0d r1_tag=%0d r1_val=%0d r2_tag=%0d r2_val=%0d gc=%0d copied=%0d cycles=%0d instrs=%0d gc_cycles=%0d r1_cells=%0d r1_adj=%0d r2_cells=%0d r2_adj=%0d inv_fail=%0d sec_fail=%0d kentries=%0d outs=%0d l1_acc=%0d l1_miss=%0d l2_acc=%0d l2_miss=%0d l3_acc=%0d l3_miss=%0d pf=%0d pf_used=%0d",
                    halted, trapped, cause, timeout,
                    r1[63:60], $signed(r1[59:0]), r2[63:60], $signed(r2[59:0]),
                    gc_count, cells_copied, cycles, instrs, gc_cycles,
                    c1, a1, c2, a2, inv_fail, sec_fail, kentries, outs,
                    l1_acc, l1_miss, l2_acc, l2_miss, l3_acc, l3_miss,
                    pf_issued, pf_used);
                $finish;
            end
        end
    end
endmodule
