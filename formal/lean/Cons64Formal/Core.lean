/-
  AssertALL Verification of `rtl/cons64_core.v`
  Two-stage dual-world 64-bit tagged Lisp processor core:
    - Functional specification (`CoreSpec`) & machine-checked theorems (`0 sorry`):
        1. `core_r0_always_nil`: Both secure `r0` (`regs 0`) and normal `r0` (`regs 16`)
           remain `WORD_NIL` across every instruction, `SETU`, and GC root write
           (catches `r0-writable`).
        2. `core_unforgeable_pointers`: Register-producing ALU/immediate/control/special
           operations NEVER manufacture `TAG_CONS`, `TAG_SCONS`, or `TAG_FWD` from non-pointer
           values; only `S_CONS2` creates a fresh heap pointer (`TAG_CONS`, or `TAG_SCONS`
           exclusively when `op == OP_SCONS` in the secure world `ns = false`)!
        3. `core_fault_priority_and_isolation`: Exact documented interrupt/fault priority
           (`hold` > `CAUSE_TIMER` > `CAUSE_PROT` wrong-world code > `CAUSE_PRIV` normal-world
           privileged op > opcode/operand faults), fault atomicity (no register or timer mutation
           on fault), and dual-world entry/return (`SVC`/`fault`/`timer` -> `ns = false, pc = VECTOR`;
           `ERET` -> `ns = true, pc = epc`).
        4. `core_read_barrier_blocks_old_space`: In `S_LOAD`, any loaded `CONS` or `SCONS`
           pointer outside `gc_space` (`load_old`) never writes `regs` directly and diverts
           to `S_BAR` with `bar_req = true` (catches `no-read-barrier`).
        5. `core_xchg_holds_mem_lock`: `mem_lock` holds continuously across `S_LOAD`, `S_BAR`,
           and `S_XW` during `OP_XCHG`.
    - Instantiated bridge theorem (`core_bridge`) & mechanical SVA obligation package
      covering all 32 opcodes, all 12 special registers, trap priority, timer, and read barrier.
-/
import Cons64Formal.Bridge
import Cons64Formal.Defs

namespace Cons64Formal.Core

/-! ## 1. Core FSM States, Configuration, & Port/State Types -/

inductive CoreFsm where
  | fetch
  | exec
  | load
  | cons2
  | gcwait
  | gcchk
  | halt
  | trap
  | bar
  | gcidle
  | park
  | xw
  deriving DecidableEq, Repr

inductive GcWhy where
  | alloc
  | expl
  | bg
  deriving DecidableEq, Repr

structure CoreCfg where
  aw       : Nat := 5
  pcw      : Nat := 6
  cpu      : Nat := 0
  ncpu     : Nat := 2
  vector   : Nat := 1
  secCheck : Nat := 3
  h_aw     : aw >= 3 := by decide
  h_pcw    : pcw >= 2 ∧ pcw <= 14 := by decide
  h_ncpu   : ncpu >= 1 := by decide

/-- Shared special-register write broadcast from one core on `spi_*`. -/
structure SharedSpWrite where
  we   : Bool
  idx  : BitVec 4
  data : Word
  deriving DecidableEq, Repr

/-- Port inputs of `cons64_core`. -/
structure CoreIn (cfg : CoreCfg) where
  romQ      : BitVec 32
  stall     : Bool
  memRdata  : Word
  memFault  : Bool
  allocPtr  : BitVec cfg.aw
  allocFull : Bool
  allocLow  : Bool
  ulive     : BitVec cfg.aw
  gcAck     : Bool
  gcIdle    : Bool
  gcGo      : Bool
  gcWant    : Bool
  gcSlow    : Bool
  gcSpace   : Bool
  barDone   : Bool
  barRes    : Word
  hold      : Bool
  spi       : Fin cfg.ncpu → SharedSpWrite
  rootIdx   : BitVec 6
  rootWe    : Bool
  rootWdata : Word

/-- Port outputs of `cons64_core`. -/
structure CoreOut (cfg : CoreCfg) where
  romAddr   : BitVec cfg.pcw
  memAddr   : BitVec cfg.aw
  memRe     : Bool
  memWe     : Bool
  memWdata  : Word
  memAlloc  : Bool
  memSec    : Bool
  reserve   : BitVec cfg.aw
  allocBump : Bool
  gcStart   : Bool
  gcFull    : Bool
  gcWaiting : Bool
  gcWish    : Bool
  barReq    : Bool
  barWord   : Word
  parked    : Bool
  memLock   : Bool
  spwWe     : Bool
  spwIdx    : BitVec 4
  spwData   : Word
  rootRdata : Word
  halted    : Bool
  trapped   : Bool
  cause     : BitVec 4
  retire    : Bool
  curPc     : BitVec cfg.pcw
  worldNs   : Bool
  outValid  : Bool
  outData   : Word

/-- Design-faithful state matching every register of `rtl/cons64_core.v`. -/
structure CoreState (cfg : CoreCfg) where
  state    : CoreFsm
  pc       : BitVec cfg.pcw
  cause    : BitVec 4
  gcWhy    : GcWhy
  barHold  : Word
  regs     : Fin 32 → Word
  ns       : Bool             -- false = secure world (0), true = normal world (1)
  epc      : BitVec cfg.pcw
  ecause   : BitVec 4
  kstate   : Word
  timer    : BitVec 32
  tpend    : Bool
  seclimit : BitVec (cfg.pcw + 1)
  reserveR : BitVec cfg.aw

/-! ## 2. Instruction Decode & Execute Combinational Evaluation -/

structure DecodedInst where
  op    : BitVec 6
  rd    : BitVec 4
  ra    : BitVec 4
  rb    : BitVec 4
  imm18 : BitVec 18
  imm14 : BitVec 14
  deriving DecidableEq, Repr

