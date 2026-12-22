// cons64 heap manager and hardware garbage collector.
//
// The heap is two semispaces. Allocation is a bump pointer. When the active
// space fills, this FSM copies everything reachable from the registers of
// both worlds, and from the kernel's root pointer, into the other space (Cheney's algorithm) and the old space is free again.
//
// Because every word is tagged, the collector knows exactly which words are
// pointers: there is no stack map, no conservative scanning.
//
// A pointer keeps its tag when its cell moves, so a secure cell stays secure
// and a normal cell stays normal. The collector is hardware and belongs to
// neither world: it is the one thing that may touch both kinds of cell.
//
// The normal world's registers are traced first, and everything reachable
// from them is copied before any other root is looked at. The number of
// cells that took is `ulive`: how much the running program holds. A kernel
// can use it to tell which program is filling the heap.
//
// LINEARIZE=1 adds cdr-chasing: after copying a cell the collector
// immediately copies the cell its cdr points to, so the cells of a list end
// up at consecutive addresses. Walking that list afterwards is a sequential
// memory scan instead of a pointer chase. LINEARIZE=0 gives plain
// breadth-first Cheney order, kept for comparison.
`include "cons64_defs.vh"

module cons64_gc #(
    parameter AW        = 12,
    parameter LINEARIZE = 1
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          start,
    output wire          busy,
    output wire          done,
    // allocator
    output wire [AW-1:0] alloc_ptr,
    output wire          alloc_full,
    output wire          alloc_low,     // fewer than `reserve` words are free
    output reg  [AW-1:0] ulive,         // see above; in cells
    input  wire [AW-1:0] reserve,
    input  wire          alloc_bump,
    // heap memory, one port; see the core for the stall rule
    input  wire          stall,
    output reg  [AW-1:0] mem_addr,
    output reg           mem_re,
    output reg           mem_we,
    output reg  [63:0]   mem_wdata,
    input  wire [63:0]   mem_rdata,
    output reg           mem_alloc,     // this write creates a cell
    output wire          mem_sec,       // ... and the cell is secure
    // roots: 32 registers, then the kernel's root pointer
    output wire [5:0]    root_idx,
    input  wire [63:0]   root_rdata,
    output reg           root_we,
    output reg  [63:0]   root_wdata,
    // statistics
    output reg  [31:0]   gc_count,
    output reg  [31:0]   cells_copied
);
    localparam G_IDLE   = 4'd0,
               G_ROOT   = 4'd1,
               G_FWD    = 4'd2,
               G_FWD2   = 4'd3,
               G_COPY1  = 4'd4,
               G_COPY2  = 4'd5,
               G_COPY3  = 4'd6,
               G_WRDEST = 4'd7,
               G_NEXT   = 4'd8,
               G_SCAN   = 4'd9,
               G_SCAN2  = 4'd10,
               G_DONE   = 4'd11;

    localparam [AW-1:0] A_ONE = {{(AW-1){1'b0}}, 1'b1};
    localparam [AW-1:0] A_TWO = {{(AW-2){1'b0}}, 2'b10};

    reg [3:0]    state;
    reg          space;        // which half is being allocated into
    reg [AW-1:0] free_off;     // 0 .. 2^(AW-1), offset within the space
    reg [AW-1:0] scan_off;
    reg [5:0]    root_i;
    reg          phase;        // 0 = forwarding roots, 1 = scanning to-space
    reg          second;       // 0 = the normal world's part, 1 = everything else
    reg [63:0]   cur;          // word being forwarded
    reg          dest_is_reg;  // where the forwarded word is written back
    reg [AW-1:0] dest_addr;
    reg [63:0]   car_v, cdr_v;
    reg [63:0]   res;
    reg          copied;
    reg [AW-1:0] new_addr;

    wire [AW-1:0] free_addr = {space, free_off[AW-2:0]};
    wire [AW-1:0] scan_addr = {space, scan_off[AW-2:0]};
    wire [AW-1:0] cur_addr  = cur[AW-1:0];

    // A word needs forwarding only if it points into the space being vacated.
    wire cur_is_ptr  = (cur[63:60] == `TAG_CONS) || (cur[63:60] == `TAG_SCONS);
    wire cur_in_from = cur_is_ptr && (cur[AW-1] != space);
    localparam [AW:0] HALF = {2'b01, {(AW-1){1'b0}}};

    assign alloc_ptr  = free_addr;
    assign alloc_full = free_off[AW-1];
    assign alloc_low  = ({1'b0, free_off} + {1'b0, reserve}) >= HALF;
    assign mem_sec    = (cur[63:60] == `TAG_SCONS);
    assign busy       = (state != G_IDLE);
    assign done       = (state == G_DONE);
    assign root_idx   = root_i;

    always @* begin
        mem_addr   = {AW{1'b0}};
        mem_re     = 1'b0;
        mem_we     = 1'b0;
        mem_wdata  = 64'd0;
        root_we    = 1'b0;
        root_wdata = 64'd0;
        mem_alloc  = 1'b0;
        case (state)
        // read the old car, if this word points into the space being vacated
        G_FWD:   begin mem_re = cur_in_from; mem_addr = cur_addr; end
        // read the old cdr, unless the car just read says the cell has moved
        G_FWD2:  begin
            mem_re   = (mem_rdata[63:60] != `TAG_FWD);
            mem_addr = cur_addr | A_ONE;
        end
        G_COPY1: begin
            mem_we = 1'b1; mem_alloc = 1'b1;
            mem_addr = free_addr; mem_wdata = car_v;
        end
        G_COPY2: begin
            mem_we = 1'b1; mem_alloc = 1'b1;
            mem_addr = free_addr | A_ONE; mem_wdata = cdr_v;
        end
        G_COPY3: begin                            // leave a forwarding word behind
            mem_we = 1'b1; mem_addr = cur_addr;
            mem_wdata = {`TAG_FWD, {(60-AW){1'b0}}, free_addr};
        end
        G_WRDEST: begin
            if (dest_is_reg) begin
                root_we = 1'b1; root_wdata = res;
            end else begin
                mem_we = 1'b1; mem_addr = dest_addr; mem_wdata = res;
            end
        end
        G_SCAN:  begin mem_re = (scan_off != free_off); mem_addr = scan_addr; end
        default: ;
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            state        <= G_IDLE;
            space        <= 1'b0;
            free_off     <= {AW{1'b0}};
            scan_off     <= {AW{1'b0}};
            root_i       <= 6'd0;
            phase        <= 1'b0;
            second       <= 1'b0;
            ulive        <= {AW{1'b0}};
            cur          <= 64'd0;
            dest_is_reg  <= 1'b0;
            dest_addr    <= {AW{1'b0}};
            car_v        <= 64'd0;
            cdr_v        <= 64'd0;
            res          <= 64'd0;
            copied       <= 1'b0;
            new_addr     <= {AW{1'b0}};
            gc_count     <= 32'd0;
            cells_copied <= 32'd0;
        end else if (!stall) begin
            case (state)
            G_IDLE: begin
                if (start) begin
                    space    <= ~space;          // flip
                    free_off <= {AW{1'b0}};
                    scan_off <= {AW{1'b0}};
                    root_i   <= 6'd16;       // the normal world's registers first
                    phase    <= 1'b0;
                    second   <= 1'b0;
                    gc_count <= gc_count + 1'b1;
                    state    <= G_ROOT;
                end else if (alloc_bump) begin
                    free_off <= free_off + A_TWO;
                end
            end

            // Roots are visited in the order 16..31, then, after a scan,
            // 0..15 and 32.
            G_ROOT: begin
                if (root_i == (second ? 6'd33 : 6'd32)) begin
                    phase <= 1'b1;
                    state <= G_SCAN;
                end else begin
                    cur         <= root_rdata;
                    dest_is_reg <= 1'b1;
                    state       <= G_FWD;
                end
            end

            G_FWD: begin
                copied <= 1'b0;
                state  <= cur_in_from ? G_FWD2 : G_NEXT;
            end

            G_FWD2: begin
                if (mem_rdata[63:60] == `TAG_FWD) begin
                    // already moved: just redirect the pointer
                    res   <= {cur[63:60], mem_rdata[59:0]};
                    state <= G_WRDEST;
                end else begin
                    car_v <= mem_rdata;
                    state <= G_COPY1;
                end
            end

            G_COPY1: begin
                cdr_v <= mem_rdata;
                state <= G_COPY2;
            end

            G_COPY2: state <= G_COPY3;

            G_COPY3: begin
                res          <= {cur[63:60], {(60-AW){1'b0}}, free_addr};
                new_addr     <= free_addr;
                free_off     <= free_off + A_TWO;
                copied       <= 1'b1;
                cells_copied <= cells_copied + 1'b1;
                state        <= G_WRDEST;
            end

            G_WRDEST: begin
                if (copied && (LINEARIZE != 0)) begin
                    // chase the cdr so the next list cell lands right after
                    cur         <= cdr_v;
                    dest_is_reg <= 1'b0;
                    dest_addr   <= new_addr | A_ONE;
                    state       <= G_FWD;
                end else begin
                    state <= G_NEXT;
                end
            end

            G_NEXT: begin
                if (phase == 1'b0) begin
                    root_i <= (second && root_i == 6'd15) ? 6'd32 : root_i + 1'b1;
                    state  <= G_ROOT;
                end else begin
                    scan_off <= scan_off + 1'b1;
                    state    <= G_SCAN;
                end
            end

            G_SCAN: begin
                if (scan_off != free_off) begin
                    state <= G_SCAN2;
                end else if (!second) begin
                    // Everything the normal world's registers reach has
                    // been copied. Now the rest.
                    ulive  <= {1'b0, free_off[AW-1:1]};
                    second <= 1'b1;
                    phase  <= 1'b0;
                    root_i <= 6'd0;
                    state  <= G_ROOT;
                end else begin
                    state <= G_DONE;
                end
            end

            G_SCAN2: begin
                cur         <= mem_rdata;
                dest_is_reg <= 1'b0;
                dest_addr   <= scan_addr;
                state       <= G_FWD;
            end

            G_DONE: state <= G_IDLE;

            default: state <= G_IDLE;
            endcase
        end
    end
endmodule
