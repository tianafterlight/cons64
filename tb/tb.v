// Generic testbench: loads a program, runs to HALT or TRAP, prints one
// machine-readable RESULT line that tools/run_tests.py checks.
`timescale 1ns/1ps
`include "cons64_defs.vh"

module tb;
    parameter AW        = 12;
    parameter LINEARIZE = 1;
    localparam PCW      = 14;

    reg clk = 1'b0;
    reg rst = 1'b1;
    wire halted, trapped, retire;
    wire [3:0]  cause;
    wire [31:0] gc_count, cells_copied;

    cons64_top #(.AW(AW), .PCW(PCW), .LINEARIZE(LINEARIZE)) dut (
        .clk(clk), .rst(rst),
        .halted(halted), .trapped(trapped), .cause(cause), .retire(retire),
        .gc_count(gc_count), .cells_copied(cells_copied)
    );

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
            while (w[63:60] == `TAG_CONS && guard < 100000) begin
                nxt   = dut.mem[w[AW-1:0] | 1];
                cells = cells + 1;
                if (nxt[63:60] == `TAG_CONS && nxt[AW-1:0] == w[AW-1:0] + 2)
                    adj = adj + 1;
                w = nxt;
                guard = guard + 1;
            end
        end
    endtask

    // Heap invariant, checked at the end of every collection: every pointer
    // held in a register or in the live part of the heap must point at a
    // whole cell inside the live part of the current space, and no
    // forwarding word may survive.
    integer inv_fail = 0;
    integer k;
    task check_word;
        input [63:0] w;
        begin
            if (w[63:60] == `TAG_FWD) inv_fail = inv_fail + 1;
            else if (w[63:60] == `TAG_CONS) begin
                if (w[59:AW] != 0 || w[0] != 1'b0 ||
                    w[AW-1] != dut.gc.space ||
                    {1'b0, w[AW-2:0]} >= dut.gc.free_off)
                    inv_fail = inv_fail + 1;
            end
        end
    endtask

    always @(posedge clk) begin
        if (!rst && dut.gc_done) begin
            for (k = 0; k < 16; k = k + 1) check_word(dut.core.regs[k]);
            for (k = 0; k < dut.gc.free_off; k = k + 1)
                check_word(dut.mem[{dut.gc.space, k[AW-2:0]}]);
        end
    end

    // Print a value the way Lisp would. Symbols print as #s<id>; the test
    // runner turns the ids back into names.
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
            `TAG_CONS: begin
                if (depth > 40) $write("...");
                else begin
                    $write("(");
                    cur = w; n = 0;
                    while (cur[63:60] == `TAG_CONS && n < 1000) begin
                        if (n > 0) $write(" ");
                        print_val(dut.mem[cur[AW-1:0]], depth + 1);
                        cur = dut.mem[cur[AW-1:0] | 1];
                        n = n + 1;
                    end
                    if (cur[63:60] == `TAG_CONS) $write(" ...");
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
                print_val(r1, 0);
                $write("\n");
                $display("RESULT halted=%0d trapped=%0d cause=%0d timeout=%0d r1_tag=%0d r1_val=%0d r2_tag=%0d r2_val=%0d gc=%0d copied=%0d cycles=%0d instrs=%0d gc_cycles=%0d r1_cells=%0d r1_adj=%0d r2_cells=%0d r2_adj=%0d inv_fail=%0d",
                    halted, trapped, cause, timeout,
                    r1[63:60], $signed(r1[59:0]), r2[63:60], $signed(r2[59:0]),
                    gc_count, cells_copied, cycles, instrs, gc_cycles,
                    c1, a1, c2, a2, inv_fail);
                $finish;
            end
        end
    end
endmodule
