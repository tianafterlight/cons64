// cons64 shared definitions: word tags, opcodes, trap causes.
`ifndef CONS64_DEFS_VH
`define CONS64_DEFS_VH

// A machine word is 64 bits: {tag[3:0], payload[59:0]}.
`define TAG_FIXNUM 4'd0   // payload = 60-bit signed integer
`define TAG_CONS   4'd1   // payload = heap address of a 2-word cell
`define TAG_NIL    4'd2   // the empty list / false
`define TAG_SYMBOL 4'd3   // payload = symbol id
`define TAG_CODE   4'd4   // payload = code address (return addresses)
`define TAG_FWD    4'd15  // collector-internal forwarding word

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

// Trap causes.
`define CAUSE_NONE    4'd0
`define CAUSE_TYPE    4'd1  // operand had the wrong tag
`define CAUSE_OOM     4'd2  // heap still full after a collection
`define CAUSE_ILLEGAL 4'd3  // unknown opcode
`define CAUSE_JUMP    4'd4  // indirect jump through a non-code word

`endif
