// cons64 heap manager and hardware garbage collector.
//
// The heap is two semispaces. This FSM copies everything reachable from the
// registers of both worlds of every processor, and from the kernel's root
// pointer, into the other space (Cheney's algorithm) and the old space is
// free again.
//
// Because every word is tagged, the collector knows exactly which words are
// pointers: there is no stack map, no conservative scanning.
//
// A pointer keeps its tag when its cell moves, so a secure cell stays secure
// and a normal cell stays normal. The collector is hardware and belongs to
// neither world: it is the one thing that may touch both kinds of cell.
//
// There are two kinds of collection.
//
// A full collection holds every processor until it is finished. The normal
// world's registers of the processor that asked (`start_cpu`) are traced
// first, and everything reachable from them is copied before any other root
// is looked at. The number of cells that took is `ulive`: how much the
// program running there holds. A kernel can use it to tell which program is
// filling the heap. The GC instruction asks for a full collection, and so
// does an allocation that finds no room at all.
//
// A background collection (CONCURRENT=1) holds the processors only while
// the roots are redirected: 32 registers for each processor, and one more. After that the program runs again, and the rest
// of the copying is done in the cycles the program leaves the memory free
// (Baker's algorithm). Three rules keep the two from disturbing each other:
//
//   - Every register holds only pointers into the new space. The roots are
//     redirected before the program resumes, and the core hands every
//     pointer it loads from memory that still points into the old space to
//     this module (`bar_req`), which moves the cell, or finds where it was
//     moved to, and gives back the new pointer. This is the read barrier.
//     So the program never reads or writes the old space. With several
//     processors, requests are answered one at a time.
//   - The work is cut into steps: one word of the new space examined, and
//     the cell it points to moved if need be. A barrier request is taken
//     only between steps. The program's own memory requests go ahead of the
//     collector's at any time, except in the two cycles where the collector
//     is still using the word it has just read (`lock`); so a step that is
//     waiting for a cache miss does not hold the program up. The only thing
//     the program can do to a step in progress is overwrite the word being
//     examined. The step notices (`dirty`) and leaves the new value alone.
//   - Cells the program creates meanwhile come from the top of the new
//     space, downward, while copies fill it from the bottom. The program is
//     held to the room that is certainly not needed for copies: the old
//     space had `ufloor` words in use, so no more than that can be copied.
//   - The program may not use up that room faster than the collector gets
//     through its work (`slow`). The work that may remain is the words
//     still to copy, at most `ufloor - free_off`, plus the words still to
//     examine, at most `ufloor - scan_off`. It must stay within 2^(pshift+1)
//     times the room the program has left, where pshift is fixed at the
//     flip so that this holds to begin with. An allocation that would break
//     the rule waits until the collector has caught up: at most
//     2^(pshift+2) words copied or examined. So the collection is always
//     finished before the room runs out, and what a collection costs the
//     program is spread over its allocations instead of taken at once.
//
// A background collection starts when less than 1/2^START_SHIFT of a space
// is free, not counting the kernel's reserve. From there pshift is
// START_SHIFT. If the last collection left less room than twice that, the
// next one starts when half of what it left has been used, and pshift is
// larger. If it left less than 1/2^CROWD_SHIFT of a space, no background
// collection starts at all: the program runs until the space is full and
// gets a full collection. A background collection needs room to work in,
// and what the program creates during one survives it, so in a heap that
// crowded it would cost more than a full one and wait nearly as long.
//
// LINEARIZE=1 adds cdr-chasing: after copying a cell the collector
// immediately copies the cell its cdr points to, so the cells of a list end
// up at consecutive addresses. Walking that list afterwards is a sequential
// memory scan instead of a pointer chase. LINEARIZE=0 gives plain
// breadth-first Cheney order, kept for comparison. In a background
// collection the chase is a step of its own and reads the cdr again, since
// the program may have changed it; a root or a barrier request cuts a chase
// short, and the scan picks up what was left.
`include "cons64_defs.vh"

module cons64_gc #(
    parameter AW         = 12,
    parameter NCPU       = 1,   // processors whose registers are roots
    parameter LINEARIZE  = 1,
    parameter CONCURRENT = 1,   // 0 = every collection is a full one
    parameter START_SHIFT = 2,  // a background collection starts with 1/4 of a space free
    parameter CROWD_SHIFT = 2,  // with less than 1/4 of a space left after a collection,
                                // the next one is a full one
    parameter GC_EAGER   = 0,   // testing only: collect in the background all the time
    parameter CW         = (NCPU > 1) ? $clog2(NCPU) : 1   // derived; do not set
) (
    input  wire          clk,
    input  wire          rst,
    // control; the core asks only while `idle`
    input  wire          start,
    input  wire          start_full,    // hold the processor until it is finished
    input  wire [CW-1:0] start_cpu,     // the processor that asked
    output wire          idle,
    output wire          go,            // the processor may run again
    output wire          done,          // a collection ends this cycle
    output wire          lock,          // the memory port must stay the collector's
    input  wire          core_we,       // the core's write was accepted this cycle
    input  wire [AW-1:0] core_addr,     // ... at this address
    // read barrier
    input  wire          bar_req,
    input  wire [63:0]   bar_word,
    output wire          bar_take,      // this cycle's request is the one being served
    output wire          bar_done,
    output wire [63:0]   bar_res,
    output wire          cur_space,     // which half of the heap is the new space
    // allocator
    output wire [AW-1:0] alloc_ptr,
    output wire          alloc_full,
    output wire          alloc_low,     // no more than `reserve` words are free
    output wire          want,          // time to start a background collection
    output wire          slow,          // an allocation now would outrun the collector
    output reg  [AW-1:0] ulive,         // see above; in cells
    input  wire [AW-1:0] reserve,
    input  wire          alloc_bump,
    input  wire          alloc_mid,     // the core is in the middle of creating a cell
    input  wire          core_stall,    // the core is not advancing this cycle
    // heap memory, one port, shared with the core; see cons64_top.v
    input  wire          stall,
    output reg  [AW-1:0] mem_addr,
    output reg           mem_re,
    output reg           mem_we,
    output reg  [63:0]   mem_wdata,
    input  wire [63:0]   mem_rdata,
    output reg           mem_alloc,     // this write creates a cell
    output wire          mem_sec,       // ... and the cell is secure
    // roots: the 32 registers of each processor, then the kernel's root
    // pointer, which they share
    output wire [CW-1:0] root_cpu,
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

    // where a forwarded word goes
    localparam D_REG = 2'd0,   // back into the root it came from
               D_MEM = 2'd1,   // back into the heap word it came from
               D_BAR = 2'd2;   // to the core, which is waiting for it
    // what a step in the scanning phase is working on
    localparam K_SCAN  = 2'd0, // the next unexamined word
               K_CHASE = 2'd1, // the cdr of the cell copied last
               K_BAR   = 2'd2; // a word the core loaded

    localparam [AW-1:0] A_ONE = {{(AW-1){1'b0}}, 1'b1};
    localparam [AW-1:0] A_TWO = {{(AW-2){1'b0}}, 2'b10};
    localparam [AW-1:0] HALFA = {1'b1, {(AW-1){1'b0}}};   // words in one space
    localparam SW = $clog2(AW + 1);
    localparam [SW-1:0] SH_MAX = AW;

    reg [3:0]    state;
    reg          space;        // which half is being allocated into
    reg [AW-1:0] free_off;     // 0 .. 2^(AW-1), offset within the space
    reg [AW-1:0] scan_off;
    reg [5:0]    root_i;
    reg [CW-1:0] root_c;       // whose registers
    reg [CW-1:0] scpu;         // the processor that asked for this collection
    reg          phase;        // 0 = forwarding roots, 1 = scanning to-space
    reg          second;       // 0 = the normal world's part, 1 = everything else
    reg          full;         // this collection holds the processor throughout
    reg          amode;        // new cells come from the top of the space
    reg [AW-1:0] atop_off;     // lowest offset in use at the top; HALFA if none
    reg [AW-1:0] ufloor;       // words in use in the old space at the flip
    reg [SW-1:0] pshift;       // see `slow`
    reg [AW-1:0] trig;         // start a background collection below this much room
    reg [63:0]   cur;          // word being forwarded
    reg [1:0]    dest;         // where the forwarded word is written back
    reg [1:0]    kind;
    reg [AW-1:0] dest_addr;
    reg          dirty;        // the program has overwritten the word at dest_addr
    reg          chase_pend;
    reg [AW-1:0] chase_addr;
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

    // Free room is what lies between the bottom part and the top part. While
    // a background collection runs, the bottom part may still grow to
    // `ufloor`, so the program may not come below that.
    wire [AW-1:0] floor    = amode ? ufloor : free_off;
    wire [AW-1:0] room     = atop_off - floor;
    wire [AW-1:0] atop_nxt = atop_off - A_TWO;
    wire [AW-1:0] used     = free_off + (HALFA - atop_off);

    assign alloc_ptr  = amode ? {space, atop_nxt[AW-2:0]} : free_addr;
    assign alloc_full = (room < A_TWO);
    assign alloc_low  = ({1'b0, floor} + {1'b0, reserve}) >= {1'b0, atop_off};
    assign idle       = (state == G_IDLE);
    // room the program may use without touching the kernel's reserve
    wire [AW-1:0] avail    = (room > reserve) ? (room - reserve) : {AW{1'b0}};
    assign want       = (CONCURRENT != 0) && idle && !alloc_full &&
                        ((GC_EAGER != 0) || (avail < trig));
    // what the collection now ending leaves for the program
    wire [AW-1:0] room_end  = atop_off - free_off;
    wire [AW-1:0] avail_end = (room_end > reserve) ? (room_end - reserve) : {AW{1'b0}};
    wire [AW-1:0] trig_max  = HALFA >> START_SHIFT;
    wire          crowded   = (avail_end < (HALFA >> CROWD_SHIFT));
    wire [AW-1:0] trig_new  = crowded ? {AW{1'b0}} :
                              ((avail_end >> 1) < trig_max) ? (avail_end >> 1) : trig_max;

    // At a flip: the smallest shift that makes the room reach the work.
    reg [SW-1:0] sh_c;
    integer i;
    always @* begin
        sh_c = SH_MAX;
        for (i = AW - 1; i >= 0; i = i - 1)
            if (({{AW{1'b0}}, avail} << i) >= {{AW{1'b0}}, used}) sh_c = i[SW-1:0];
    end

    // During a background collection: would creating one more cell leave
    // too little room for the work that may remain?
    wire [AW-1:0]   avail2 = (avail >= A_TWO) ? (avail - A_TWO) : {AW{1'b0}};
    wire [2*AW+1:0] reach  = {{(AW+1){1'b0}}, avail2, 1'b0} << pshift;
    wire [AW:0]     wrem   = {1'b0, ufloor - scan_off} + {1'b0, ufloor - free_off};
    assign slow       = amode && ({{(AW+1){1'b0}}, wrem} > reach);
    assign mem_sec    = (cur[63:60] == `TAG_SCONS);
    assign cur_space  = space;
    assign root_idx   = root_i;
    assign root_cpu   = root_c;

    // Roots are visited in two parts. First the normal world's registers
    // (16..31) of the processor that asked. Then everything else: for each
    // processor in turn its secure registers (0..15) and, unless it is the
    // one that asked, its normal ones; and last the kernel's root pointer.
    localparam [31:0]   CPU_LAST_I = NCPU - 1;
    localparam [CW-1:0] CPU_LAST = CPU_LAST_I[CW-1:0];
    wire roots_end = (state == G_ROOT) && (root_i == (second ? 6'd33 : 6'd32));
    wire cpu_end   = (root_i == ((root_c == scpu) ? 6'd15 : 6'd31));
    wire [5:0] root_nxt =
        !second                 ? root_i + 1'b1 :
        (root_i == 6'd32)       ? 6'd33 :
        !cpu_end                ? root_i + 1'b1 :
        (root_c == CPU_LAST)    ? 6'd32 : 6'd0;
    wire [CW-1:0] rootc_nxt =
        (second && root_i != 6'd32 && cpu_end && root_c != CPU_LAST) ? root_c + 1'b1 : root_c;
    wire root_old  = ((root_rdata[63:60] == `TAG_CONS) ||
                      (root_rdata[63:60] == `TAG_SCONS)) && (root_rdata[AW-1] != space);
    // The word a scan step has just read: does it point into the old space?
    wire scan_old  = ((mem_rdata[63:60] == `TAG_CONS) ||
                      (mem_rdata[63:60] == `TAG_SCONS)) && (mem_rdata[AW-1] != space);
    assign go      = full ? (state == G_DONE) : (roots_end && second);
    assign done    = (state == G_DONE) && (full || !alloc_mid);
    assign lock    = (state == G_FWD2) || (state == G_COPY1);

    assign bar_done = (state == G_WRDEST) && (dest == D_BAR);
    assign bar_res  = res;

    // Between two steps of a background collection: what comes next.
    wire take_bar   = !full && bar_req;
    wire take_chase = !full && chase_pend;
    assign bar_take = (state == G_SCAN) && take_bar;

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
            if (dest == D_REG) begin
                root_we = 1'b1; root_wdata = res;
            end else if (dest == D_MEM) begin
                mem_we = !dirty; mem_addr = dest_addr; mem_wdata = res;
            end
        end
        G_SCAN:  begin
            if (take_bar) begin
                // the word comes from the core, not from memory
            end else if (take_chase) begin
                mem_re = 1'b1; mem_addr = chase_addr;
            end else begin
                mem_re = (scan_off != free_off); mem_addr = scan_addr;
            end
        end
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
            root_c       <= {CW{1'b0}};
            scpu         <= {CW{1'b0}};
            phase        <= 1'b0;
            second       <= 1'b0;
            full         <= 1'b0;
            amode        <= 1'b0;
            atop_off     <= HALFA;
            ufloor       <= {AW{1'b0}};
            pshift       <= {SW{1'b0}};
            trig         <= HALFA >> START_SHIFT;
            ulive        <= {AW{1'b0}};
            cur          <= 64'd0;
            dest         <= D_REG;
            kind         <= K_SCAN;
            dest_addr    <= {AW{1'b0}};
            dirty        <= 1'b0;
            chase_pend   <= 1'b0;
            chase_addr   <= {AW{1'b0}};
            car_v        <= 64'd0;
            cdr_v        <= 64'd0;
            res          <= 64'd0;
            copied       <= 1'b0;
            new_addr     <= {AW{1'b0}};
            gc_count     <= 32'd0;
            cells_copied <= 32'd0;
        end else begin
            if (!stall) begin
                case (state)
                G_IDLE: begin
                    if (start) begin
                        space      <= ~space;        // flip
                        ufloor     <= used;
                        pshift     <= sh_c;
                        free_off   <= {AW{1'b0}};
                        scan_off   <= {AW{1'b0}};
                        atop_off   <= HALFA;
                        root_i     <= 6'd16;         // the normal world's registers first
                        root_c     <= start_cpu;     // ... of the processor that asked
                        scpu       <= start_cpu;
                        phase      <= 1'b0;
                        second     <= 1'b0;
                        full       <= start_full || (CONCURRENT == 0);
                        amode      <= !(start_full || (CONCURRENT == 0));
                        chase_pend <= 1'b0;
                        dirty      <= 1'b0;
                        gc_count   <= gc_count + 1'b1;
                        state      <= G_ROOT;
                    end
                end

                // A full collection scans between the two parts, to
                // measure `ulive`.
                G_ROOT: begin
                    if (roots_end) begin
                        if (!second && !full) begin
                            second <= 1'b1;
                            root_i <= 6'd0;
                            root_c <= {CW{1'b0}};
                        end else begin
                            phase <= 1'b1;
                            state <= G_SCAN;
                        end
                    end else if (!root_old) begin
                        // nothing to redirect
                        root_i <= root_nxt;
                        root_c <= rootc_nxt;
                    end else begin
                        cur   <= root_rdata;
                        dest  <= D_REG;
                        kind  <= K_SCAN;
                        state <= G_FWD;
                    end
                end

                G_FWD: begin
                    copied <= 1'b0;
                    if (cur_in_from) begin
                        state <= G_FWD2;
                    end else if (dest == D_BAR) begin
                        res   <= cur;            // nothing to do; answer anyway
                        state <= G_WRDEST;
                    end else if (phase == 1'b1) begin
                        if (kind == K_SCAN) scan_off <= scan_off + 1'b1;
                        state <= G_SCAN;
                    end else begin
                        state <= G_NEXT;
                    end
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
                        if (full) begin
                            cur       <= cdr_v;
                            dest      <= D_MEM;
                            dest_addr <= new_addr | A_ONE;
                            state     <= G_FWD;
                        end else begin
                            chase_pend <= 1'b1;
                            chase_addr <= new_addr | A_ONE;
                        end
                    end
                    if (!(copied && (LINEARIZE != 0) && full)) begin
                        if (phase == 1'b1) begin
                            if (kind == K_SCAN) scan_off <= scan_off + 1'b1;
                            state <= G_SCAN;
                        end else begin
                            state <= G_NEXT;
                        end
                    end
                end

                G_NEXT: begin
                    if (phase == 1'b0) begin
                        root_i <= root_nxt;
                        root_c <= rootc_nxt;
                        state  <= G_ROOT;
                    end else begin
                        if (kind == K_SCAN) scan_off <= scan_off + 1'b1;
                        state <= G_SCAN;
                    end
                end

                // The only place a background collection can be interrupted.
                G_SCAN: begin
                    if (take_bar) begin
                        cur   <= bar_word;
                        dest  <= D_BAR;
                        kind  <= K_BAR;
                        state <= G_FWD;
                    end else if (take_chase) begin
                        chase_pend <= 1'b0;
                        dest       <= D_MEM;
                        dest_addr  <= chase_addr;
                        dirty      <= 1'b0;
                        kind       <= K_CHASE;
                        state      <= G_SCAN2;
                    end else if (scan_off != free_off) begin
                        dest      <= D_MEM;
                        dest_addr <= scan_addr;
                        dirty     <= 1'b0;
                        kind      <= K_SCAN;
                        state     <= G_SCAN2;
                    end else if (full && !second) begin
                        // Everything the normal world's registers reach has
                        // been copied. Now the rest.
                        ulive  <= {1'b0, free_off[AW-1:1]};
                        second <= 1'b1;
                        phase  <= 1'b0;
                        root_i <= 6'd0;
                        root_c <= {CW{1'b0}};
                        state  <= G_ROOT;
                    end else begin
                        state <= G_DONE;
                    end
                end

                // A word with nothing to redirect is finished here.
                G_SCAN2: begin
                    cur <= mem_rdata;
                    if (scan_old) begin
                        state <= G_FWD;
                    end else begin
                        if (kind == K_SCAN) scan_off <= scan_off + 1'b1;
                        state <= G_SCAN;
                    end
                end

                // The program goes back to allocating upward from the end of
                // the copies, but not in the middle of creating a cell.
                G_DONE: begin
                    if (full || !alloc_mid) begin
                        amode <= 1'b0;
                        trig  <= trig_new;
                        state <= G_IDLE;
                    end
                end

                default: state <= G_IDLE;
                endcase
            end

            // The program wrote the word a step is working on. This cannot
            // be the cycle the step read it in: the port serves one request.
            if (amode && core_we && (dest == D_MEM) && (core_addr == dest_addr))
                dirty <= 1'b1;

            // Allocation by the core. A full collection never overlaps one.
            if (alloc_bump && !core_stall) begin
                if (amode) atop_off <= atop_nxt;
                else       free_off <= free_off + A_TWO;
            end
        end
    end

    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_gc) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire [(AW)-1:0] m_halfa = {1'b1, {(AW-1){1'b0}}};
    wire [(AW)-1:0] m_floor = amode ? ufloor : free_off;
    wire [(AW)-1:0] m_room = atop_off - m_floor;
    wire [(AW)-1:0] m_avail = (m_room > reserve) ? (m_room - reserve) : {AW{1'b0}};
    wire [(AW)-1:0] m_avail2 = (m_avail >= 5'd2) ? (m_avail - 5'd2) : {AW{1'b0}};
    wire [(2*AW+2)-1:0] m_reach = {{(AW+1){1'b0}}, m_avail2, 1'b0} << pshift;
    wire [(AW+1)-1:0] m_wrem = {1'b0, ufloor - scan_off} + {1'b0, ufloor - free_off};
    wire m_roots_end = (state == 4'd1) && (root_i == (second ? 6'd33 : 6'd32));
    reg _sva_past_0 = 0;
    reg _sva_past_1 = 0;
    reg _sva_past_2 = 0;
    reg _sva_past_3 = 0;
    reg [((AW-1)-(1)+1)-1:0] _sva_past_4 = 0;
    reg [(AW)-1:0] _sva_past_5 = 0;
    reg _sva_past_6 = 0;
    reg _sva_past_7 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= (state == 4'd0) && start && !stall;
        _sva_past_1 <= start_cpu;
        _sva_past_2 <= space;
        _sva_past_3 <= (state == 4'd9) && !stall && !(!full && bar_req) && !(!full && chase_pend) && (scan_off == free_off) && full && !second;
        _sva_past_4 <= free_off[AW-1:1];
        _sva_past_5 <= ulive;
        _sva_past_6 <= amode && core_we && (dest == 2'd1) && (core_addr == dest_addr) && !((state == 4'd9) && !stall && !(!full && bar_req) && (chase_pend || (scan_off != free_off)));
        _sva_past_7 <= (state == 4'd4) && !stall;
    end
    cons64_gc_assumptions #(.AW(AW), .NCPU(NCPU), .LINEARIZE(LINEARIZE), .CONCURRENT(CONCURRENT), .START_SHIFT(START_SHIFT), .CROWD_SHIFT(CROWD_SHIFT), .GC_EAGER(GC_EAGER), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .start(start), .start_full(start_full), .start_cpu(start_cpu), .idle(idle), .go(go), .done(done), .lock(lock), .core_we(core_we), .core_addr(core_addr), .bar_req(bar_req), .bar_word(bar_word), .bar_take(bar_take), .bar_done(bar_done), .bar_res(bar_res), .cur_space(cur_space), .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low), .want(want), .slow(slow), .ulive(ulive), .reserve(reserve), .alloc_bump(alloc_bump), .alloc_mid(alloc_mid), .core_stall(core_stall), .stall(stall), .mem_addr(mem_addr), .mem_re(mem_re), .mem_we(mem_we), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_alloc(mem_alloc), .mem_sec(mem_sec), .root_cpu(root_cpu), .root_idx(root_idx), .root_rdata(root_rdata), .root_we(root_we), .root_wdata(root_wdata), .gc_count(gc_count), .cells_copied(cells_copied));
`ifdef FORMAL
    // [reset] gc_rst_state: Collector resets to G_IDLE, space=0, free_off=0, scan_off=0, atop_off=HALFA, amode=0
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : gc_rst_state
        assert((state == 4'd0) && !space && (free_off == {AW{1'b0}}) && (scan_off == {AW{1'b0}}) && (atop_off == m_halfa) && !amode && !full && (ulive == {AW{1'b0}}));
    end
    // [output] gc_out_flags: idle, go, done, lock, and cur_space match proved model
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_flags
        assert((idle == (state == 4'd0)) && (go == (full ? (state == 4'd11) : (m_roots_end && second))) && (done == ((state == 4'd11) && (full || !alloc_mid))) && (lock == ((state == 4'd3) || (state == 4'd4))) && (cur_space == space));
    end
    // [output] gc_out_alloc_reserve: alloc_ptr, alloc_full, alloc_low (reserve check), and slow (Baker pacing) match proved model (catches reserve-off-by-one)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_alloc_reserve
        assert((alloc_full == (m_room < 5'd2)) && (alloc_low == (({1'b0, m_floor} + {1'b0, reserve}) >= {1'b0, atop_off})) && (slow == (amode && ({{(AW+1){1'b0}}, m_wrem} > m_reach))) && (alloc_ptr == (amode ? {space, atop_nxt[AW-2:0]} : {space, free_off[AW-2:0]})));
    end
    // [output] gc_out_mem_sec_tag: Moved cell preserves secure mark from pointer tag (catches moved-cells-lose-mark)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_mem_sec_tag
        assert(mem_sec == (cur[63:60] == 4'd5));
    end
    // [output] gc_out_dirty_suppresses_we: Mutator write-watch dirty bit suppresses G_WRDEST writeback
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_out_dirty_suppresses_we
        assert(((state == 4'd7) && (dest == 2'd1)) ? (mem_we == !dirty) : 1'b1);
    end
    // [action] gc_inv_regions_disjoint: Disjoint semispace invariant: scan_off <= free_off <= (amode ? ufloor : atop_off) <= atop_off <= HALFA
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_inv_regions_disjoint
        assert((scan_off <= free_off) && (amode ? ((free_off <= ufloor) && (ufloor <= atop_off)) : (free_off <= atop_off)) && (atop_off <= m_halfa));
    end
    // [action] gc_inv_even_alignment: Both allocation pointers stay 2-word cell aligned (even)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : gc_inv_even_alignment
        assert((free_off[0] == 1'b0) && (atop_off[0] == 1'b0));
    end
    // [update] gc_upd_flip_start_cpu: Collection flip starts root scan on start_cpu normal-world r16 (catches ulive-of-cpu0)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_upd_flip_start_cpu
        assert(_sva_past_0 ? ((root_c == _sva_past_1) && (scpu == _sva_past_1) && (root_i == 6'd16) && (space == !_sva_past_2)) : 1'b1);
    end
    // [update] gc_upd_ulive_in_cells: Full collection pass-1 records ulive in 2-word cells, not words (catches ulive-in-words)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_upd_ulive_in_cells
        assert(_sva_past_3 ? (ulive == {1'b0, _sva_past_4}) : (ulive == _sva_past_5));
    end
    // [update] gc_upd_dirty_watch: Concurrent core write to dest_addr sets dirty flag
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_upd_dirty_watch
        assert(_sva_past_6 ? dirty : 1'b1);
    end
    // [liveness] gc_live_lock_at_most_2_steps: Collector port lock holds across G_FWD2 -> G_COPY1 only and releases on G_COPY2/G_WRDEST
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_live_lock_at_most_2_steps
        assert(_sva_past_7 ? !lock : 1'b1);
    end
    // [cover] gc_cov_bg_collection_done: Cover: full cycle of a concurrent background collection reaching G_DONE
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_cov_bg_collection_done
        cover(done && amode);
    end
    // [cover] gc_cov_full_ulive: Cover: full collection measuring non-zero ulive and completing
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_cov_full_ulive
        cover(done && full && (ulive > 5'd0));
    end
    // [cover] gc_cov_dirty_abort: Cover: concurrent mutator write hits collector dest_addr and aborts stale writeback
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : gc_cov_dirty_abort
        cover((state == 4'd7) && (dest == 2'd1) && dirty && !mem_we);
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !((state == 4'd0) && !space && (free_off == {AW{1'b0}}) && (scan_off == {AW{1'b0}}) && (atop_off == m_halfa) && !amode && !full && (ulive == {AW{1'b0}}))) begin
        $display("ASSERTALL_FAIL gc_rst_state at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((idle == (state == 4'd0)) && (go == (full ? (state == 4'd11) : (m_roots_end && second))) && (done == ((state == 4'd11) && (full || !alloc_mid))) && (lock == ((state == 4'd3) || (state == 4'd4))) && (cur_space == space))) begin
        $display("ASSERTALL_FAIL gc_out_flags at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((alloc_full == (m_room < 5'd2)) && (alloc_low == (({1'b0, m_floor} + {1'b0, reserve}) >= {1'b0, atop_off})) && (slow == (amode && ({{(AW+1){1'b0}}, m_wrem} > m_reach))) && (alloc_ptr == (amode ? {space, atop_nxt[AW-2:0]} : {space, free_off[AW-2:0]})))) begin
        $display("ASSERTALL_FAIL gc_out_alloc_reserve at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(mem_sec == (cur[63:60] == 4'd5))) begin
        $display("ASSERTALL_FAIL gc_out_mem_sec_tag at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(((state == 4'd7) && (dest == 2'd1)) ? (mem_we == !dirty) : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_out_dirty_suppresses_we at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((scan_off <= free_off) && (amode ? ((free_off <= ufloor) && (ufloor <= atop_off)) : (free_off <= atop_off)) && (atop_off <= m_halfa))) begin
        $display("ASSERTALL_FAIL gc_inv_regions_disjoint at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((free_off[0] == 1'b0) && (atop_off[0] == 1'b0))) begin
        $display("ASSERTALL_FAIL gc_inv_even_alignment at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_0 ? ((root_c == _sva_past_1) && (scpu == _sva_past_1) && (root_i == 6'd16) && (space == !_sva_past_2)) : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_upd_flip_start_cpu at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_3 ? (ulive == {1'b0, _sva_past_4}) : (ulive == _sva_past_5))) begin
        $display("ASSERTALL_FAIL gc_upd_ulive_in_cells at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_6 ? dirty : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_upd_dirty_watch at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_7 ? !lock : 1'b1)) begin
        $display("ASSERTALL_FAIL gc_live_lock_at_most_2_steps at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_gc) ====

endmodule
