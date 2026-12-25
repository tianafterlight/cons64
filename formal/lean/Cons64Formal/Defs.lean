/-
  Shared architectural definitions for cons64 (word tags, 64-bit tagged words,
  opcodes, special registers, trap causes, and privilege predicates).
  Matches `docs/ARCHITECTURE.md` and `rtl/cons64_defs.vh`.
-/

import Std.Tactic.BVDecide

namespace Cons64Formal

/-! ## Word Tags (4 bits, bits [63:60]) -/

def TAG_FIXNUM : BitVec 4 := 0
def TAG_CONS   : BitVec 4 := 1
def TAG_NIL    : BitVec 4 := 2
def TAG_SYMBOL : BitVec 4 := 3
def TAG_CODE   : BitVec 4 := 4
def TAG_SCONS  : BitVec 4 := 5
def TAG_FWD    : BitVec 4 := 15

def isPointerTag (t : BitVec 4) : Bool :=
  (t == TAG_CONS) || (t == TAG_SCONS)

/-! ## 64-bit Tagged Word -/

structure Word where
  tag     : BitVec 4
  payload : BitVec 60
  deriving DecidableEq, Repr

def WORD_NIL : Word := ⟨TAG_NIL, 0⟩

def Word.toBitVec (w : Word) : BitVec 64 :=
  w.tag ++ w.payload

def Word.ofBitVec (v : BitVec 64) : Word :=
  ⟨v.extractLsb' 60 4, v.extractLsb' 0 60⟩

theorem Word.ofBitVec_toBitVec (w : Word) :
    Word.ofBitVec (Word.toBitVec w) = w := by
  cases w with
  | mk t p =>
    simp only [Word.toBitVec, Word.ofBitVec, Word.mk.injEq]
    constructor <;> bv_decide

theorem Word.toBitVec_ofBitVec (v : BitVec 64) :
    Word.toBitVec (Word.ofBitVec v) = v := by
  simp only [Word.toBitVec, Word.ofBitVec]
  bv_decide

/-! ## Opcodes (6 bits, instruction bits [31:26]) -/

def OP_ILLEGAL0 : BitVec 6 := 0x00
def OP_HALT     : BitVec 6 := 0x01
def OP_LI       : BitVec 6 := 0x02
def OP_LSYM     : BitVec 6 := 0x03
def OP_MOV      : BitVec 6 := 0x04
def OP_ADD      : BitVec 6 := 0x05
def OP_SUB      : BitVec 6 := 0x06
def OP_MUL      : BitVec 6 := 0x07
def OP_ADDI     : BitVec 6 := 0x08
def OP_CONS     : BitVec 6 := 0x09
def OP_CAR      : BitVec 6 := 0x0A
def OP_CDR      : BitVec 6 := 0x0B
def OP_SETCAR   : BitVec 6 := 0x0C
def OP_SETCDR   : BitVec 6 := 0x0D
def OP_JMP      : BitVec 6 := 0x0E
def OP_JAL      : BitVec 6 := 0x0F
def OP_JR       : BitVec 6 := 0x10
def OP_BEQ      : BitVec 6 := 0x11
def OP_BNE      : BitVec 6 := 0x12
def OP_BLT      : BitVec 6 := 0x13
def OP_BTAG     : BitVec 6 := 0x14
def OP_BNTAG    : BitVec 6 := 0x15
def OP_GC       : BitVec 6 := 0x16
def OP_LCODE    : BitVec 6 := 0x17
def OP_SCONS    : BitVec 6 := 0x18
def OP_SVC      : BitVec 6 := 0x19
def OP_ERET     : BitVec 6 := 0x1A
def OP_MFS      : BitVec 6 := 0x1B
def OP_MTS      : BitVec 6 := 0x1C
def OP_GETU     : BitVec 6 := 0x1D
def OP_SETU     : BitVec 6 := 0x1E
def OP_OUT      : BitVec 6 := 0x1F
def OP_XCHG     : BitVec 6 := 0x20

def isPrivilegedOp (op : BitVec 6) : Bool :=
  (op == OP_HALT) || (op == OP_SCONS) || (op == OP_ERET) ||
  (op == OP_MFS)  || (op == OP_MTS)   || (op == OP_GETU) ||
  (op == OP_SETU) || (op == OP_OUT)

def isValidOp (op : BitVec 6) : Bool :=
  (op.toNat >= 1) && (op.toNat <= 0x20)

/-! ## Special Registers (4 bits) -/

def SP_EPC      : BitVec 4 := 0
def SP_CAUSE    : BitVec 4 := 1
def SP_KSTATE   : BitVec 4 := 2
def SP_TIMER    : BitVec 4 := 3
def SP_SECLIMIT : BitVec 4 := 4
def SP_RESERVE  : BitVec 4 := 5
def SP_ULIVE    : BitVec 4 := 6
def SP_CPU      : BitVec 4 := 7
def SP_NCPU     : BitVec 4 := 8
def SP_BOOT     : BitVec 4 := 9
def SP_KICK     : BitVec 4 := 10
def SP_WAIT     : BitVec 4 := 11

/-! ## Trap / Entry Causes (4 bits) -/

def CAUSE_NONE    : BitVec 4 := 0
def CAUSE_TYPE    : BitVec 4 := 1
def CAUSE_OOM     : BitVec 4 := 2
def CAUSE_ILLEGAL : BitVec 4 := 3
def CAUSE_JUMP    : BitVec 4 := 4
def CAUSE_PROT    : BitVec 4 := 5
def CAUSE_PRIV    : BitVec 4 := 6
def CAUSE_SVC     : BitVec 4 := 8
def CAUSE_TIMER   : BitVec 4 := 9

/-! ## Immediate Sign/Zero Extension Helpers -/

def sext18to60 (imm : BitVec 18) : BitVec 60 :=
  imm.signExtend 60

def zext18to60 (imm : BitVec 18) : BitVec 60 :=
  imm.zeroExtend 60

def sext14to60 (imm : BitVec 14) : BitVec 60 :=
  imm.signExtend 60

end Cons64Formal
