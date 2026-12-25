// cons64 processor core.
//
// A small register machine whose every register and memory word carries a
// 4-bit type tag. Tag checks happen in the same cycle as the operation, and
// no instruction can turn an integer into a pointer, so heap pointers are
// unforgeable. The synchronous ROM output is the register between the
// fetch stage and the execute stage, which also commits results.
//
// There are two worlds, each with its own sixteen registers. Reset starts in
// the secure world, which can do everything. ERET enters the normal world.
// The normal world comes back through SVC, a timer interrupt, or a fault,
// always at the fixed address VECTOR, with the reason in the CAUSE special
// register and the place to resume in EPC. A fault in the secure world
// stops the machine, as every fault did before there were two worlds.
//
// The collector can work while the program runs (see cons64_gc.v). The
// core's part in that is the read barrier: a pointer loaded from memory that
// still points into the old half of the heap is not put in a register. The
// core hands it to the collector and waits for the pointer to the moved
// cell. Registers therefore only ever hold pointers into the new half.
//
// There may be several of these cores on one heap (see cons64_top.v). Each
// has its own registers, program counter, world, EPC, CAUSE and timer. The
// kernel's root pointer KSTATE, SECLIMIT and RESERVE are shared: every core
// keeps a copy, and a write by one reaches them all in the same cycle. Core 0
// starts at reset. The others wait until some core writes a code address to
// the BOOT special register, and start there, in the secure world. `hold`
// stops a core before its next instruction, so that a collection can start
// with every core between instructions. XCHG is the atomic instruction.
`include "cons64_defs.vh"

module cons64_core #(
    parameter AW  = 12,   // heap address width (words)
    parameter PCW = 14,   // code address width, must be <= 14
    parameter CPU  = 0,   // this processor's number
    parameter NCPU = 1,   // how many processors share the heap
    parameter VECTOR    = 1,  // where the normal world enters the secure world
    // For testing the two protection checks separately. Bit 0: the core
    // refuses to dereference a secure pointer in the normal world. Bit 1 is
    // the same rule enforced again at the memory; see cons64_top.v.
    parameter SEC_CHECK = 3
) (
    input  wire           clk,
    input  wire           rst,
    // code ROM, synchronous read
    output wire [PCW-1:0] rom_addr,
    input  wire [31:0]    rom_q,
    // heap memory, one port, shared with the collector. Read data arrives
    // the cycle after the request is accepted. While `stall` is high the
    // request has not been accepted: the whole core holds still and keeps
    // asking.
    input  wire           stall,
    output reg  [AW-1:0]  mem_addr,
    output reg            mem_re,
    output reg            mem_we,
    output reg  [63:0]    mem_wdata,
    input  wire [63:0]    mem_rdata,
    output reg            mem_alloc,  // this write creates a cell
    output reg            mem_sec,    // ... and the cell is secure
    input  wire           mem_fault,  // the memory refused this request
    // allocator (owned by the collector)
    input  wire [AW-1:0]  alloc_ptr,
    input  wire           alloc_full,
    input  wire           alloc_low,  // fewer than `reserve` words are free
    input  wire [AW-1:0]  ulive,      // cells the normal world held at the last collection
    output wire [AW-1:0]  reserve,
    output reg            alloc_bump,
    // collector control
    output reg            gc_start,   // held until `gc_ack`
    output reg            gc_full,    // ... a collection that holds the core until it ends
    input  wire           gc_ack,     // the collection asked for starts this cycle
    input  wire           gc_idle,    // no collection is in progress
    input  wire           gc_go,      // the core may run again
    input  wire           gc_want,    // room is short: start a background collection
    input  wire           gc_slow,    // allocating now would outrun the collector
    input  wire           gc_space,   // which half of the heap is the new one
    output wire           gc_waiting, // this cycle is spent waiting for the collector
    output wire           gc_wish,    // will ask for a collection as soon as there is none
    // read barrier
    output reg            bar_req,
    output wire [63:0]    bar_word,
    input  wire           bar_done,
    input  wire [63:0]    bar_res,
    // the other processors
    input  wire           hold,       // do not begin another instruction
    output wire           parked,     // stopped between two instructions
    output wire           mem_lock,   // in the middle of XCHG: the memory may
                                      // serve no other processor
    // A special register this core writes, and what every core writes,
    // this one included.
    output wire               spw_we,
    output wire [3:0]         spw_idx,
    output wire [63:0]        spw_data,
    input  wire [NCPU-1:0]    spi_we,
    input  wire [4*NCPU-1:0]  spi_idx,
    input  wire [64*NCPU-1:0] spi_data,
    // collector access to the GC roots: both worlds' registers (0..31)
    // and the KSTATE special register (32)
    input  wire [5:0]     root_idx,
    output wire [63:0]    root_rdata,
    input  wire           root_we,
    input  wire [63:0]    root_wdata,
    // status
    output wire           halted,
    output wire           trapped,
    output reg  [3:0]     cause,
    output wire           retire,
    output wire [PCW-1:0] cur_pc,    // address of the instruction in execute
    output wire           world_ns,  // 1 while in the normal world
    // console
    output wire           out_valid,
    output wire [63:0]    out_data
);
    localparam S_FETCH  = 4'd0,
               S_EXEC   = 4'd1,
               S_LOAD   = 4'd2,
               S_CONS2  = 4'd3,
               S_GCWAIT = 4'd4,   // waiting for a collection this instruction started
               S_GCCHK  = 4'd5,
               S_HALT   = 4'd6,
               S_TRAP   = 4'd7,
               S_BAR    = 4'd8,   // waiting for the collector to redirect a loaded pointer
               S_GCIDLE = 4'd9,   // waiting for a background collection to end
               S_PARK   = 4'd10,  // not started yet
               S_XW     = 4'd11;  // XCHG: write the register into the cell

    // why this instruction started a collection
    localparam W_ALLOC = 2'd0,    // no room for a cell
               W_EXPL  = 2'd1,    // it is a GC instruction
               W_BG    = 2'd2;    // room is getting short

    localparam [AW-1:0] A_ONE = {{(AW-1){1'b0}}, 1'b1};
    localparam [31:0]   CPU_I  = CPU;
    localparam [31:0]   NCPU_I = NCPU;
    localparam [59:0]   CPU_W  = {28'd0, CPU_I};
    localparam [59:0]   NCPU_W = {28'd0, NCPU_I};

    reg [3:0]     state, nstate;
    reg [PCW-1:0] pc;
    reg [1:0]     gc_why, gc_why_n;
    reg [63:0]    bar_hold;

    // Register file: 0..15 belong to the secure world, 16..31 to the normal
    // world. r0 of each is never written and always reads NIL.
    reg [63:0] regs [0:31];

    reg           ns;         // 0 = secure world, 1 = normal world
    reg [PCW-1:0] epc;
    reg [3:0]     ecause;
    reg [63:0]    kstate;
    reg [31:0]    timer;
    reg           tpend;      // the timer ran out; interrupt before the next instruction
    reg [PCW:0]   seclimit;
    reg [AW-1:0]  reserve_r;

    wire [5:0]  op    = rom_q[31:26];
    wire [3:0]  rd    = rom_q[25:22];
    wire [3:0]  ra    = rom_q[21:18];
    wire [3:0]  rb    = rom_q[17:14];
    wire [17:0] imm18 = rom_q[17:0];
    wire [13:0] imm14 = rom_q[13:0];

    // GETU reads its source from the normal world's registers.
    wire        a_bank = (op == `OP_GETU) ? 1'b1 : ns;
    wire [63:0] vd = regs[{ns, rd}];
    wire [63:0] va = regs[{a_bank, ra}];
    wire [63:0] vb = regs[{ns, rb}];

    wire [3:0]  td = vd[63:60];
    wire [3:0]  ta = va[63:60];
    wire [3:0]  tb = vb[63:60];
    wire [59:0] pd = vd[59:0];
    wire [59:0] pa = va[59:0];
    wire [59:0] pb = vb[59:0];

    wire both_fix = (ta == `TAG_FIXNUM) && (tb == `TAG_FIXNUM);
    wire [59:0] prod = pa * pb;

    wire [PCW-1:0] pc_plus1 = pc + 1'b1;

    wire in_sec  = ({1'b0, pc} < seclimit);   // this instruction is secure code
    wire priv_op = (op == `OP_HALT) || (op == `OP_SCONS) || (op == `OP_ERET) ||
                   (op == `OP_MFS)  || (op == `OP_MTS)   || (op == `OP_GETU) ||
                   (op == `OP_SETU) || (op == `OP_OUT);
    wire is_scons = (op == `OP_SCONS);
    // May this world dereference a secure pointer?
    wire sec_ok   = !ns || ((SEC_CHECK & 1) == 0);
    // The normal world runs out of heap while `reserve` words are still free,
    // so the kernel always has room to deal with it.
    wire full_now = alloc_full || (ns && alloc_low);
    wire a_cell = (ta == `TAG_CONS) || ((ta == `TAG_SCONS) && sec_ok);
    // The word just read is a pointer into the half being vacated.
    wire load_old = ((mem_rdata[63:60] == `TAG_CONS) ||
                     (mem_rdata[63:60] == `TAG_SCONS)) &&
                    (mem_rdata[AW-1] != gc_space);
    wire d_cell = (td == `TAG_CONS) || ((td == `TAG_SCONS) && sec_ok);

    reg            rd_we;
    reg [63:0]     rd_wdata;
    reg [PCW-1:0]  pc_next;
    reg            redirect;   // discard the sequential fetch on a taken branch
    reg            fin;        // instruction completes this cycle
    reg            trap;
    reg [3:0]      trap_cause;
    reg            rd_user;    // the register write goes to the normal world
    reg            kenter;     // enter the secure world at VECTOR
    reg [3:0]      kcause;
    reg [PCW-1:0]  kepc;
    reg            do_eret, do_out;
    reg            sp_we;      // write special register `rd` with va
    reg            woke;       // a wait for an interrupt ends
    reg            pacing;     // a CONS is waiting for the collector to catch up

    // Fetch the successor as the current instruction commits. Otherwise,
    // reread the current PC to hold rom_q through heap and collector stalls.
    // On a redirect, S_FETCH replaces the discarded word with the target.
    assign rom_addr = fin ? pc_plus1 : pc;

    always @* begin
        nstate        = state;
        rd_we         = 1'b0;
        rd_wdata      = 64'd0;
        mem_addr      = {AW{1'b0}};
        mem_re        = 1'b0;
        mem_we        = 1'b0;
        mem_wdata     = 64'd0;
        alloc_bump    = 1'b0;
        gc_start      = 1'b0;
        gc_full       = 1'b0;
        gc_why_n      = gc_why;
        bar_req       = 1'b0;
        pacing        = 1'b0;
        pc_next       = pc_plus1;
        redirect      = 1'b0;
        fin           = 1'b0;
        trap          = 1'b0;
        trap_cause    = `CAUSE_NONE;
        mem_alloc     = 1'b0;
        mem_sec       = 1'b0;
        rd_user       = 1'b0;
        kenter        = 1'b0;
        kcause        = `CAUSE_NONE;
        kepc          = pc;
        do_eret       = 1'b0;
        do_out        = 1'b0;
        sp_we         = 1'b0;
        woke          = 1'b0;

        case (state)
        S_FETCH: nstate = S_EXEC;

        S_EXEC: begin
            if (hold) begin
                // Another processor is starting a collection, or the
                // machine has stopped: wait here, between instructions.
            end else if (ns && tpend) begin
                // Timer interrupt, taken between instructions.
                kenter = 1'b1; kcause = `CAUSE_TIMER;
            end else if (ns == in_sec) begin
                // Neither world may execute the other's code.
                trap = 1'b1; trap_cause = `CAUSE_PROT;
            end else if (ns && priv_op) begin
                trap = 1'b1; trap_cause = `CAUSE_PRIV;
            end else
            case (op)
            `OP_HALT: nstate = S_HALT;

            `OP_SVC: begin
                if (ns) begin
                    kenter = 1'b1; kcause = `CAUSE_SVC; kepc = pc_plus1;
                end else begin trap = 1'b1; trap_cause = `CAUSE_ILLEGAL; end
            end
            `OP_ERET: begin
                do_eret = 1'b1; pc_next = epc; redirect = 1'b1; fin = 1'b1;
            end
            `OP_MFS: begin
                rd_we = 1'b1; fin = 1'b1;
                case (ra)
                `SP_EPC:      rd_wdata = {`TAG_CODE, {(60-PCW){1'b0}}, epc};
                `SP_CAUSE:    rd_wdata = {`TAG_FIXNUM, 56'd0, ecause};
                `SP_KSTATE:   rd_wdata = kstate;
                `SP_TIMER:    rd_wdata = {`TAG_FIXNUM, 28'd0, timer};
                `SP_SECLIMIT: rd_wdata = {`TAG_FIXNUM, {(59-PCW){1'b0}}, seclimit};
                `SP_RESERVE:  rd_wdata = {`TAG_FIXNUM, {(60-AW){1'b0}}, reserve_r};
                `SP_ULIVE:    rd_wdata = {`TAG_FIXNUM, {(60-AW){1'b0}}, ulive};
                `SP_CPU:      rd_wdata = {`TAG_FIXNUM, CPU_W};
                `SP_NCPU:     rd_wdata = {`TAG_FIXNUM, NCPU_W};
                default: begin
                    rd_we = 1'b0; fin = 1'b0;
                    trap = 1'b1; trap_cause = `CAUSE_ILLEGAL;
                end
                endcase
            end
            `OP_MTS: begin
                if (rd == `SP_WAIT) begin
                    // Stay on this instruction until an interrupt is
                    // pending, and take it as the wake-up: an idle
                    // processor uses no memory and no kernel time.
                    if (tpend) begin woke = 1'b1; fin = 1'b1; end
                end else
                if (rd == `SP_KSTATE || rd == `SP_KICK ||
                    ((rd == `SP_EPC || rd == `SP_BOOT) && ta == `TAG_CODE) ||
                    ((rd == `SP_TIMER || rd == `SP_SECLIMIT || rd == `SP_RESERVE)
                     && ta == `TAG_FIXNUM)) begin
                    sp_we = 1'b1; fin = 1'b1;
                end else if (rd == `SP_EPC || rd == `SP_BOOT || rd == `SP_TIMER ||
                             rd == `SP_SECLIMIT || rd == `SP_RESERVE) begin
                    trap = 1'b1; trap_cause = `CAUSE_TYPE;
                end else begin trap = 1'b1; trap_cause = `CAUSE_ILLEGAL; end
            end
            `OP_GETU: begin
                rd_we = 1'b1; rd_wdata = va; fin = 1'b1;
            end
            `OP_SETU: begin
                rd_we = 1'b1; rd_user = 1'b1; rd_wdata = va; fin = 1'b1;
            end
            `OP_OUT: begin
                do_out = 1'b1; fin = 1'b1;
            end

            `OP_LI: begin
                rd_we = 1'b1;
                rd_wdata = {`TAG_FIXNUM, {42{imm18[17]}}, imm18};
                fin = 1'b1;
            end
            `OP_LSYM: begin
                rd_we = 1'b1;
                rd_wdata = {`TAG_SYMBOL, 42'd0, imm18};
                fin = 1'b1;
            end
            `OP_MOV: begin
                rd_we = 1'b1;
                rd_wdata = va;
                fin = 1'b1;
            end

            // Arithmetic is defined on fixnums only; anything else traps.
            `OP_ADD: begin
                if (both_fix) begin
                    rd_we = 1'b1; rd_wdata = {`TAG_FIXNUM, pa + pb}; fin = 1'b1;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end
            `OP_SUB: begin
                if (both_fix) begin
                    rd_we = 1'b1; rd_wdata = {`TAG_FIXNUM, pa - pb}; fin = 1'b1;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end
            `OP_MUL: begin
                if (both_fix) begin
                    rd_we = 1'b1; rd_wdata = {`TAG_FIXNUM, prod}; fin = 1'b1;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end
            `OP_ADDI: begin
                if (ta == `TAG_FIXNUM) begin
                    rd_we = 1'b1;
                    rd_wdata = {`TAG_FIXNUM, pa + {{46{imm14[13]}}, imm14}};
                    fin = 1'b1;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end

            // CONS and SCONS are the only ways to create a heap pointer.
            // With no room, collect, and wait for it: a collection that is
            // already running may be all that is needed. With room getting
            // short, start a background collection and carry on.
            `OP_CONS, `OP_SCONS: begin
                if (full_now) begin
                    if (gc_idle) begin
                        gc_start = 1'b1; gc_full = 1'b1;
                        if (gc_ack) begin
                            gc_why_n = W_ALLOC;
                            nstate = S_GCWAIT;
                        end
                    end else nstate = S_GCIDLE;
                end else if (gc_want) begin
                    gc_start = 1'b1;
                    if (gc_ack) begin
                        gc_why_n = W_BG;
                        nstate = S_GCWAIT;
                    end
                end else if (gc_slow) begin
                    // Let the collector catch up; ask again next cycle.
                    pacing = 1'b1;
                end else begin
                    mem_we = 1'b1; mem_addr = alloc_ptr; mem_wdata = va;
                    mem_alloc = 1'b1; mem_sec = is_scons;
                    nstate = S_CONS2;
                end
            end

            // CAR/CDR of NIL is NIL, as in Lisp. Any other non-cons traps.
            // A secure cell opens only in the secure world.
            `OP_CAR, `OP_CDR: begin
                if (ta == `TAG_NIL) begin
                    rd_we = 1'b1; rd_wdata = `WORD_NIL; fin = 1'b1;
                end else if (a_cell) begin
                    mem_re = 1'b1;
                    mem_addr = (op == `OP_CDR) ? (pa[AW-1:0] | A_ONE) : pa[AW-1:0];
                    if (mem_fault) begin trap = 1'b1; trap_cause = `CAUSE_PROT; end
                    else nstate = S_LOAD;
                end else if (ta == `TAG_SCONS) begin
                    trap = 1'b1; trap_cause = `CAUSE_PROT;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end

            `OP_SETCAR, `OP_SETCDR: begin
                if (d_cell) begin
                    mem_we = 1'b1;
                    mem_addr = (op == `OP_SETCDR) ? (pd[AW-1:0] | A_ONE) : pd[AW-1:0];
                    mem_wdata = va;
                    if (mem_fault) begin trap = 1'b1; trap_cause = `CAUSE_PROT; end
                    else fin = 1'b1;
                end else if (td == `TAG_SCONS) begin
                    trap = 1'b1; trap_cause = `CAUSE_PROT;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end

            `OP_JMP: begin
                pc_next = imm18[PCW-1:0]; redirect = 1'b1; fin = 1'b1;
            end
            `OP_JAL: begin
                rd_we = 1'b1;
                rd_wdata = {`TAG_CODE, {(60-PCW){1'b0}}, pc_plus1};
                pc_next = imm18[PCW-1:0];
                redirect = 1'b1;
                fin = 1'b1;
            end
            // A code pointer to a fixed address, for passing functions around.
            // The address comes from the program text, never from data.
            `OP_LCODE: begin
                rd_we = 1'b1;
                rd_wdata = {`TAG_CODE, {(60-PCW){1'b0}}, imm18[PCW-1:0]};
                fin = 1'b1;
            end
            // Indirect jumps only go through CODE-tagged words.
            `OP_JR: begin
                if (ta == `TAG_CODE) begin
                    pc_next = pa[PCW-1:0]; redirect = 1'b1; fin = 1'b1;
                end else begin trap = 1'b1; trap_cause = `CAUSE_JUMP; end
            end

            // BEQ/BNE compare whole words: this is Lisp EQ.
            `OP_BEQ, `OP_BNE: begin
                if ((vd == va) == (op == `OP_BEQ)) begin
                    pc_next = imm14[PCW-1:0];
                    redirect = 1'b1;
                end
                fin = 1'b1;
            end
            `OP_BLT: begin
                if ((td == `TAG_FIXNUM) && (ta == `TAG_FIXNUM)) begin
                    if ($signed(pd) < $signed(pa)) begin
                        pc_next = imm14[PCW-1:0];
                        redirect = 1'b1;
                    end
                    fin = 1'b1;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end
            // Type-test branches; the tag literal sits in the ra field.
            `OP_BTAG, `OP_BNTAG: begin
                if ((td == ra) == (op == `OP_BTAG)) begin
                    pc_next = imm14[PCW-1:0];
                    redirect = 1'b1;
                end
                fin = 1'b1;
            end

            `OP_GC: begin
                if (gc_idle) begin
                    gc_start = 1'b1; gc_full = 1'b1;
                    if (gc_ack) begin
                        gc_why_n = W_EXPL;
                        nstate = S_GCWAIT;
                    end
                end else nstate = S_GCIDLE;
            end

            // Exchange rd with the car of the cell ra points to. From the
            // read to the write the memory serves no other processor, so of
            // two processors exchanging with the same cell, one sees what
            // the other left. The value read goes through the read barrier
            // like any other.
            `OP_XCHG: begin
                if (a_cell) begin
                    mem_re = 1'b1; mem_addr = pa[AW-1:0];
                    if (mem_fault) begin trap = 1'b1; trap_cause = `CAUSE_PROT; end
                    else nstate = S_LOAD;
                end else if (ta == `TAG_SCONS) begin
                    trap = 1'b1; trap_cause = `CAUSE_PROT;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end

            default: begin trap = 1'b1; trap_cause = `CAUSE_ILLEGAL; end
            endcase
        end

        // The read barrier: a pointer into the old half of the heap goes
        // to the collector first.
        S_LOAD: begin
            if (load_old) begin
                bar_req = 1'b1; nstate = S_BAR;
            end else if (op == `OP_XCHG) begin
                nstate = S_XW;
            end else begin
                rd_we = 1'b1; rd_wdata = mem_rdata; fin = 1'b1;
            end
        end

        S_BAR: begin
            bar_req = 1'b1;
            if (bar_done) begin
                if (op == `OP_XCHG) nstate = S_XW;
                else begin rd_we = 1'b1; rd_wdata = bar_res; fin = 1'b1; end
            end
        end

        // The second half of XCHG. `bar_hold` has the value that was read.
        S_XW: begin
            mem_we = 1'b1; mem_addr = pa[AW-1:0]; mem_wdata = vd;
            rd_we = 1'b1; rd_wdata = bar_hold; fin = 1'b1;
        end

        S_PARK: nstate = S_PARK;

        S_CONS2: begin
            mem_we = 1'b1; mem_addr = alloc_ptr | A_ONE; mem_wdata = vb;
            mem_alloc = 1'b1; mem_sec = is_scons;
            rd_we = 1'b1;
            rd_wdata = {is_scons ? `TAG_SCONS : `TAG_CONS, {(60-AW){1'b0}}, alloc_ptr};
            alloc_bump = 1'b1;
            fin = 1'b1;
        end

        // The registers have changed, so anything but a GC instruction
        // starts again from the top.
        S_GCWAIT: begin
            if (gc_go) begin
                if (gc_why == W_EXPL)    fin = 1'b1;
                else if (gc_why == W_BG) nstate = S_EXEC;
                else                     nstate = S_GCCHK;
            end
        end

        S_GCIDLE: if (gc_idle) nstate = S_EXEC;

        // After an allocation-triggered collection, retry the CONS, or trap
        // if the live data really does fill the heap.
        S_GCCHK: begin
            if (full_now) begin trap = 1'b1; trap_cause = `CAUSE_OOM; end
            else nstate = S_EXEC;
        end

        S_HALT: nstate = S_HALT;
        S_TRAP: nstate = S_TRAP;
        default: nstate = S_TRAP;
        endcase

        if (fin)  nstate = redirect ? S_FETCH : S_EXEC;
        // A fault in the normal world is the kernel's to handle. A fault in
        // the secure world stops the machine.
        if (trap) begin
            if (ns) begin kenter = 1'b1; kcause = trap_cause; end
            else nstate = S_TRAP;
        end
        if (kenter) nstate = S_FETCH;
    end

    integer i, j;
    always @(posedge clk) begin
        if (rst) begin
            state       <= (CPU == 0) ? S_FETCH : S_PARK;
            pc          <= {PCW{1'b0}};
            cause       <= `CAUSE_NONE;
            gc_why      <= W_ALLOC;
            bar_hold    <= 64'd0;
            ns          <= 1'b0;
            epc         <= {PCW{1'b0}};
            ecause      <= `CAUSE_NONE;
            kstate      <= `WORD_NIL;
            timer       <= 32'd0;
            tpend       <= 1'b0;
            seclimit    <= {1'b1, {PCW{1'b0}}};   // everything is secure code
            reserve_r   <= {AW{1'b0}};
            for (i = 0; i < 32; i = i + 1) regs[i] <= `WORD_NIL;
        end else begin
          if (!stall) begin
            state       <= nstate;
            gc_why      <= gc_why_n;
            if (state == S_LOAD) bar_hold <= mem_rdata;
            if (state == S_BAR && bar_done) bar_hold <= bar_res;
            if (kenter) begin
                ns     <= 1'b0;
                ecause <= kcause;
                epc    <= kepc;
                pc     <= VECTOR;
                if (kcause == `CAUSE_TIMER) tpend <= 1'b0;
            end else if (fin) begin
                pc <= pc_next;
            end
            if (trap && !ns) cause <= trap_cause;
            if (do_eret) ns <= 1'b1;
            if (woke) tpend <= 1'b0;

            // The timer counts instructions the normal world completes, not
            // clock cycles, so cache misses and collections do not change
            // where a program is interrupted.
            if (fin && ns && timer != 32'd0) begin
                timer <= timer - 1'b1;
                if (timer == 32'd1) tpend <= 1'b1;
            end

            if (sp_we) begin
                case (rd)
                `SP_EPC:      epc       <= pa[PCW-1:0];
                `SP_TIMER:    begin timer <= pa[31:0]; tpend <= 1'b0; end
                default: ;
                endcase
            end

            if (root_we) begin
                if (root_idx[5]) kstate <= root_wdata;
                else if (root_idx[3:0] != 4'd0) regs[root_idx[4:0]] <= root_wdata;
            end else if (rd_we && rd != 4'd0) begin
                regs[{rd_user | ns, rd}] <= rd_wdata;
            end
          end

          // What the processors wrote to the shared special registers this
          // cycle, this one included; it reaches a core even while that core
          // is waiting for the memory. Of two writes to one register in the
          // same cycle, the lower-numbered processor's is the one that
          // stays. KICK and BOOT are signals, not registers: KICK interrupts
          // every other processor, and BOOT starts those still waiting.
          for (j = NCPU - 1; j >= 0; j = j - 1) begin
              if (spi_we[j]) begin
                  case (spi_idx[4*j +: 4])
                  `SP_KSTATE:   kstate    <= spi_data[64*j +: 64];
                  `SP_SECLIMIT: seclimit  <= spi_data[64*j +: PCW+1];
                  `SP_RESERVE:  reserve_r <= spi_data[64*j +: AW];
                  `SP_KICK:     if (j != CPU) tpend <= 1'b1;
                  `SP_BOOT:     if (state == S_PARK) begin
                                    state <= S_FETCH;
                                    pc    <= spi_data[64*j +: PCW];
                                end
                  default: ;
                  endcase
              end
          end
        end
    end

    assign root_rdata = root_idx[5] ? kstate : regs[root_idx[4:0]];
    assign bar_word   = (state == S_LOAD) ? mem_rdata : bar_hold;
    assign gc_waiting = (state == S_GCWAIT) || (state == S_GCIDLE) || (state == S_BAR) ||
                        pacing;
    assign gc_wish    = (state == S_GCIDLE);
    assign parked     = ((state == S_EXEC) && hold) || (state == S_PARK) ||
                        (state == S_HALT) || (state == S_TRAP);
    assign mem_lock   = (op == `OP_XCHG) &&
                        ((state == S_LOAD) || (state == S_BAR) || (state == S_XW));
    assign spw_we     = sp_we && !stall;
    assign spw_idx    = rd;
    assign spw_data   = va;
    assign halted     = (state == S_HALT);
    assign trapped    = (state == S_TRAP);
    assign retire     = fin && !stall;
    assign cur_pc     = pc;
    assign world_ns   = ns;
    assign reserve    = reserve_r;
    assign out_valid  = do_out && !stall;
    assign out_data   = va;

    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_core) ====
    reg _sva_past_valid = 1'b0;
    reg _sva_past_rst = 1'b1;
    wire [(6)-1:0] m_op = rom_q[31:26];
    wire [(4)-1:0] m_rd = rom_q[25:22];
    wire [(4)-1:0] m_ra = rom_q[21:18];
    wire [(4)-1:0] m_rb = rom_q[17:14];
    wire [(18)-1:0] m_imm18 = rom_q[17:0];
    wire [(14)-1:0] m_imm14 = rom_q[13:0];
    wire m_abank = (m_op == 6'h1D) ? 1'b1 : ns;
    wire [(64)-1:0] m_vd = regs[{ns, m_rd}];
    wire [(64)-1:0] m_va = regs[{m_abank, m_ra}];
    wire [(64)-1:0] m_vb = regs[{ns, m_rb}];
    wire m_in_sec = ({1'b0, pc} < seclimit);
    wire m_priv_op = (m_op == 6'h01) || (m_op == 6'h18) || (m_op == 6'h1A) || (m_op == 6'h1B) || (m_op == 6'h1C) || (m_op == 6'h1D) || (m_op == 6'h1E) || (m_op == 6'h1F);
    wire m_exec_go = (state == 4'd1) && !hold && !(ns && tpend) && !(ns == m_in_sec) && !(ns && m_priv_op);
    wire m_load_old = ((mem_rdata[63:60] == 4'd1) || (mem_rdata[63:60] == 4'd5)) && (mem_rdata[AW-1] != gc_space);
    wire m_full_now = alloc_full || (ns && alloc_low);
    reg _sva_past_0 = 0;
    reg [(32)-1:0] _sva_past_1 = 0;
    reg _sva_past_2 = 0;
    reg _sva_past_3 = 0;
    reg [(PCW)-1:0] _sva_past_4 = 0;
    reg _sva_past_5 = 0;
    reg _sva_past_6 = 0;
    reg _sva_past_7 = 0;
    reg _sva_past_8 = 0;
    reg [(32)-1:0] _sva_past_9 = 0;
    reg _sva_past_10 = 0;
    reg _sva_past_11 = 0;
    reg [(PCW)-1:0] _sva_past_12 = 0;
    reg _sva_past_13 = 0;
    reg [(4)-1:0] _sva_past_14 = 0;
    reg [(4)-1:0] _sva_past_15 = 0;
    reg _sva_past_16 = 0;
    reg [(64)-1:0] _sva_past_17 = 0;
    reg _sva_past_18 = 0;
    reg [(64)-1:0] _sva_past_19 = 0;
    reg _sva_past_20 = 0;
    reg _sva_past_21 = 0;
    reg _sva_past_22 = 0;
    reg _sva_past_23 = 0;
    reg [(4)-1:0] _sva_past_24 = 0;
    reg _sva_past_25 = 0;
    reg _sva_past_26 = 0;
    reg _sva_past_27 = 0;
    reg [(18)-1:0] _sva_past_28 = 0;
    reg _sva_past_29 = 0;
    reg _sva_past_30 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_31 = 0;
    reg _sva_past_32 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_33 = 0;
    reg _sva_past_34 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_35 = 0;
    reg _sva_past_36 = 0;
    reg [(60)-1:0] _sva_past_37 = 0;
    reg _sva_past_38 = 0;
    reg _sva_past_39 = 0;
    reg _sva_past_40 = 0;
    reg _sva_past_41 = 0;
    reg _sva_past_42 = 0;
    reg [((PCW-1)-(0)+1)-1:0] _sva_past_43 = 0;
    reg _sva_past_44 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_45 = 0;
    reg [((59)-(0)+1)-1:0] _sva_past_46 = 0;
    reg _sva_past_47 = 0;
    reg _sva_past_48 = 0;
    reg _sva_past_49 = 0;
    reg _sva_past_50 = 0;
    reg [(64)-1:0] _sva_past_51 = 0;
    reg _sva_past_52 = 0;
    reg [(64)-1:0] _sva_past_53 = 0;
    always @(posedge clk) begin
        _sva_past_valid <= 1'b1;
        _sva_past_rst <= rst;
        _sva_past_0 <= stall && !rst;
        _sva_past_1 <= rom_q;
        _sva_past_2 <= (state == 4'd1) && !stall && !hold && !(ns && tpend) && (ns == m_in_sec);
        _sva_past_3 <= ns;
        _sva_past_4 <= pc;
        _sva_past_5 <= (state == 4'd1) && !stall && !hold && !(ns && tpend) && !(ns == m_in_sec) && ns && m_priv_op;
        _sva_past_6 <= (state == 4'd1) && !stall && !hold && ns && tpend && (spi_we == {NCPU{1'b0}});
        _sva_past_7 <= !stall && !(sp_we && (m_rd == 4'd3));
        _sva_past_8 <= fin && ns && (timer != 32'd0);
        _sva_past_9 <= timer;
        _sva_past_10 <= m_exec_go && !stall && (m_op == 6'h19) && ns;
        _sva_past_11 <= m_exec_go && !stall && (m_op == 6'h1A);
        _sva_past_12 <= epc;
        _sva_past_13 <= m_exec_go && !stall && (m_op == 6'h1B) && (m_ra == 4'd1) && (m_rd != 4'd0) && !root_we;
        _sva_past_14 <= m_rd;
        _sva_past_15 <= ecause;
        _sva_past_16 <= m_exec_go && !stall && (m_op == 6'h1D) && (m_rd != 4'd0) && !root_we;
        _sva_past_17 <= regs[{1'b1, m_ra}];
        _sva_past_18 <= m_exec_go && !stall && (m_op == 6'h1E) && (m_rd != 4'd0) && !root_we;
        _sva_past_19 <= regs[{1'b0, m_ra}];
        _sva_past_20 <= m_exec_go && !stall && (m_op == 6'h1C) && (m_rd == 4'd4) && (m_va[63:60] != 4'd0);
        _sva_past_21 <= m_exec_go && !stall && (m_op == 6'h1C) && (m_rd == 4'd11) && !tpend && (spi_we == {NCPU{1'b0}});
        _sva_past_22 <= (spi_we == ({{(NCPU-1){1'b0}}, 1'b1} << CPU)) && (spi_idx[4*CPU +: 4] == 4'd10) && !tpend && !(fin && ns && (timer == 32'd1));
        _sva_past_23 <= (state != 4'd10) && stall && (spi_we != {NCPU{1'b0}});
        _sva_past_24 <= state;
        _sva_past_25 <= m_exec_go && !stall && !root_we && (m_rd != 4'd0);
        _sva_past_26 <= m_op == 6'h02;
        _sva_past_27 <= m_imm18[17];
        _sva_past_28 <= m_imm18;
        _sva_past_29 <= m_op == 6'h03;
        _sva_past_30 <= (m_op == 6'h05) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0);
        _sva_past_31 <= m_va[59:0] + m_vb[59:0];
        _sva_past_32 <= (m_op == 6'h06) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0);
        _sva_past_33 <= m_va[59:0] - m_vb[59:0];
        _sva_past_34 <= (m_op == 6'h07) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0);
        _sva_past_35 <= m_va[59:0] * m_vb[59:0];
        _sva_past_36 <= (m_op == 6'h08) && (m_va[63:60] == 4'd0);
        _sva_past_37 <= m_va[59:0] + {{46{m_imm14[13]}}, m_imm14};
        _sva_past_38 <= m_exec_go && !stall && ((m_op == 6'h05) || (m_op == 6'h06) || (m_op == 6'h07)) && !((m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0));
        _sva_past_39 <= m_exec_go && !stall && (m_op == 6'h0F) && !root_we && (m_rd != 4'd0);
        _sva_past_40 <= m_exec_go && !stall && (m_op == 6'h10) && (m_va[63:60] != 4'd4);
        _sva_past_41 <= m_exec_go && !stall && (m_op == 6'h11);
        _sva_past_42 <= m_vd == m_va;
        _sva_past_43 <= m_imm14[PCW-1:0];
        _sva_past_44 <= m_exec_go && !stall && (m_op == 6'h13) && (m_vd[63:60] == 4'd0) && (m_va[63:60] == 4'd0);
        _sva_past_45 <= m_vd[59:0];
        _sva_past_46 <= m_va[59:0];
        _sva_past_47 <= m_exec_go && !stall && (m_op == 6'h15);
        _sva_past_48 <= m_vd[63:60] != m_ra;
        _sva_past_49 <= (state == 4'd2) && !stall && m_load_old;
        _sva_past_50 <= bar_req;
        _sva_past_51 <= fin;
        _sva_past_52 <= (state == 4'd11) && !stall && !root_we && (m_rd != 4'd0);
        _sva_past_53 <= bar_hold;
    end
    cons64_core_assumptions #(.AW(AW), .PCW(PCW), .CPU(CPU), .NCPU(NCPU), .VECTOR(VECTOR), .SEC_CHECK(SEC_CHECK), .AS_ASSERT(0)) u_assertall_assm (.clk(clk), .rst(rst), .rom_addr(rom_addr), .rom_q(rom_q), .stall(stall), .mem_addr(mem_addr), .mem_re(mem_re), .mem_we(mem_we), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_alloc(mem_alloc), .mem_sec(mem_sec), .mem_fault(mem_fault), .alloc_ptr(alloc_ptr), .alloc_full(alloc_full), .alloc_low(alloc_low), .ulive(ulive), .reserve(reserve), .alloc_bump(alloc_bump), .gc_start(gc_start), .gc_full(gc_full), .gc_ack(gc_ack), .gc_idle(gc_idle), .gc_go(gc_go), .gc_want(gc_want), .gc_slow(gc_slow), .gc_space(gc_space), .gc_waiting(gc_waiting), .gc_wish(gc_wish), .bar_req(bar_req), .bar_word(bar_word), .bar_done(bar_done), .bar_res(bar_res), .hold(hold), .parked(parked), .mem_lock(mem_lock), .spw_we(spw_we), .spw_idx(spw_idx), .spw_data(spw_data), .spi_we(spi_we), .spi_idx(spi_idx), .spi_data(spi_data), .root_idx(root_idx), .root_rdata(root_rdata), .root_we(root_we), .root_wdata(root_wdata), .halted(halted), .trapped(trapped), .cause(cause), .retire(retire), .cur_pc(cur_pc), .world_ns(world_ns), .out_valid(out_valid), .out_data(out_data));
`ifdef FORMAL
    // [reset] core_rst_state: Core resets to S_FETCH (CPU 0) or S_PARK, secure world ns=0, all seclimit secure, r0=NIL
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : core_rst_state
        assert((state == ((CPU == 0) ? 4'd0 : 4'd10)) && !ns && (pc == {PCW{1'b0}}) && (seclimit == {1'b1, {PCW{1'b0}}}) && (regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000) && !tpend && (timer == 32'd0));
    end
    // [action] core_inv_r0_always_nil: Secure r0 and normal r0 always read WORD_NIL (catches r0-writable)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_inv_r0_always_nil
        assert((regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000));
    end
    // [output] core_out_status_ports: parked, mem_lock, gc_wish, halted, trapped, cur_pc, world_ns, and reserve match proved model
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_out_status_ports
        assert((parked == (((state == 4'd1) && hold) || (state == 4'd10) || (state == 4'd6) || (state == 4'd7))) && (mem_lock == ((m_op == 6'h20) && ((state == 4'd2) || (state == 4'd8) || (state == 4'd11)))) && (gc_wish == (state == 4'd9)) && (halted == (state == 4'd6)) && (trapped == (state == 4'd7)) && (cur_pc == pc) && (world_ns == ns) && (reserve == reserve_r));
    end
    // [output] core_out_rom_addr: rom_addr fetches pc+1 on retiring cycle and holds pc otherwise
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_out_rom_addr
        assert(rom_addr == (fin ? (pc + 1'b1) : pc));
    end
    // [update] core_upd_fault_priority_code_world: Executing wrong-world code raises CAUSE_PROT before opcode/privilege checks (catches no-code-check)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_fault_priority_code_world
        assert(_sva_past_2 ? (_sva_past_3 ? (!ns && (ecause == 4'd5) && (pc == VECTOR[PCW-1:0]) && (epc == _sva_past_4)) : ((state == 4'd7) && (cause == 4'd5))) : 1'b1);
    end
    // [update] core_upd_fault_priority_priv: Privileged opcodes (incl. OUT) in normal world raise CAUSE_PRIV (catches out-unprivileged)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_fault_priority_priv
        assert(_sva_past_5 ? (!ns && (ecause == 4'd6) && (pc == VECTOR[PCW-1:0])) : 1'b1);
    end
    // [update] core_upd_timer_interrupt_clears_tpend: Taking normal-world timer interrupt enters VECTOR with CAUSE_TIMER and clears tpend unless simultaneously kicked (catches interrupt-stays-pending)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_timer_interrupt_clears_tpend
        assert(_sva_past_6 ? (!ns && (ecause == 4'd9) && (pc == VECTOR[PCW-1:0]) && !tpend) : 1'b1);
    end
    // [update] core_upd_timer_counts_normal_only: Timer decrements exclusively on completed normal-world instructions (catches timer-counts-kernel)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_timer_counts_normal_only
        assert(_sva_past_7 ? (_sva_past_8 ? (timer == (_sva_past_9 - 32'd1)) : (timer == _sva_past_9)) : 1'b1);
    end
    // [update] core_upd_svc_and_eret: Normal SVC saves pc+1 in epc and enters secure world; ERET jumps to epc and enters normal world (catches svc-returns-to-itself, eret-stays-secure)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_svc_and_eret
        assert((_sva_past_10 ? (!ns && (ecause == 4'd8) && (epc == (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_11 ? (ns && (pc == _sva_past_12)) : 1'b1));
    end
    // [update] core_upd_mfs_mts_getu_setu: MFS CAUSE reads ecause, GETU/SETU cross world banks, and SECLIMIT requires FIXNUM tag (catches mfs-cause-wrong, getu-reads-secure, setu-writes-secure, seclimit-any-tag)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_mfs_mts_getu_setu
        assert((_sva_past_13 ? (regs[{1'b0, _sva_past_14}] == {4'd0, 56'd0, _sva_past_15}) : 1'b1) && (_sva_past_16 ? (regs[{1'b0, _sva_past_14}] == _sva_past_17) : 1'b1) && (_sva_past_18 ? (regs[{1'b1, _sva_past_14}] == _sva_past_19) : 1'b1) && (_sva_past_20 ? ((state == 4'd7) && (cause == 4'd1)) : 1'b1));
    end
    // [update] core_upd_wait_kick_boot: MTS WAIT pauses until tpend; KICK ignores self; BOOT only starts S_PARK cores (catches wait-does-not-wait, kick-interrupts-self, boot-restarts)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_wait_kick_boot
        assert((_sva_past_21 ? ((state == 4'd1) && (pc == _sva_past_4)) : 1'b1) && (_sva_past_22 ? !tpend : 1'b1) && (_sva_past_23 ? (state == _sva_past_24) : 1'b1));
    end
    // [update] core_upd_alu_and_immediates: LI/ADDI sign-extend, LSYM zero-extends, ADD/SUB/MUL check both fixnum tags and compute full 60-bit result (catches add-half-checked, sub-reversed, mul-59-bits, addi-unsigned, li-unsigned, lsym-signed)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_alu_and_immediates
        assert((_sva_past_25) ? ((_sva_past_26 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, {42{_sva_past_27}}, _sva_past_28}) : 1'b1) && (_sva_past_29 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd3, 42'd0, _sva_past_28}) : 1'b1) && (_sva_past_30 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_31}) : 1'b1) && (_sva_past_32 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_33}) : 1'b1) && (_sva_past_34 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_35}) : 1'b1) && (_sva_past_36 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_37}) : 1'b1)) : 1'b1);
    end
    // [update] core_upd_alu_tag_fault: ADD/SUB/MUL trap unless BOTH operands are TAG_FIXNUM (catches add-half-checked)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_alu_tag_fault
        assert(_sva_past_38 ? (_sva_past_3 ? (!ns && (ecause == 4'd1)) : ((state == 4'd7) && (cause == 4'd1))) : 1'b1);
    end
    // [update] core_upd_branches_and_jumps: JAL saves pc+1, JR requires TAG_CODE, BEQ/BNE compare full 64-bit word, BLT compares signed 60-bit fixnums, BTAG/BNTAG test tag (catches jal-saves-own-address, jr-any-tag, beq-ignores-tag, blt-unsigned, bntag-is-btag)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_branches_and_jumps
        assert((_sva_past_39 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd4, {(60-PCW){1'b0}}, (_sva_past_4 + 1'b1)}) : 1'b1) && (_sva_past_40 ? (_sva_past_3 ? (ecause == 4'd4) : (cause == 4'd4)) : 1'b1) && (_sva_past_41 ? (pc == ((_sva_past_42) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_44 ? (pc == (($signed(_sva_past_45) < $signed(_sva_past_46)) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_47 ? (pc == ((_sva_past_48) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1));
    end
    // [action] core_out_cell_ops_and_sec_check: CAR/CDR of NIL returns NIL, CDR/SETCDR set bit 0, normal-world SCONS deref faults CAUSE_PROT, and CONS checks reserve exclusively in normal world (catches car-nil-faults, cdr-reads-car, setcdr-writes-car, core-opens-secure-cells, reserve-ignored, reserve-for-everyone)
    always @(posedge clk) if (_sva_past_valid && !rst) begin : core_out_cell_ops_and_sec_check
        assert((m_exec_go ? ((((m_op == 6'h0A) || (m_op == 6'h0B)) && (m_va[63:60] == 4'd2)) ? (fin && !trap && (rd_wdata == 64'h2000000000000000)) : 1'b1) && (((m_op == 6'h0B) && (m_va[63:60] == 4'd1) && !mem_fault) ? (mem_re && (mem_addr == (m_va[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && (((m_op == 6'h0D) && (m_vd[63:60] == 4'd1) && !mem_fault) ? (mem_we && (mem_addr == (m_vd[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && ((((m_op == 6'h0A) || (m_op == 6'h0B) || (m_op == 6'h20)) && ns && ((SEC_CHECK & 1) != 0) && (m_va[63:60] == 4'd5)) ? (trap && (trap_cause == 4'd5) && !mem_re) : 1'b1) && (((m_op == 6'h09) && !alloc_full && alloc_low) ? (ns ? (gc_start || (nstate == 4'd9)) : (!gc_start || gc_want)) : 1'b1) : 1'b1));
    end
    // [update] core_upd_read_barrier_and_xchg: S_LOAD diverts old-space pointers to S_BAR, and S_XW writes bar_hold into rd while writing old vd to memory (catches no-read-barrier, xchg-returns-new)
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_upd_read_barrier_and_xchg
        assert((_sva_past_49 ? ((state == 4'd8) && _sva_past_50 && !_sva_past_51) : 1'b1) && (_sva_past_52 ? (regs[{_sva_past_3, _sva_past_14}] == _sva_past_53) : 1'b1));
    end
    // [cover] core_cov_normal_retire: Cover: instruction retires in normal world after ERET
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_cov_normal_retire
        cover(retire && ns);
    end
    // [cover] core_cov_read_barrier_redirect: Cover: read barrier redirects old-space pointer in S_BAR
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_cov_read_barrier_redirect
        cover((state == 4'd8) && bar_done && retire);
    end
    // [cover] core_cov_xchg_complete: Cover: atomic XCHG completes write phase S_XW
    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : core_cov_xchg_complete
        cover((state == 4'd11) && retire);
    end
`else
    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)
    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !((state == ((CPU == 0) ? 4'd0 : 4'd10)) && !ns && (pc == {PCW{1'b0}}) && (seclimit == {1'b1, {PCW{1'b0}}}) && (regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000) && !tpend && (timer == 32'd0))) begin
        $display("ASSERTALL_FAIL core_rst_state at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000))) begin
        $display("ASSERTALL_FAIL core_inv_r0_always_nil at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((parked == (((state == 4'd1) && hold) || (state == 4'd10) || (state == 4'd6) || (state == 4'd7))) && (mem_lock == ((m_op == 6'h20) && ((state == 4'd2) || (state == 4'd8) || (state == 4'd11)))) && (gc_wish == (state == 4'd9)) && (halted == (state == 4'd6)) && (trapped == (state == 4'd7)) && (cur_pc == pc) && (world_ns == ns) && (reserve == reserve_r))) begin
        $display("ASSERTALL_FAIL core_out_status_ports at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !(rom_addr == (fin ? (pc + 1'b1) : pc))) begin
        $display("ASSERTALL_FAIL core_out_rom_addr at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_2 ? (_sva_past_3 ? (!ns && (ecause == 4'd5) && (pc == VECTOR[PCW-1:0]) && (epc == _sva_past_4)) : ((state == 4'd7) && (cause == 4'd5))) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_fault_priority_code_world at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_5 ? (!ns && (ecause == 4'd6) && (pc == VECTOR[PCW-1:0])) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_fault_priority_priv at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_6 ? (!ns && (ecause == 4'd9) && (pc == VECTOR[PCW-1:0]) && !tpend) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_timer_interrupt_clears_tpend at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_7 ? (_sva_past_8 ? (timer == (_sva_past_9 - 32'd1)) : (timer == _sva_past_9)) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_timer_counts_normal_only at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_10 ? (!ns && (ecause == 4'd8) && (epc == (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_11 ? (ns && (pc == _sva_past_12)) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_svc_and_eret at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_13 ? (regs[{1'b0, _sva_past_14}] == {4'd0, 56'd0, _sva_past_15}) : 1'b1) && (_sva_past_16 ? (regs[{1'b0, _sva_past_14}] == _sva_past_17) : 1'b1) && (_sva_past_18 ? (regs[{1'b1, _sva_past_14}] == _sva_past_19) : 1'b1) && (_sva_past_20 ? ((state == 4'd7) && (cause == 4'd1)) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_mfs_mts_getu_setu at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_21 ? ((state == 4'd1) && (pc == _sva_past_4)) : 1'b1) && (_sva_past_22 ? !tpend : 1'b1) && (_sva_past_23 ? (state == _sva_past_24) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_wait_kick_boot at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_25) ? ((_sva_past_26 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, {42{_sva_past_27}}, _sva_past_28}) : 1'b1) && (_sva_past_29 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd3, 42'd0, _sva_past_28}) : 1'b1) && (_sva_past_30 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_31}) : 1'b1) && (_sva_past_32 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_33}) : 1'b1) && (_sva_past_34 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_35}) : 1'b1) && (_sva_past_36 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd0, _sva_past_37}) : 1'b1)) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_alu_and_immediates at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !(_sva_past_38 ? (_sva_past_3 ? (!ns && (ecause == 4'd1)) : ((state == 4'd7) && (cause == 4'd1))) : 1'b1)) begin
        $display("ASSERTALL_FAIL core_upd_alu_tag_fault at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_39 ? (regs[{_sva_past_3, _sva_past_14}] == {4'd4, {(60-PCW){1'b0}}, (_sva_past_4 + 1'b1)}) : 1'b1) && (_sva_past_40 ? (_sva_past_3 ? (ecause == 4'd4) : (cause == 4'd4)) : 1'b1) && (_sva_past_41 ? (pc == ((_sva_past_42) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_44 ? (pc == (($signed(_sva_past_45) < $signed(_sva_past_46)) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1) && (_sva_past_47 ? (pc == ((_sva_past_48) ? _sva_past_43 : (_sva_past_4 + 1'b1))) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_branches_and_jumps at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !rst) && !((m_exec_go ? ((((m_op == 6'h0A) || (m_op == 6'h0B)) && (m_va[63:60] == 4'd2)) ? (fin && !trap && (rd_wdata == 64'h2000000000000000)) : 1'b1) && (((m_op == 6'h0B) && (m_va[63:60] == 4'd1) && !mem_fault) ? (mem_re && (mem_addr == (m_va[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && (((m_op == 6'h0D) && (m_vd[63:60] == 4'd1) && !mem_fault) ? (mem_we && (mem_addr == (m_vd[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && ((((m_op == 6'h0A) || (m_op == 6'h0B) || (m_op == 6'h20)) && ns && ((SEC_CHECK & 1) != 0) && (m_va[63:60] == 4'd5)) ? (trap && (trap_cause == 4'd5) && !mem_re) : 1'b1) && (((m_op == 6'h09) && !alloc_full && alloc_low) ? (ns ? (gc_start || (nstate == 4'd9)) : (!gc_start || gc_want)) : 1'b1) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_out_cell_ops_and_sec_check at %0t", $time); $fatal(1);
    end
    always @(posedge clk) if ((_sva_past_valid && !_sva_past_rst && !rst) && !((_sva_past_49 ? ((state == 4'd8) && _sva_past_50 && !_sva_past_51) : 1'b1) && (_sva_past_52 ? (regs[{_sva_past_3, _sva_past_14}] == _sva_past_53) : 1'b1))) begin
        $display("ASSERTALL_FAIL core_upd_read_barrier_and_xchg at %0t", $time); $fatal(1);
    end
`endif
    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS (cons64_core) ====

endmodule
