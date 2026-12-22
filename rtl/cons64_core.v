// cons64 processor core.
//
// A small register machine whose every register and memory word carries a
// 4-bit type tag. Tag checks happen in the same cycle as the operation, and
// no instruction can turn an integer into a pointer, so heap pointers are
// unforgeable. The synchronous ROM output is the register between the
// fetch stage and the execute stage, which also commits results.
`include "cons64_defs.vh"

module cons64_core #(
    parameter AW  = 12,   // heap address width (words)
    parameter PCW = 14    // code address width, must be <= 14
) (
    input  wire           clk,
    input  wire           rst,
    // code ROM, synchronous read
    output wire [PCW-1:0] rom_addr,
    input  wire [31:0]    rom_q,
    // heap memory, one port. Read data arrives the cycle after the request
    // is accepted. While `stall` is high the request has not been accepted:
    // the whole core holds still and keeps asking.
    input  wire           stall,
    output reg  [AW-1:0]  mem_addr,
    output reg            mem_re,
    output reg            mem_we,
    output reg  [63:0]    mem_wdata,
    input  wire [63:0]    mem_rdata,
    // allocator (owned by the collector)
    input  wire [AW-1:0]  alloc_ptr,
    input  wire           alloc_full,
    output reg            alloc_bump,
    // collector control
    output reg            gc_start,
    input  wire           gc_done,
    // collector access to the registers, which are the GC roots
    input  wire [3:0]     root_idx,
    output wire [63:0]    root_rdata,
    input  wire           root_we,
    input  wire [63:0]    root_wdata,
    // status
    output wire           halted,
    output wire           trapped,
    output reg  [3:0]     cause,
    output wire           retire,
    output wire [PCW-1:0] cur_pc     // address of the instruction in execute
);
    localparam S_FETCH  = 3'd0,
               S_EXEC   = 3'd1,
               S_LOAD   = 3'd2,
               S_CONS2  = 3'd3,
               S_GCWAIT = 3'd4,
               S_GCCHK  = 3'd5,
               S_HALT   = 3'd6,
               S_TRAP   = 3'd7;

    localparam [AW-1:0] A_ONE = {{(AW-1){1'b0}}, 1'b1};

    reg [2:0]     state, nstate;
    reg [PCW-1:0] pc;
    reg           gc_explicit, gc_explicit_n;

    // Register file. r0 is never written and always reads NIL.
    reg [63:0] regs [0:15];

    wire [5:0]  op    = rom_q[31:26];
    wire [3:0]  rd    = rom_q[25:22];
    wire [3:0]  ra    = rom_q[21:18];
    wire [3:0]  rb    = rom_q[17:14];
    wire [17:0] imm18 = rom_q[17:0];
    wire [13:0] imm14 = rom_q[13:0];

    wire [63:0] vd = regs[rd];
    wire [63:0] va = regs[ra];
    wire [63:0] vb = regs[rb];

    wire [3:0]  td = vd[63:60];
    wire [3:0]  ta = va[63:60];
    wire [3:0]  tb = vb[63:60];
    wire [59:0] pd = vd[59:0];
    wire [59:0] pa = va[59:0];
    wire [59:0] pb = vb[59:0];

    wire both_fix = (ta == `TAG_FIXNUM) && (tb == `TAG_FIXNUM);
    wire [59:0] prod = pa * pb;

    wire [PCW-1:0] pc_plus1 = pc + 1'b1;

    reg            rd_we;
    reg [63:0]     rd_wdata;
    reg [PCW-1:0]  pc_next;
    reg            redirect;   // discard the sequential fetch on a taken branch
    reg            fin;        // instruction completes this cycle
    reg            trap;
    reg [3:0]      trap_cause;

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
        gc_explicit_n = gc_explicit;
        pc_next       = pc_plus1;
        redirect      = 1'b0;
        fin           = 1'b0;
        trap          = 1'b0;
        trap_cause    = `CAUSE_NONE;

        case (state)
        S_FETCH: nstate = S_EXEC;

        S_EXEC: begin
            case (op)
            `OP_HALT: nstate = S_HALT;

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

            // CONS is the only way to create a heap pointer.
            `OP_CONS: begin
                if (alloc_full) begin
                    gc_start = 1'b1;
                    gc_explicit_n = 1'b0;
                    nstate = S_GCWAIT;
                end else begin
                    mem_we = 1'b1; mem_addr = alloc_ptr; mem_wdata = va;
                    nstate = S_CONS2;
                end
            end

            // CAR/CDR of NIL is NIL, as in Lisp. Any other non-cons traps.
            `OP_CAR, `OP_CDR: begin
                if (ta == `TAG_NIL) begin
                    rd_we = 1'b1; rd_wdata = `WORD_NIL; fin = 1'b1;
                end else if (ta == `TAG_CONS) begin
                    mem_re = 1'b1;
                    mem_addr = (op == `OP_CDR) ? (pa[AW-1:0] | A_ONE) : pa[AW-1:0];
                    nstate = S_LOAD;
                end else begin trap = 1'b1; trap_cause = `CAUSE_TYPE; end
            end

            `OP_SETCAR, `OP_SETCDR: begin
                if (td == `TAG_CONS) begin
                    mem_we = 1'b1;
                    mem_addr = (op == `OP_SETCDR) ? (pd[AW-1:0] | A_ONE) : pd[AW-1:0];
                    mem_wdata = va;
                    fin = 1'b1;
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
                gc_start = 1'b1;
                gc_explicit_n = 1'b1;
                nstate = S_GCWAIT;
            end

            default: begin trap = 1'b1; trap_cause = `CAUSE_ILLEGAL; end
            endcase
        end

        S_LOAD: begin
            rd_we = 1'b1; rd_wdata = mem_rdata; fin = 1'b1;
        end

        S_CONS2: begin
            mem_we = 1'b1; mem_addr = alloc_ptr | A_ONE; mem_wdata = vb;
            rd_we = 1'b1;
            rd_wdata = {`TAG_CONS, {(60-AW){1'b0}}, alloc_ptr};
            alloc_bump = 1'b1;
            fin = 1'b1;
        end

        S_GCWAIT: begin
            if (gc_done) begin
                if (gc_explicit) fin = 1'b1;
                else nstate = S_GCCHK;
            end
        end

        // After an allocation-triggered collection, retry the CONS, or trap
        // if the live data really does fill the heap.
        S_GCCHK: begin
            if (alloc_full) begin trap = 1'b1; trap_cause = `CAUSE_OOM; end
            else nstate = S_EXEC;
        end

        S_HALT: nstate = S_HALT;
        S_TRAP: nstate = S_TRAP;
        default: nstate = S_TRAP;
        endcase

        if (fin)  nstate = redirect ? S_FETCH : S_EXEC;
        if (trap) nstate = S_TRAP;
    end

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            state       <= S_FETCH;
            pc          <= {PCW{1'b0}};
            cause       <= `CAUSE_NONE;
            gc_explicit <= 1'b0;
            for (i = 0; i < 16; i = i + 1) regs[i] <= `WORD_NIL;
        end else if (!stall) begin
            state       <= nstate;
            gc_explicit <= gc_explicit_n;
            if (fin)   pc <= pc_next;
            if (trap)  cause <= trap_cause;
            if (root_we) begin
                if (root_idx != 4'd0) regs[root_idx] <= root_wdata;
            end else if (rd_we && rd != 4'd0) begin
                regs[rd] <= rd_wdata;
            end
        end
    end

    assign root_rdata = regs[root_idx];
    assign halted     = (state == S_HALT);
    assign trapped    = (state == S_TRAP);
    assign retire     = fin && !stall;
    assign cur_pc     = pc;
endmodule