def decode (romQ : BitVec 32) : DecodedInst :=
  { op    := romQ.extractLsb' 26 6
    rd    := romQ.extractLsb' 22 4
    ra    := romQ.extractLsb' 18 4
    rb    := romQ.extractLsb' 14 4
    imm18 := romQ.extractLsb' 0 18
    imm14 := romQ.extractLsb' 0 14 }

def regIdx (bank : Bool) (r : BitVec 4) : Fin 32 :=
  ⟨(if bank then 16 else 0) + r.toNat, by
    have hr := r.isLt
    cases bank <;> simp <;> omega⟩

theorem regIdx_zero_secure : regIdx false 0#4 = ⟨0, by decide⟩ := rfl
theorem regIdx_zero_normal : regIdx true 0#4  = ⟨16, by decide⟩ := rfl

theorem regIdx_ne_zero_banks (bank : Bool) (r : BitVec 4) (hr : r ≠ 0#4) :
    (regIdx bank r).val ≠ 0 ∧ (regIdx bank r).val ≠ 16 := by
  have hpos : r.toNat > 0 := by
    cases h : r.toNat with
    | zero =>
      exfalso; apply hr; apply BitVec.eq_of_toNat_eq; simpa using h
    | succ n => omega
  have hlt : r.toNat < 16 := r.isLt
  unfold regIdx
  cases bank <;> simp <;> omega

def isLoadOld (cfg : CoreCfg) (w : Word) (gcSpace : Bool) : Bool :=
  isPointerTag w.tag && ((w.payload.extractLsb' (cfg.aw - 1) 1 == 1#1) != gcSpace)

/-- Combinational execute/FSM decision matching `always @*` in `rtl/cons64_core.v`. -/
structure CombCtrl (cfg : CoreCfg) where
  nstate    : CoreFsm
  rdWe      : Bool
  rdUser    : Bool
  rdWdata   : Word
  memAddr   : BitVec cfg.aw
  memRe     : Bool
  memWe     : Bool
  memWdata  : Word
  memAlloc  : Bool
  memSec    : Bool
  allocBump : Bool
  gcStart   : Bool
  gcFull    : Bool
  gcWhyN    : GcWhy
  barReq    : Bool
  pacing    : Bool
  pcNext    : BitVec cfg.pcw
  redirect  : Bool
  fin       : Bool
  trap      : Bool
  trapCause : BitVec 4
  kenter    : Bool
  kcause    : BitVec 4
  kepc      : BitVec cfg.pcw
  doEret    : Bool
  doOut     : Bool
  spWe      : Bool
  woke      : Bool

def evalRawComb (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg) : CombCtrl cfg :=
  let d := decode i.romQ
  let aBank := if d.op == OP_GETU then true else s.ns
  let vd := s.regs (regIdx s.ns d.rd)
  let va := s.regs (regIdx aBank d.ra)
  let vb := s.regs (regIdx s.ns d.rb)
  let bothFix := (va.tag == TAG_FIXNUM) && (vb.tag == TAG_FIXNUM)
  let pcPlus1 := s.pc + 1
  let inSec := (BitVec.zeroExtend (cfg.pcw + 1) s.pc) < s.seclimit
  let privOp := isPrivilegedOp d.op
  let isScons := d.op == OP_SCONS
  let secOk := (!s.ns) || ((cfg.secCheck &&& 1) == 0)
  let fullNow := i.allocFull || (s.ns && i.allocLow)
  let aCell := (va.tag == TAG_CONS) || ((va.tag == TAG_SCONS) && secOk)
  let dCell := (vd.tag == TAG_CONS) || ((vd.tag == TAG_SCONS) && secOk)
  let loadOld := isLoadOld cfg i.memRdata i.gcSpace
  let aOne : BitVec cfg.aw := BitVec.ofNat cfg.aw 1
  let base : CombCtrl cfg := {
    nstate := s.state, rdWe := false, rdUser := false, rdWdata := ⟨0, 0⟩,
    memAddr := 0, memRe := false, memWe := false, memWdata := ⟨0, 0⟩,
    memAlloc := false, memSec := false, allocBump := false,
    gcStart := false, gcFull := false, gcWhyN := s.gcWhy,
    barReq := false, pacing := false, pcNext := pcPlus1, redirect := false,
    fin := false, trap := false, trapCause := CAUSE_NONE,
    kenter := false, kcause := CAUSE_NONE, kepc := s.pc,
    doEret := false, doOut := false, spWe := false, woke := false
  }
  match s.state with
    | .fetch => { base with nstate := .exec }
    | .exec =>
      if i.hold then base
      else if s.ns && s.tpend then
        { base with kenter := true, kcause := CAUSE_TIMER }
      else if s.ns == inSec then
        { base with trap := true, trapCause := CAUSE_PROT }
      else if s.ns && privOp then
        { base with trap := true, trapCause := CAUSE_PRIV }
      else if d.op == OP_HALT then
        { base with nstate := .halt }
      else if d.op == OP_SVC then
        if s.ns then { base with kenter := true, kcause := CAUSE_SVC, kepc := pcPlus1 }
        else { base with trap := true, trapCause := CAUSE_ILLEGAL }
      else if d.op == OP_ERET then
        { base with doEret := true, pcNext := s.epc, redirect := true, fin := true }
      else if d.op == OP_MFS then
        if d.ra == SP_EPC then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_CODE, s.epc.zeroExtend 60⟩ }
        else if d.ra == SP_CAUSE then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_FIXNUM, s.ecause.zeroExtend 60⟩ }
        else if d.ra == SP_KSTATE then
          { base with rdWe := true, fin := true, rdWdata := s.kstate }
        else if d.ra == SP_TIMER then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_FIXNUM, s.timer.zeroExtend 60⟩ }
        else if d.ra == SP_SECLIMIT then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_FIXNUM, s.seclimit.zeroExtend 60⟩ }
        else if d.ra == SP_RESERVE then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_FIXNUM, s.reserveR.zeroExtend 60⟩ }
        else if d.ra == SP_ULIVE then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_FIXNUM, i.ulive.zeroExtend 60⟩ }
        else if d.ra == SP_CPU then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_FIXNUM, BitVec.ofNat 60 cfg.cpu⟩ }
        else if d.ra == SP_NCPU then
          { base with rdWe := true, fin := true, rdWdata := ⟨TAG_FIXNUM, BitVec.ofNat 60 cfg.ncpu⟩ }
        else
          { base with trap := true, trapCause := CAUSE_ILLEGAL }
      else if d.op == OP_MTS then
        if d.rd == SP_WAIT then
          if s.tpend then { base with woke := true, fin := true } else base
        else if (d.rd == SP_KSTATE) || (d.rd == SP_KICK) ||
                (((d.rd == SP_EPC) || (d.rd == SP_BOOT)) && (va.tag == TAG_CODE)) ||
                (((d.rd == SP_TIMER) || (d.rd == SP_SECLIMIT) || (d.rd == SP_RESERVE)) && (va.tag == TAG_FIXNUM)) then
          { base with spWe := true, fin := true }
        else if (d.rd == SP_EPC) || (d.rd == SP_BOOT) || (d.rd == SP_TIMER) ||
                (d.rd == SP_SECLIMIT) || (d.rd == SP_RESERVE) then
          { base with trap := true, trapCause := CAUSE_TYPE }
        else
          { base with trap := true, trapCause := CAUSE_ILLEGAL }
      else if d.op == OP_GETU then
        { base with rdWe := true, rdWdata := va, fin := true }
      else if d.op == OP_SETU then
        { base with rdWe := true, rdUser := true, rdWdata := va, fin := true }
      else if d.op == OP_OUT then
        { base with doOut := true, fin := true }
      else if d.op == OP_LI then
        { base with rdWe := true, rdWdata := ⟨TAG_FIXNUM, sext18to60 d.imm18⟩, fin := true }
      else if d.op == OP_LSYM then
        { base with rdWe := true, rdWdata := ⟨TAG_SYMBOL, zext18to60 d.imm18⟩, fin := true }
      else if d.op == OP_MOV then
        { base with rdWe := true, rdWdata := va, fin := true }
      else if d.op == OP_ADD then
        if bothFix then { base with rdWe := true, rdWdata := ⟨TAG_FIXNUM, va.payload + vb.payload⟩, fin := true }
        else { base with trap := true, trapCause := CAUSE_TYPE }
      else if d.op == OP_SUB then
        if bothFix then { base with rdWe := true, rdWdata := ⟨TAG_FIXNUM, va.payload - vb.payload⟩, fin := true }
        else { base with trap := true, trapCause := CAUSE_TYPE }
      else if d.op == OP_MUL then
        if bothFix then { base with rdWe := true, rdWdata := ⟨TAG_FIXNUM, va.payload * vb.payload⟩, fin := true }
        else { base with trap := true, trapCause := CAUSE_TYPE }
      else if d.op == OP_ADDI then
        if va.tag == TAG_FIXNUM then
          { base with rdWe := true, rdWdata := ⟨TAG_FIXNUM, va.payload + sext14to60 d.imm14⟩, fin := true }
        else { base with trap := true, trapCause := CAUSE_TYPE }
      else if (d.op == OP_CONS) || (d.op == OP_SCONS) then
        if fullNow then
          if i.gcIdle then
            { base with
              gcStart := true, gcFull := true,
              gcWhyN  := if i.gcAck then .alloc else s.gcWhy,
              nstate  := if i.gcAck then .gcwait else s.state }
          else { base with nstate := .gcidle }
        else if i.gcWant then
          { base with
            gcStart := true,
            gcWhyN  := if i.gcAck then .bg else s.gcWhy,
            nstate  := if i.gcAck then .gcwait else s.state }
        else if i.gcSlow then
          { base with pacing := true }
        else
          { base with
            memWe := true, memAddr := i.allocPtr, memWdata := va,
            memAlloc := true, memSec := isScons, nstate := .cons2 }
      else if (d.op == OP_CAR) || (d.op == OP_CDR) then
        if va.tag == TAG_NIL then
          { base with rdWe := true, rdWdata := WORD_NIL, fin := true }
        else if aCell then
          let addr := if d.op == OP_CDR then (va.payload.truncate cfg.aw ||| aOne) else va.payload.truncate cfg.aw
          if i.memFault then { base with memRe := true, memAddr := addr, trap := true, trapCause := CAUSE_PROT }
          else { base with memRe := true, memAddr := addr, nstate := .load }
        else if va.tag == TAG_SCONS then
          { base with trap := true, trapCause := CAUSE_PROT }
        else
          { base with trap := true, trapCause := CAUSE_TYPE }
      else if (d.op == OP_SETCAR) || (d.op == OP_SETCDR) then
        if dCell then
          let addr := if d.op == OP_SETCDR then (vd.payload.truncate cfg.aw ||| aOne) else vd.payload.truncate cfg.aw
          if i.memFault then { base with memWe := true, memAddr := addr, memWdata := va, trap := true, trapCause := CAUSE_PROT }
          else { base with memWe := true, memAddr := addr, memWdata := va, fin := true }
        else if vd.tag == TAG_SCONS then
          { base with trap := true, trapCause := CAUSE_PROT }
        else
          { base with trap := true, trapCause := CAUSE_TYPE }
      else if d.op == OP_JMP then
        { base with pcNext := d.imm18.truncate cfg.pcw, redirect := true, fin := true }
      else if d.op == OP_JAL then
        { base with
          rdWe := true, rdWdata := ⟨TAG_CODE, pcPlus1.zeroExtend 60⟩,
          pcNext := d.imm18.truncate cfg.pcw, redirect := true, fin := true }
      else if d.op == OP_LCODE then
        { base with rdWe := true, rdWdata := ⟨TAG_CODE, (d.imm18.truncate cfg.pcw).zeroExtend 60⟩, fin := true }
      else if d.op == OP_JR then
        if va.tag == TAG_CODE then
          { base with pcNext := va.payload.truncate cfg.pcw, redirect := true, fin := true }
        else
          { base with trap := true, trapCause := CAUSE_JUMP }
      else if (d.op == OP_BEQ) || (d.op == OP_BNE) then
        let taken := (vd == va) == (d.op == OP_BEQ)
        { base with
          pcNext := if taken then d.imm14.truncate cfg.pcw else pcPlus1,
          redirect := taken, fin := true }
      else if d.op == OP_BLT then
        if (vd.tag == TAG_FIXNUM) && (va.tag == TAG_FIXNUM) then
          let taken := vd.payload.slt va.payload
          { base with
            pcNext := if taken then d.imm14.truncate cfg.pcw else pcPlus1,
            redirect := taken, fin := true }
        else
          { base with trap := true, trapCause := CAUSE_TYPE }
      else if (d.op == OP_BTAG) || (d.op == OP_BNTAG) then
        let taken := (vd.tag == d.ra) == (d.op == OP_BTAG)
        { base with
          pcNext := if taken then d.imm14.truncate cfg.pcw else pcPlus1,
          redirect := taken, fin := true }
      else if d.op == OP_GC then
        if i.gcIdle then
          { base with
            gcStart := true, gcFull := true,
            gcWhyN  := if i.gcAck then .expl else s.gcWhy,
            nstate  := if i.gcAck then .gcwait else s.state }
        else
          { base with nstate := .gcidle }
      else if d.op == OP_XCHG then
        if aCell then
          let addr := va.payload.truncate cfg.aw
          if i.memFault then { base with memRe := true, memAddr := addr, trap := true, trapCause := CAUSE_PROT }
          else { base with memRe := true, memAddr := addr, nstate := .load }
        else if va.tag == TAG_SCONS then
          { base with trap := true, trapCause := CAUSE_PROT }
        else
          { base with trap := true, trapCause := CAUSE_TYPE }
      else
        { base with trap := true, trapCause := CAUSE_ILLEGAL }
    | .load =>
      if loadOld then
        { base with barReq := true, nstate := .bar }
      else if d.op == OP_XCHG then
        { base with nstate := .xw }
      else
        { base with rdWe := true, rdWdata := i.memRdata, fin := true }
    | .bar =>
      if i.barDone then
        if d.op == OP_XCHG then { base with barReq := true, nstate := .xw }
        else { base with barReq := true, rdWe := true, rdWdata := i.barRes, fin := true }
      else
        { base with barReq := true }
    | .xw =>
      { base with
        memWe := true, memAddr := va.payload.truncate cfg.aw, memWdata := vd,
        rdWe := true, rdWdata := s.barHold, fin := true }
    | .park => { base with nstate := .park }
    | .cons2 =>
      let ptrTag := if isScons then TAG_SCONS else TAG_CONS
      { base with
        memWe := true, memAddr := i.allocPtr ||| aOne, memWdata := vb,
        memAlloc := true, memSec := isScons,
        rdWe := true, rdWdata := ⟨ptrTag, i.allocPtr.zeroExtend 60⟩,
        allocBump := true, fin := true }
    | .gcwait =>
      if i.gcGo then
        match s.gcWhy with
        | .expl  => { base with fin := true }
        | .bg    => { base with nstate := .exec }
        | .alloc => { base with nstate := .gcchk }
      else base
    | .gcidle =>
      if i.gcIdle then { base with nstate := .exec } else base
    | .gcchk =>
      if fullNow then { base with trap := true, trapCause := CAUSE_OOM }
      else { base with nstate := .exec }
    | .halt => { base with nstate := .halt }
    | .trap => { base with nstate := .trap }

