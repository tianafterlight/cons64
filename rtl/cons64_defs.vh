// cons64 shared definitions: word tags, opcodes, trap causes.
`ifndef CONS64_DEFS_VH
`define CONS64_DEFS_VH

// A machine word is 64 bits: {tag[3:0], payload[59:0]}.
`define TAG_FIXNUM 4'd0   // payload = 60-bit signed integer
`define TAG_CONS   4'd1   // payload = heap address of a 2-word cell
`define TAG_NIL    4'd2   // the empty list / false
`define TAG_SYMBOL 4'd3   // payload = symbol id
`define TAG_CODE   4'd4   // payload = code address (return addresses)
`define TAG_SCONS  4'd5   // pointer to a cell in secure memory (see below)
`define TAG_FWD    4'd15  // collector-internal forwarding word

// The machine has two worlds. The secure world runs the kernel. The normal
// world runs programs, and cannot read or write a cell made by SCONS: it can
// hold the pointer, pass it around and compare it, and nothing else.

`define WORD_NIL   {`TAG_NIL, 60'd0}

// Opcodes (instruction bits [31:26]). Opcode 0 is deliberately illegal.
`define OP_HALT   6'h01
`define OP_LI     6'h02
`define OP_LSYM   6'h03
`define OP_MOV    6'h04
`define OP_ADD    6'h05
`define OP_SUB    6'h06
`define OP_MUL    6'h07
`define OP_ADDI   6'h08
`define OP_CONS   6'h09
`define OP_CAR    6'h0A
`define OP_CDR    6'h0B
`define OP_SETCAR 6'h0C
`define OP_SETCDR 6'h0D
`define OP_JMP    6'h0E
`define OP_JAL    6'h0F
`define OP_JR     6'h10
`define OP_BEQ    6'h11
`define OP_BNE    6'h12
`define OP_BLT    6'h13
`define OP_BTAG   6'h14
`define OP_BNTAG  6'h15
`define OP_GC     6'h16
`define OP_LCODE  6'h17
// Secure world only, except SVC, which is how the normal world asks for it.
`define OP_SCONS  6'h18   // allocate a secure cell
`define OP_SVC    6'h19   // normal world: enter the secure world
`define OP_ERET   6'h1A   // return to the normal world at EPC
`define OP_MFS    6'h1B   // read a special register
`define OP_MTS    6'h1C   // write a special register
`define OP_GETU   6'h1D   // read a normal-world register
`define OP_SETU   6'h1E   // write a normal-world register
`define OP_OUT    6'h1F   // send a word to the console
// Either world. The one instruction that reads and writes memory as a single
// step no other processor can come between: what locks are made of.
`define OP_XCHG   6'h20   // exchange a register with the car of a cell

// Special registers, for MFS and MTS.
`define SP_EPC      4'd0  // where the normal world resumes (a code word)
`define SP_CAUSE    4'd1  // why the secure world was entered (read only)
`define SP_KSTATE   4'd2  // any word; the kernel's root pointer
`define SP_TIMER    4'd3  // normal-world instructions left before an interrupt
`define SP_SECLIMIT 4'd4  // code below this address belongs to the secure world
`define SP_RESERVE  4'd5  // heap words kept back from the normal world
`define SP_ULIVE    4'd6  // cells the normal world's registers reached at the
                          // last collection (read only)
`define SP_CPU      4'd7  // this processor's number, from 0 (read only)
`define SP_NCPU     4'd8  // how many processors there are (read only)
`define SP_BOOT     4'd9  // write a code word: every processor that has not
                          // started yet starts there (write only)
`define SP_KICK     4'd10 // write anything: interrupt the other processors,
                          // as if their timers had run out (write only)
`define SP_WAIT     4'd11 // write anything: go no further until this
                          // processor is interrupted (write only)

// Trap causes.
`define CAUSE_NONE    4'd0
`define CAUSE_TYPE    4'd1  // operand had the wrong tag
`define CAUSE_OOM     4'd2  // heap still full after a collection
`define CAUSE_ILLEGAL 4'd3  // unknown opcode
`define CAUSE_JUMP    4'd4  // indirect jump through a non-code word
`define CAUSE_PROT    4'd5  // touched memory or code of the other world
`define CAUSE_PRIV    4'd6  // secure-world instruction in the normal world
`define CAUSE_SVC     4'd8  // the normal world executed SVC
`define CAUSE_TIMER   4'd9  // the timer ran out

`endif
