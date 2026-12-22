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
endmodule