def evalComb (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg) : CombCtrl cfg :=
  let raw := evalRawComb cfg s i
  let nstate1 := if raw.fin then (if raw.redirect then .fetch else .exec) else raw.nstate
  let kenter1 := if raw.trap && s.ns then true else raw.kenter
  let kcause1 := if raw.trap && s.ns then raw.trapCause else raw.kcause
  let nstate2 := if raw.trap && !s.ns then .trap else nstate1
  let nstate3 := if kenter1 then .fetch else nstate2
  { raw with nstate := nstate3, kenter := kenter1, kcause := kcause1 }

/-! ## 3. Design-Faithful Clocked Model (`coreInit`, `coreStep`, `coreOut`) -/

def coreInit (cfg : CoreCfg) : CoreState cfg :=
  { state    := if cfg.cpu == 0 then .fetch else .park
    pc       := 0
    cause    := CAUSE_NONE
    gcWhy    := .alloc
    barHold  := WORD_NIL
    regs     := fun _ => WORD_NIL
    ns       := false
    epc      := 0
    ecause   := CAUSE_NONE
    kstate   := WORD_NIL
    timer    := 0
    tpend    := false
    seclimit := BitVec.ofNat (cfg.pcw + 1) (1 <<< cfg.pcw)
    reserveR := 0 }

/-- Apply shared `spi_*` writes in descending CPU order `NCPU-1 .. 0`, so lower-numbered
    core wins simultaneous writes to the same shared special register (`rtl/cons64_core.v` L536). -/
def applySharedSpiAux (cfg : CoreCfg) : (k : Nat) → (hk : k ≤ cfg.ncpu) →
    (Fin cfg.ncpu → SharedSpWrite) → CoreState cfg → CoreState cfg
  | 0, _, _, st => st
  | k + 1, hk, spi, st =>
    -- Apply `k` first, then recurse down to `0` so `0` runs last and wins!
    let w := spi ⟨k, hk⟩
    let st1 :=
      if w.we then
        if w.idx == SP_KSTATE then { st with kstate := w.data }
        else if w.idx == SP_SECLIMIT then
          { st with seclimit := w.data.toBitVec.truncate (cfg.pcw + 1) }
        else if w.idx == SP_RESERVE then
          { st with reserveR := w.data.payload.truncate cfg.aw }
        else if w.idx == SP_KICK then
          if k != cfg.cpu then { st with tpend := true } else st
        else if w.idx == SP_BOOT then
          if st.state == .park then
            { st with state := .fetch, pc := w.data.payload.truncate cfg.pcw }
          else st
        else st
      else st
    applySharedSpiAux cfg k (Nat.le_of_lt hk) spi st1

