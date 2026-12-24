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
endmodule
