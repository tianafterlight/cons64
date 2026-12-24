// cons64_chip: the smallest whole cons64, fixed for a physical layout.
//
// One processor, the collector, and a heap of 64 words (two semispaces of
// 16 cells each) kept in flip-flops, with no caches in front of it. The
// program in the ROM is layout/demo.s; a ROM that never changes becomes
// plain logic. The pins are the ones a board could watch: the console, and
// what the processor and the collector are doing.
//
// The parameters are the ones tests/gc_stress.s runs with, apart from the
// size of the ROM.
//
// The ROM's file is named relative to a folder next to layout/, because
// Yosys looks for it from rtl/, where the $readmemh is, and a simulator
// from wherever it is run: run the bench from layout/.
`default_nettype none

module cons64_chip (
    input  wire        clk,
    input  wire        rst,
    output wire        halted,      // the program executed HALT
    output wire        trapped,     // it faulted instead
    output wire [3:0]  cause,       // ... and why
    output wire        retire,      // an instruction completed this cycle
    output wire        gc_pause,    // the processor is waiting for the collector
    output wire        gc_done,     // a collection ends this cycle
    output wire [7:0]  gc_count,    // collections so far (low 8 bits)
    output wire        out_valid,   // the program executed OUT ...
    output wire [63:0] out_data     // ... with this word
);
    wire [31:0] gc_count_w;
    assign gc_count = gc_count_w[7:0];

    /* verilator lint_off PINCONNECTEMPTY */
    cons64_top #(
        .AW(6), .PCW(6), .NCPU(1), .CACHE(0),
        .ROM_FILE("../layout/demo.hex")
    ) u_top (
        .clk(clk), .rst(rst),
        .halted(halted), .trapped(trapped), .cause(cause),
        .retire(retire),
        .gc_count(gc_count_w), .cells_copied(),
        .gc_pause(gc_pause), .gc_done(gc_done),
        .l1_acc(), .l1_miss(), .l2_acc(), .l2_miss(),
        .l3_acc(), .l3_miss(), .pf_issued(), .pf_used(),
        .out_valid(out_valid), .out_data(out_data),
        .world_ns()
    );
    /* verilator lint_on PINCONNECTEMPTY */
endmodule

`default_nettype wire