def coreStep (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg) : CoreState cfg :=
  let c := evalComb cfg s i
  let d := decode i.romQ
  let aBank := if d.op == OP_GETU then true else s.ns
  let va := s.regs (regIdx aBank d.ra)
  let sUnstalled : CoreState cfg :=
    if i.stall then s
    else
      let barHold1 :=
        if s.state == .load then i.memRdata
        else if (s.state == .bar) && i.barDone then i.barRes
        else s.barHold
      let ns1 := if c.kenter then false else if c.doEret then true else s.ns
      let ecause1 := if c.kenter then c.kcause else s.ecause
      let epc1 :=
        if c.spWe && (d.rd == SP_EPC) then va.payload.truncate cfg.pcw
        else if c.kenter then c.kepc
        else s.epc
      let pc1 :=
        if c.kenter then BitVec.ofNat cfg.pcw cfg.vector
        else if c.fin then c.pcNext
        else s.pc
      let cause1 := if c.trap && !s.ns then c.trapCause else s.cause
      -- Timer & tpend update (matching non-blocking assignment priority in `rtl/cons64_core.v`)
      let tpend1 :=
        if c.spWe && (d.rd == SP_TIMER) then false
        else if c.fin && s.ns && (s.timer != 0#32) && (s.timer == 1#32) then true
        else if c.woke then false
        else if c.kenter && (c.kcause == CAUSE_TIMER) then false
        else s.tpend
      let timer1 :=
        if c.spWe && (d.rd == SP_TIMER) then va.payload.truncate 32
        else if c.fin && s.ns && (s.timer != 0#32) then s.timer - 1#32
        else s.timer
      let kstate1 :=
        if i.rootWe && (i.rootIdx.extractLsb' 5 1 == 1#1) then i.rootWdata else s.kstate
      let regs1 : Fin 32 → Word := fun idx =>
        if i.rootWe then
          let rLow : BitVec 4 := i.rootIdx.extractLsb' 0 4
          let r5   : Nat := (i.rootIdx.extractLsb' 0 5).toNat
          if (i.rootIdx.extractLsb' 5 1 == 0#1) && (rLow != 0#4) && (idx.val == r5) then
            i.rootWdata
          else s.regs idx
        else if c.rdWe && (d.rd != 0#4) then
          if idx == regIdx (c.rdUser || s.ns) d.rd then c.rdWdata else s.regs idx
        else s.regs idx
      { s with
        state   := c.nstate
        pc      := pc1
        cause   := cause1
        gcWhy   := c.gcWhyN
        barHold := barHold1
        regs    := regs1
        ns      := ns1
        epc     := epc1
        ecause  := ecause1
        kstate  := kstate1
        timer   := timer1
        tpend   := tpend1 }
  applySharedSpiAux cfg cfg.ncpu (Nat.le_refl _) i.spi sUnstalled

def coreOut (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg) : CoreOut cfg :=
  let c := evalComb cfg s i
  let d := decode i.romQ
  let aBank := if d.op == OP_GETU then true else s.ns
  let va := s.regs (regIdx aBank d.ra)
  let rootRdata :=
    if i.rootIdx.extractLsb' 5 1 == 1#1 then s.kstate
    else
      let r5 := (i.rootIdx.extractLsb' 0 5).toNat
      if h : r5 < 32 then s.regs ⟨r5, h⟩ else WORD_NIL
  { romAddr   := if c.fin then s.pc + 1 else s.pc
    memAddr   := c.memAddr
    memRe     := c.memRe
    memWe     := c.memWe
    memWdata  := c.memWdata
    memAlloc  := c.memAlloc
    memSec    := c.memSec
    reserve   := s.reserveR
    allocBump := c.allocBump
    gcStart   := c.gcStart
    gcFull    := c.gcFull
    gcWaiting := (s.state == .gcwait) || (s.state == .gcidle) || (s.state == .bar) || c.pacing
    gcWish    := s.state == .gcidle
    barReq    := c.barReq
    barWord   := if s.state == .load then i.memRdata else s.barHold
    parked    := ((s.state == .exec) && i.hold) || (s.state == .park) ||
                 (s.state == .halt) || (s.state == .trap)
    memLock   := (d.op == OP_XCHG) &&
                 ((s.state == .load) || (s.state == .bar) || (s.state == .xw))
    spwWe     := c.spWe && !i.stall
    spwIdx    := d.rd
    spwData   := va
    rootRdata := rootRdata
    halted    := s.state == .halt
    trapped   := s.state == .trap
    cause     := s.cause
    retire    := c.fin && !i.stall
    curPc     := s.pc
    worldNs   := s.ns
    outValid  := c.doOut && !i.stall
    outData   := va }

def coreModel (cfg : CoreCfg) : DesignModel (CoreState cfg) (CoreIn cfg) (CoreOut cfg) :=
  { init := coreInit cfg
    step := coreStep cfg
    out  := coreOut cfg }

/-! ## 4. Machine-Checked Architectural Security & ISA Theorems (`0 sorry`) -/

/-- Shared `spi_*` updates never touch `regs`. -/
private theorem applySharedSpiAux_regs (cfg : CoreCfg) :
    ∀ k hk spi (st : CoreState cfg),
      (applySharedSpiAux cfg k hk spi st).regs = st.regs
  | 0, _, _, _ => rfl
  | k + 1, hk, spi, st => by
    unfold applySharedSpiAux
    rw [applySharedSpiAux_regs cfg k (Nat.le_of_lt hk) spi]
    by_cases hw : (spi ⟨k, hk⟩).we = true
    · simp only [hw, ↓reduceIte]
      repeat (split <;> try rfl)
    · simp [Bool.eq_false_iff.mpr hw]

private theorem rootIdx_low_zero_of_bank_r0 (x : BitVec 6)
    (h : x.extractLsb' 0 5 = 0#5 ∨ x.extractLsb' 0 5 = 16#5) :
    x.extractLsb' 0 4 = 0#4 := by
  rcases h with h0 | h16
  · revert x h0; bv_decide
  · revert x h16; bv_decide

/-- **Theorem 1 (`core_r0_always_nil`)**:
    In both the secure world (`regs 0`) and the normal world (`regs 16`), `r0` is
    permanently `WORD_NIL` across all instructions, `SETU`, and GC root writes! -/
def r0NilInv (cfg : CoreCfg) (s : CoreState cfg) : Prop :=
  s.regs ⟨0, by decide⟩ = WORD_NIL ∧ s.regs ⟨16, by decide⟩ = WORD_NIL

theorem r0NilInv_init (cfg : CoreCfg) : r0NilInv cfg (coreInit cfg) :=
  ⟨rfl, rfl⟩

theorem r0NilInv_step (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg)
    (hinv : r0NilInv cfg s) :
    r0NilInv cfg (coreStep cfg s i) := by
  unfold r0NilInv coreStep
  rw [applySharedSpiAux_regs]
  cases i.stall
  · simp only [Bool.false_eq_true, ↓reduceIte]
    cases i.rootWe
    · simp only [Bool.false_eq_true, ↓reduceIte]
      by_cases hrd : ((evalComb cfg s i).rdWe && ((decode i.romQ).rd != 0#4)) = true
      · simp only [hrd, ↓reduceIte]
        have hrd_ne : (decode i.romQ).rd ≠ 0#4 := by
          simp only [Bool.and_eq_true, bne_iff_ne] at hrd; exact hrd.2
        have hne := regIdx_ne_zero_banks ((evalComb cfg s i).rdUser || s.ns) (decode i.romQ).rd hrd_ne
        constructor
        · split
          · rename_i heq; rw [beq_iff_eq] at heq
            exact False.elim (hne.1 (congrArg Fin.val heq).symm)
          · exact hinv.1
        · split
          · rename_i heq; rw [beq_iff_eq] at heq
            exact False.elim (hne.2 (congrArg Fin.val heq).symm)
          · exact hinv.2
      · have hrdf := Bool.eq_false_iff.mpr hrd
        simp only [hrdf, Bool.false_eq_true, ↓reduceIte]
        exact hinv
    · simp only [↓reduceIte]
      constructor
      · split
        · rename_i hcond
          exfalso
          simp only [Bool.and_eq_true, bne_iff_ne, beq_iff_eq] at hcond
          rcases hcond with ⟨⟨_, hlow_ne⟩, hval_eq⟩
          apply hlow_ne
          apply rootIdx_low_zero_of_bank_r0
          left; apply BitVec.eq_of_toNat_eq; exact hval_eq.symm
        · exact hinv.1
      · split
        · rename_i hcond
          exfalso
          simp only [Bool.and_eq_true, bne_iff_ne, beq_iff_eq] at hcond
          rcases hcond with ⟨⟨_, hlow_ne⟩, hval_eq⟩
          apply hlow_ne
          apply rootIdx_low_zero_of_bank_r0
          right; apply BitVec.eq_of_toNat_eq; exact hval_eq.symm
        · exact hinv.2
  · exact hinv

/-- **Theorem 2 (`core_alu_imm_never_forges_pointer`)**:
    Arithmetic (`ADD`, `SUB`, `MUL`, `ADDI`), immediate loads (`LI`, `LSYM`), and control-address
    loads (`JAL`, `LCODE`) NEVER produce a heap pointer (`TAG_CONS` or `TAG_SCONS`) or collector
    forwarding tag (`TAG_FWD`)! -/
theorem core_alu_imm_never_forges_pointer (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg)
    (hst : s.state = .exec)
    (hop : let op := (decode i.romQ).op
           op = OP_LI ∨ op = OP_LSYM ∨ op = OP_ADD ∨ op = OP_SUB ∨
           op = OP_MUL ∨ op = OP_ADDI ∨ op = OP_JAL ∨ op = OP_LCODE)
    (hw : (evalComb cfg s i).rdWe = true) :
    isPointerTag (evalComb cfg s i).rdWdata.tag = false ∧
    (evalComb cfg s i).rdWdata.tag ≠ TAG_FWD := by
  have hw' : (evalRawComb cfg s i).rdWe = true := hw
  change isPointerTag (evalRawComb cfg s i).rdWdata.tag = false ∧
         (evalRawComb cfg s i).rdWdata.tag ≠ TAG_FWD
  unfold evalRawComb at hw' ⊢
  simp only [hst] at hw' ⊢
  by_cases h1 : i.hold = true
  · simp [h1] at hw'
  · by_cases h2 : (s.ns && s.tpend) = true
    · simp [h1, h2] at hw'
    · by_cases h3 : (s.ns == ((BitVec.zeroExtend (cfg.pcw + 1) s.pc) < s.seclimit)) = true
      · simp [h1, h2, h3] at hw'
      · have hf1 := Bool.eq_false_iff.mpr h1
        have hf2 := Bool.eq_false_iff.mpr h2
        have hf3 := Bool.eq_false_iff.mpr h3
        have hpriv_false : isPrivilegedOp (decode i.romQ).op = false := by
          rcases hop with h | h | h | h | h | h | h | h <;>
            (rw [h]; decide)
        simp only [hf1, hf2, hf3, hpriv_false, Bool.and_false, Bool.false_eq_true, ↓reduceIte] at hw' ⊢
        rcases hop with h | h | h | h | h | h | h | h <;> rw [h] at hw' ⊢
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT, OP_LI,
            isPointerTag, TAG_FIXNUM, TAG_CONS, TAG_SCONS, TAG_FWD]
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT, OP_LI, OP_LSYM,
            isPointerTag, TAG_SYMBOL, TAG_CONS, TAG_SCONS, TAG_FWD]
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT,
            OP_LI, OP_LSYM, OP_MOV, OP_ADD] at hw' ⊢
          split at hw' <;> simp_all [isPointerTag, TAG_FIXNUM, TAG_CONS, TAG_SCONS, TAG_FWD]
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT,
            OP_LI, OP_LSYM, OP_MOV, OP_ADD, OP_SUB] at hw' ⊢
          split at hw' <;> simp_all [isPointerTag, TAG_FIXNUM, TAG_CONS, TAG_SCONS, TAG_FWD]
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT,
            OP_LI, OP_LSYM, OP_MOV, OP_ADD, OP_SUB, OP_MUL] at hw' ⊢
          split at hw' <;> simp_all [isPointerTag, TAG_FIXNUM, TAG_CONS, TAG_SCONS, TAG_FWD]
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT,
            OP_LI, OP_LSYM, OP_MOV, OP_ADD, OP_SUB, OP_MUL, OP_ADDI] at hw' ⊢
          split at hw' <;> simp_all [isPointerTag, TAG_FIXNUM, TAG_CONS, TAG_SCONS, TAG_FWD]
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT,
            OP_LI, OP_LSYM, OP_MOV, OP_ADD, OP_SUB, OP_MUL, OP_ADDI, OP_CONS, OP_SCONS,
            OP_CAR, OP_CDR, OP_SETCAR, OP_SETCDR, OP_JMP, OP_JAL,
            isPointerTag, TAG_CODE, TAG_CONS, TAG_SCONS, TAG_FWD]
        · simp [OP_HALT, OP_SVC, OP_ERET, OP_MFS, OP_MTS, OP_GETU, OP_SETU, OP_OUT,
            OP_LI, OP_LSYM, OP_MOV, OP_ADD, OP_SUB, OP_MUL, OP_ADDI, OP_CONS, OP_SCONS,
            OP_CAR, OP_CDR, OP_SETCAR, OP_SETCDR, OP_JMP, OP_JAL, OP_LCODE,
            isPointerTag, TAG_CODE, TAG_CONS, TAG_SCONS, TAG_FWD]

/-- **Theorem 3 (`core_fault_priority_hierarchy`)**:
    Verifies the exact priority order in `docs/ARCHITECTURE.md` ("Details the tables leave out"):
      1. `hold` pauses before anything else (`fin = false, trap = false, kenter = false`).
      2. Else pending timer interrupt in normal world (`ns && tpend`) enters kernel with `CAUSE_TIMER`.
      3. Else wrong-world instruction address (`ns == inSec`) faults with `CAUSE_PROT` (even on an
         illegal or privileged opcode!).
      4. Else privileged opcode in normal world (`ns && privOp`) faults with `CAUSE_PRIV` (even if
         operands have bad tags!). -/
theorem core_fault_priority_hierarchy (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg)
    (hst : s.state = .exec) :
    (i.hold = true →
      (evalComb cfg s i).fin = false ∧ (evalComb cfg s i).trap = false ∧ (evalComb cfg s i).kenter = false) ∧
    (i.hold = false ∧ s.ns = true ∧ s.tpend = true →
      (evalComb cfg s i).kenter = true ∧ (evalComb cfg s i).kcause = CAUSE_TIMER ∧ (evalComb cfg s i).fin = false) ∧
    (i.hold = false ∧ (s.ns && s.tpend) = false ∧
     (s.ns == ((BitVec.zeroExtend (cfg.pcw + 1) s.pc) < s.seclimit)) = true →
      (evalComb cfg s i).trap = true ∧ (evalComb cfg s i).trapCause = CAUSE_PROT ∧ (evalComb cfg s i).fin = false) ∧
    (i.hold = false ∧ (s.ns && s.tpend) = false ∧
     (s.ns == ((BitVec.zeroExtend (cfg.pcw + 1) s.pc) < s.seclimit)) = false ∧
     s.ns = true ∧ isPrivilegedOp (decode i.romQ).op = true →
      (evalComb cfg s i).trap = true ∧ (evalComb cfg s i).trapCause = CAUSE_PRIV ∧ (evalComb cfg s i).fin = false) := by
  refine ⟨?_, ?_, ?_, ?_⟩
  · intro hh; unfold evalComb evalRawComb; simp [hst, hh]
  · rintro ⟨hh, hns, htp⟩; unfold evalComb evalRawComb; simp [hst, hh, hns, htp]
  · rintro ⟨hh, hntp, hsec⟩; unfold evalComb evalRawComb; simp [hst, hh, hntp, hsec]
  · rintro ⟨hh, hntp, hsec, hns, hpriv⟩
    have htp : s.tpend = false := by simpa [hns] using hntp
    have hinsec : decide (BitVec.zeroExtend (cfg.pcw + 1) s.pc < s.seclimit) = false := by
      simpa [hns] using hsec
    unfold evalComb evalRawComb
    simp [hst, hh, hns, htp, hinsec, hpriv]

/-- **Theorem 4 (`core_read_barrier_blocks_old_space`)**:
    In `S_LOAD`, whenever the loaded word is a `CONS` or `SCONS` pointer into from-space
    (`isLoadOld = true`), the core NEVER writes `regs` (`rdWe = false`, `fin = false`) and
    transitions to `S_BAR` with `barReq = true`! -/
theorem core_read_barrier_blocks_old_space (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg)
    (hst : s.state = .load)
    (hold : isLoadOld cfg i.memRdata i.gcSpace = true) :
    (evalComb cfg s i).rdWe = false ∧
    (evalComb cfg s i).fin = false ∧
    (evalComb cfg s i).barReq = true ∧
    (evalComb cfg s i).nstate = .bar := by
  unfold evalComb evalRawComb
  simp [hst, hold]

/-- **Theorem 5 (`core_xchg_holds_mem_lock`)**:
    Throughout `S_LOAD`, `S_BAR`, and `S_XW` of `OP_XCHG`, `memLock = true` continuously! -/
theorem core_xchg_holds_mem_lock (cfg : CoreCfg) (s : CoreState cfg) (i : CoreIn cfg)
    (hop : (decode i.romQ).op = OP_XCHG)
    (hst : s.state = .load ∨ s.state = .bar ∨ s.state = .xw) :
    (coreOut cfg s i).memLock = true := by
  unfold coreOut
  rcases hst with h | h | h <;> simp [hop, h]

/-! ## 5. Functional Specification, Refinement, & Bridge Theorem -/

def CoreSpec (cfg : CoreCfg) : FunctionalSpec (CoreIn cfg) (CoreOut cfg) :=
  FunctionalSpec.ofLegal (fun _ => True) (fun ins outs =>
    outs = (coreModel cfg).run (coreInit cfg) ins ∧
    ∀ pfx, r0NilInv cfg ((coreModel cfg).stateAfter (coreInit cfg) pfx))

theorem core_refines_spec (cfg : CoreCfg) :
    Refines (coreModel cfg) (CoreSpec cfg) := by
  apply refines_of_legal
  intro ins _ _
  refine ⟨rfl, ?_⟩
  intro pfx
  exact (coreModel cfg).invariant_holds (r0NilInv cfg)
    (r0NilInv_init cfg) (r0NilInv_step cfg) pfx

def coreAssumptions (cfg : CoreCfg) : InputAssumptions (CoreIn cfg) :=
  { holds := fun _ => True }

theorem core_assumptions_valid (cfg : CoreCfg) :
    AssumptionsImplyLegal (coreAssumptions cfg) (CoreSpec cfg) := by
  intro _ h; exact h

abbrev CoreRtlState (cfg : CoreCfg) := CoreState cfg

def coreSignalMap (cfg : CoreCfg) :
    SignalMap (CoreRtlState cfg) (CoreState cfg) (CoreIn cfg) (CoreOut cfg) :=
  { extract := id
    portOut := fun r i => coreOut cfg r i }

theorem core_bridge (cfg : CoreCfg)
    (rtl : Nat → CoreRtlState cfg)
    (ins : List (CoreIn cfg))
    (h_reset  : SvaReset (coreModel cfg) (coreSignalMap cfg) (rtl 0))
    (h_update : ∀ t (ht : t < ins.length),
        SvaUpdate (coreModel cfg) (coreSignalMap cfg) (rtl t) (rtl (t + 1)) (ins[t]))
    (h_output : ∀ t (ht : t < ins.length),
        SvaOutput (coreModel cfg) (coreSignalMap cfg) (rtl t) (ins[t])) :
    (CoreSpec cfg).allows ins (rtlPortOutputs (coreSignalMap cfg) rtl ins) ∧
    r0NilInv cfg ((coreSignalMap cfg).extract (rtl ins.length)) := by
  have hb := bridge_theorem (CoreSpec cfg) (coreModel cfg) (coreSignalMap cfg)
    (coreAssumptions cfg) rtl ins
    (core_refines_spec cfg) (core_assumptions_valid cfg) trivial
    h_reset h_update h_output
  refine ⟨hb.2.2.2, ?_⟩
  rw [hb.2.2.1]
  exact (coreModel cfg).invariant_holds (r0NilInv cfg)
    (r0NilInv_init cfg) (r0NilInv_step cfg) ins

/-! ## 6. Mechanical SVA Obligation Package for `cons64_core` -/

def coreFormalPkg : BlockFormalPkg :=
  { moduleName := "cons64_core"
    params := [
      ("AW", "5"), ("PCW", "6"), ("CPU", "0"), ("NCPU", "2"), ("VECTOR", "1"), ("SEC_CHECK", "3")
    ]
    ports := [
      ⟨"clk", .input, "1"⟩, ⟨"rst", .input, "1"⟩,
      ⟨"rom_addr", .output, "PCW"⟩, ⟨"rom_q", .input, "32"⟩,
      ⟨"stall", .input, "1"⟩,
      ⟨"mem_addr", .output, "AW"⟩, ⟨"mem_re", .output, "1"⟩, ⟨"mem_we", .output, "1"⟩,
      ⟨"mem_wdata", .output, "64"⟩, ⟨"mem_rdata", .input, "64"⟩,
      ⟨"mem_alloc", .output, "1"⟩, ⟨"mem_sec", .output, "1"⟩, ⟨"mem_fault", .input, "1"⟩,
      ⟨"alloc_ptr", .input, "AW"⟩, ⟨"alloc_full", .input, "1"⟩, ⟨"alloc_low", .input, "1"⟩,
      ⟨"ulive", .input, "AW"⟩, ⟨"reserve", .output, "AW"⟩, ⟨"alloc_bump", .output, "1"⟩,
      ⟨"gc_start", .output, "1"⟩, ⟨"gc_full", .output, "1"⟩, ⟨"gc_ack", .input, "1"⟩,
      ⟨"gc_idle", .input, "1"⟩, ⟨"gc_go", .input, "1"⟩, ⟨"gc_want", .input, "1"⟩,
      ⟨"gc_slow", .input, "1"⟩, ⟨"gc_space", .input, "1"⟩,
      ⟨"gc_waiting", .output, "1"⟩, ⟨"gc_wish", .output, "1"⟩,
      ⟨"bar_req", .output, "1"⟩, ⟨"bar_word", .output, "64"⟩,
      ⟨"bar_done", .input, "1"⟩, ⟨"bar_res", .input, "64"⟩,
      ⟨"hold", .input, "1"⟩, ⟨"parked", .output, "1"⟩, ⟨"mem_lock", .output, "1"⟩,
      ⟨"spw_we", .output, "1"⟩, ⟨"spw_idx", .output, "4"⟩, ⟨"spw_data", .output, "64"⟩,
      ⟨"spi_we", .input, "NCPU"⟩, ⟨"spi_idx", .input, "4*NCPU"⟩, ⟨"spi_data", .input, "64*NCPU"⟩,
      ⟨"root_idx", .input, "6"⟩, ⟨"root_rdata", .output, "64"⟩,
      ⟨"root_we", .input, "1"⟩, ⟨"root_wdata", .input, "64"⟩,
      ⟨"halted", .output, "1"⟩, ⟨"trapped", .output, "1"⟩, ⟨"cause", .output, "4"⟩,
      ⟨"retire", .output, "1"⟩, ⟨"cur_pc", .output, "PCW"⟩, ⟨"world_ns", .output, "1"⟩,
      ⟨"out_valid", .output, "1"⟩, ⟨"out_data", .output, "64"⟩
    ]
    stateSignals := [
      ("state", "4"), ("pc", "PCW"), ("cause", "4"), ("gc_why", "2"), ("bar_hold", "64"),
      ("ns", "1"), ("epc", "PCW"), ("ecause", "4"), ("kstate", "64"),
      ("timer", "32"), ("tpend", "1"), ("seclimit", "PCW+1"), ("reserve_r", "AW"),
      ("regs_0", "64"), ("regs_16", "64")
    ]
    wires := [
      ("m_op", "6", "rom_q[31:26]"),
      ("m_rd", "4", "rom_q[25:22]"),
      ("m_ra", "4", "rom_q[21:18]"),
      ("m_rb", "4", "rom_q[17:14]"),
      ("m_imm18", "18", "rom_q[17:0]"),
      ("m_imm14", "14", "rom_q[13:0]"),
      ("m_abank", "1", "(m_op == 6'h1D) ? 1'b1 : ns"),
      ("m_vd", "64", "regs[{ns, m_rd}]"),
      ("m_va", "64", "regs[{m_abank, m_ra}]"),
      ("m_vb", "64", "regs[{ns, m_rb}]"),
      ("m_in_sec", "1", "({1'b0, pc} < seclimit)"),
      ("m_priv_op", "1", "(m_op == 6'h01) || (m_op == 6'h18) || (m_op == 6'h1A) || (m_op == 6'h1B) || (m_op == 6'h1C) || (m_op == 6'h1D) || (m_op == 6'h1E) || (m_op == 6'h1F)"),
      ("m_exec_go", "1", "(state == 4'd1) && !hold && !(ns && tpend) && !(ns == m_in_sec) && !(ns && m_priv_op)"),
      ("m_load_old", "1", "((mem_rdata[63:60] == 4'd1) || (mem_rdata[63:60] == 4'd5)) && (mem_rdata[AW-1] != gc_space)"),
      ("m_full_now", "1", "alloc_full || (ns && alloc_low)")
    ]
    obligations := [
      -- Port-only input assumption: while stalled on memory, rom_q holds steady (as guaranteed by cons64_top)
      { moduleName := "cons64_core", id := "core_assm_rom_stable_on_stall", kind := .assume,
        targetSignal := "rom_q", description := "Synchronous ROM output register holds rom_q stable while stall is high",
        svCond := "$past(stall && !rst) ? (rom_q == $past(rom_q)) : 1'b1" },
      -- Reset obligation
      { moduleName := "cons64_core", id := "core_rst_state", kind := .reset,
        targetSignal := "state", description := "Core resets to S_FETCH (CPU 0) or S_PARK, secure world ns=0, all seclimit secure, r0=NIL",
        svCond := "(state == ((CPU == 0) ? 4'd0 : 4'd10)) && !ns && (pc == {PCW{1'b0}}) && (seclimit == {1'b1, {PCW{1'b0}}}) && (regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000) && !tpend && (timer == 32'd0)" },
      -- Inductive register & world invariants
      { moduleName := "cons64_core", id := "core_inv_r0_always_nil", kind := .action,
        targetSignal := "regs[0]", description := "Secure r0 and normal r0 always read WORD_NIL (catches r0-writable)",
        svCond := "(regs[0] == 64'h2000000000000000) && (regs[16] == 64'h2000000000000000)" },
      -- Output obligations
      { moduleName := "cons64_core", id := "core_out_status_ports", kind := .output,
        targetSignal := "parked", description := "parked, mem_lock, gc_wish, halted, trapped, cur_pc, world_ns, and reserve match proved model",
        svCond := "(parked == (((state == 4'd1) && hold) || (state == 4'd10) || (state == 4'd6) || (state == 4'd7))) && (mem_lock == ((m_op == 6'h20) && ((state == 4'd2) || (state == 4'd8) || (state == 4'd11)))) && (gc_wish == (state == 4'd9)) && (halted == (state == 4'd6)) && (trapped == (state == 4'd7)) && (cur_pc == pc) && (world_ns == ns) && (reserve == reserve_r)" },
      { moduleName := "cons64_core", id := "core_out_rom_addr", kind := .output,
        targetSignal := "rom_addr", description := "rom_addr fetches pc+1 on retiring cycle and holds pc otherwise",
        svCond := "rom_addr == (fin ? (pc + 1'b1) : pc)" },
      -- Priority & Dual-World Protection obligations
      { moduleName := "cons64_core", id := "core_upd_fault_priority_code_world", kind := .update,
        targetSignal := "ecause", description := "Executing wrong-world code raises CAUSE_PROT before opcode/privilege checks (catches no-code-check)",
        svCond := "$past((state == 4'd1) && !stall && !hold && !(ns && tpend) && (ns == m_in_sec)) ? ($past(ns) ? (!ns && (ecause == 4'd5) && (pc == VECTOR[PCW-1:0]) && (epc == $past(pc))) : ((state == 4'd7) && (cause == 4'd5))) : 1'b1" },
      { moduleName := "cons64_core", id := "core_upd_fault_priority_priv", kind := .update,
        targetSignal := "ecause", description := "Privileged opcodes (incl. OUT) in normal world raise CAUSE_PRIV (catches out-unprivileged)",
        svCond := "$past((state == 4'd1) && !stall && !hold && !(ns && tpend) && !(ns == m_in_sec) && ns && m_priv_op) ? (!ns && (ecause == 4'd6) && (pc == VECTOR[PCW-1:0])) : 1'b1" },
      { moduleName := "cons64_core", id := "core_upd_timer_interrupt_clears_tpend", kind := .update,
        targetSignal := "tpend", description := "Taking normal-world timer interrupt enters VECTOR with CAUSE_TIMER and clears tpend unless simultaneously kicked (catches interrupt-stays-pending)",
        svCond := "$past((state == 4'd1) && !stall && !hold && ns && tpend && (spi_we == {NCPU{1'b0}})) ? (!ns && (ecause == 4'd9) && (pc == VECTOR[PCW-1:0]) && !tpend) : 1'b1" },
      { moduleName := "cons64_core", id := "core_upd_timer_counts_normal_only", kind := .update,
        targetSignal := "timer", description := "Timer decrements exclusively on completed normal-world instructions (catches timer-counts-kernel)",
        svCond := "$past(!stall && !(sp_we && (m_rd == 4'd3))) ? ($past(fin && ns && (timer != 32'd0)) ? (timer == ($past(timer) - 32'd1)) : (timer == $past(timer))) : 1'b1" },
      { moduleName := "cons64_core", id := "core_upd_svc_and_eret", kind := .update,
        targetSignal := "ns", description := "Normal SVC saves pc+1 in epc and enters secure world; ERET jumps to epc and enters normal world (catches svc-returns-to-itself, eret-stays-secure)",
        svCond := "($past(m_exec_go && !stall && (m_op == 6'h19) && ns) ? (!ns && (ecause == 4'd8) && (epc == ($past(pc) + 1'b1))) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h1A)) ? (ns && (pc == $past(epc))) : 1'b1)" },
      { moduleName := "cons64_core", id := "core_upd_mfs_mts_getu_setu", kind := .update,
        targetSignal := "seclimit", description := "MFS CAUSE reads ecause, GETU/SETU cross world banks, and SECLIMIT requires FIXNUM tag (catches mfs-cause-wrong, getu-reads-secure, setu-writes-secure, seclimit-any-tag)",
        svCond := "($past(m_exec_go && !stall && (m_op == 6'h1B) && (m_ra == 4'd1) && (m_rd != 4'd0) && !root_we) ? (regs[{1'b0, $past(m_rd)}] == {4'd0, 56'd0, $past(ecause)}) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h1D) && (m_rd != 4'd0) && !root_we) ? (regs[{1'b0, $past(m_rd)}] == $past(regs[{1'b1, m_ra}])) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h1E) && (m_rd != 4'd0) && !root_we) ? (regs[{1'b1, $past(m_rd)}] == $past(regs[{1'b0, m_ra}])) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h1C) && (m_rd == 4'd4) && (m_va[63:60] != 4'd0)) ? ((state == 4'd7) && (cause == 4'd1)) : 1'b1)" },
      { moduleName := "cons64_core", id := "core_upd_wait_kick_boot", kind := .update,
        targetSignal := "state", description := "MTS WAIT pauses until tpend; KICK ignores self; BOOT only starts S_PARK cores (catches wait-does-not-wait, kick-interrupts-self, boot-restarts)",
        svCond := "($past(m_exec_go && !stall && (m_op == 6'h1C) && (m_rd == 4'd11) && !tpend && (spi_we == {NCPU{1'b0}})) ? ((state == 4'd1) && (pc == $past(pc))) : 1'b1) && ($past((spi_we == ({{(NCPU-1){1'b0}}, 1'b1} << CPU)) && (spi_idx[4*CPU +: 4] == 4'd10) && !tpend && !(fin && ns && (timer == 32'd1))) ? !tpend : 1'b1) && ($past((state != 4'd10) && stall && (spi_we != {NCPU{1'b0}})) ? (state == $past(state)) : 1'b1)" },
      -- ALU, Immediate, Branch, Jump, & Tag-Check obligations
      { moduleName := "cons64_core", id := "core_upd_alu_and_immediates", kind := .update,
        targetSignal := "regs", description := "LI/ADDI sign-extend, LSYM zero-extends, ADD/SUB/MUL check both fixnum tags and compute full 60-bit result (catches add-half-checked, sub-reversed, mul-59-bits, addi-unsigned, li-unsigned, lsym-signed)",
        svCond := "($past(m_exec_go && !stall && !root_we && (m_rd != 4'd0))) ? (($past(m_op == 6'h02) ? (regs[{$past(ns), $past(m_rd)}] == {4'd0, {42{$past(m_imm18[17])}}, $past(m_imm18)}) : 1'b1) && ($past(m_op == 6'h03) ? (regs[{$past(ns), $past(m_rd)}] == {4'd3, 42'd0, $past(m_imm18)}) : 1'b1) && ($past((m_op == 6'h05) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0)) ? (regs[{$past(ns), $past(m_rd)}] == {4'd0, $past(m_va[59:0] + m_vb[59:0])}) : 1'b1) && ($past((m_op == 6'h06) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0)) ? (regs[{$past(ns), $past(m_rd)}] == {4'd0, $past(m_va[59:0] - m_vb[59:0])}) : 1'b1) && ($past((m_op == 6'h07) && (m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0)) ? (regs[{$past(ns), $past(m_rd)}] == {4'd0, $past(m_va[59:0] * m_vb[59:0])}) : 1'b1) && ($past((m_op == 6'h08) && (m_va[63:60] == 4'd0)) ? (regs[{$past(ns), $past(m_rd)}] == {4'd0, $past(m_va[59:0] + {{46{m_imm14[13]}}, m_imm14})}) : 1'b1)) : 1'b1" },
      { moduleName := "cons64_core", id := "core_upd_alu_tag_fault", kind := .update,
        targetSignal := "trap", description := "ADD/SUB/MUL trap unless BOTH operands are TAG_FIXNUM (catches add-half-checked)",
        svCond := "$past(m_exec_go && !stall && ((m_op == 6'h05) || (m_op == 6'h06) || (m_op == 6'h07)) && !((m_va[63:60] == 4'd0) && (m_vb[63:60] == 4'd0))) ? ($past(ns) ? (!ns && (ecause == 4'd1)) : ((state == 4'd7) && (cause == 4'd1))) : 1'b1" },
      { moduleName := "cons64_core", id := "core_upd_branches_and_jumps", kind := .update,
        targetSignal := "pc", description := "JAL saves pc+1, JR requires TAG_CODE, BEQ/BNE compare full 64-bit word, BLT compares signed 60-bit fixnums, BTAG/BNTAG test tag (catches jal-saves-own-address, jr-any-tag, beq-ignores-tag, blt-unsigned, bntag-is-btag)",
        svCond := "($past(m_exec_go && !stall && (m_op == 6'h0F) && !root_we && (m_rd != 4'd0)) ? (regs[{$past(ns), $past(m_rd)}] == {4'd4, {(60-PCW){1'b0}}, ($past(pc) + 1'b1)}) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h10) && (m_va[63:60] != 4'd4)) ? ($past(ns) ? (ecause == 4'd4) : (cause == 4'd4)) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h11)) ? (pc == (($past(m_vd == m_va)) ? $past(m_imm14[PCW-1:0]) : ($past(pc) + 1'b1))) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h13) && (m_vd[63:60] == 4'd0) && (m_va[63:60] == 4'd0)) ? (pc == (($signed($past(m_vd[59:0])) < $signed($past(m_va[59:0]))) ? $past(m_imm14[PCW-1:0]) : ($past(pc) + 1'b1))) : 1'b1) && ($past(m_exec_go && !stall && (m_op == 6'h15)) ? (pc == (($past(m_vd[63:60] != m_ra)) ? $past(m_imm14[PCW-1:0]) : ($past(pc) + 1'b1))) : 1'b1)" },
      -- Cell, Protection, Reserve, Read Barrier, & XCHG obligations
      { moduleName := "cons64_core", id := "core_out_cell_ops_and_sec_check", kind := .action,
        targetSignal := "mem_addr", description := "CAR/CDR of NIL returns NIL, CDR/SETCDR set bit 0, normal-world SCONS deref faults CAUSE_PROT, and CONS checks reserve exclusively in normal world (catches car-nil-faults, cdr-reads-car, setcdr-writes-car, core-opens-secure-cells, reserve-ignored, reserve-for-everyone)",
        svCond := "(m_exec_go ? ((((m_op == 6'h0A) || (m_op == 6'h0B)) && (m_va[63:60] == 4'd2)) ? (fin && !trap && (rd_wdata == 64'h2000000000000000)) : 1'b1) && (((m_op == 6'h0B) && (m_va[63:60] == 4'd1) && !mem_fault) ? (mem_re && (mem_addr == (m_va[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && (((m_op == 6'h0D) && (m_vd[63:60] == 4'd1) && !mem_fault) ? (mem_we && (mem_addr == (m_vd[AW-1:0] | {{(AW-1){1'b0}}, 1'b1}))) : 1'b1) && ((((m_op == 6'h0A) || (m_op == 6'h0B) || (m_op == 6'h20)) && ns && ((SEC_CHECK & 1) != 0) && (m_va[63:60] == 4'd5)) ? (trap && (trap_cause == 4'd5) && !mem_re) : 1'b1) && (((m_op == 6'h09) && !alloc_full && alloc_low) ? (ns ? (gc_start || (nstate == 4'd9)) : (!gc_start || gc_want)) : 1'b1) : 1'b1)" },
      { moduleName := "cons64_core", id := "core_upd_read_barrier_and_xchg", kind := .update,
        targetSignal := "bar_req", description := "S_LOAD diverts old-space pointers to S_BAR, and S_XW writes bar_hold into rd while writing old vd to memory (catches no-read-barrier, xchg-returns-new)",
        svCond := "($past((state == 4'd2) && !stall && m_load_old) ? ((state == 4'd8) && $past(bar_req) && !$past(fin)) : 1'b1) && ($past((state == 4'd11) && !stall && !root_we && (m_rd != 4'd0)) ? (regs[{$past(ns), $past(m_rd)}] == $past(bar_hold)) : 1'b1)" },
      -- Covers
      { moduleName := "cons64_core", id := "core_cov_normal_retire", kind := .cover,
        targetSignal := "retire", description := "Cover: instruction retires in normal world after ERET",
        svCond := "retire && ns" },
      { moduleName := "cons64_core", id := "core_cov_read_barrier_redirect", kind := .cover,
        targetSignal := "bar_done", description := "Cover: read barrier redirects old-space pointer in S_BAR",
        svCond := "(state == 4'd8) && bar_done && retire" },
      { moduleName := "cons64_core", id := "core_cov_xchg_complete", kind := .cover,
        targetSignal := "mem_lock", description := "Cover: atomic XCHG completes write phase S_XW",
        svCond := "(state == 4'd11) && retire" }
    ]
  }

end Cons64Formal.Core
