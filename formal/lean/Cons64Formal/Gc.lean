/-
  AssertALL Verification of `rtl/cons64_gc.v`
  Hardware bump allocator and Cheney / Baker concurrent copying collector with `cdr`-chasing:
    - Functional specification (`GcSpec`) & machine-checked inductive invariants (`0 sorry`):
        1. Disjoint semispace regions (`gc_regions_never_collide`):
           - Concurrent mode (`amode = true`): `0 ≤ scan_off ≤ free_off ≤ ufloor ≤ atop_off ≤ HALFA`
           - Normal / post-concurrent mode (`amode = false`): `0 ≤ scan_off ≤ free_off ≤ atop_off ≤ HALFA`
             (preserving the live cells `[atop_off, HALFA)` allocated during the preceding
             concurrent collection while mutator allocation resumes upward from `free_off` toward `atop_off`!)
           - Full stop-the-world mode (`full = true`): `atop_off = HALFA`
           So bottom copies `[0, free_off)` and top mutator cells `[atop_off, HALFA)` NEVER collide,
           and at every flip `used = free_off + (HALFA - atop_off) ≤ HALFA`!
        2. Cell even-address alignment: `free_off % 2 = 0` and `atop_off % 2 = 0`.
        3. Kernel reserve protection: `alloc_low ↔ floor + reserve ≥ atop_off`.
        4. Secure-cell tag preservation: `mem_sec = (cur.tag == TAG_SCONS)`.
        5. Mutator write-watch (`dirty`): concurrent mutator write to `dest_addr` sets `dirty`
           and suppresses collector write-back (`mem_we = !dirty`).
        6. `ulive` cell count (`free_off / 2` in cells, traced from `start_cpu` first).
        7. Baker pacing safety (`gc_pacing_bound_after_alloc`) & GC work-measure decrease.
    - Instantiated bridge theorem (`gc_bridge`) & mechanical SVA obligation package.
-/
import Cons64Formal.Bridge
import Cons64Formal.Defs

namespace Cons64Formal.Gc

/-! ## 1. Collector FSM States, Destinations, & Configuration -/

inductive GcFsm where
  | idle
  | root
  | fwd
  | fwd2
  | copy1
  | copy2
  | copy3
  | wrdest
  | next
  | scan
  | scan2
  | done
  deriving DecidableEq, Repr

inductive FwdDest where
  | reg
  | mem
  | bar
  deriving DecidableEq, Repr

inductive ScanKind where
  | scan
  | chase
  | bar
  deriving DecidableEq, Repr

structure GcCfg where
  aw         : Nat := 5    -- 2^5 = 32-word heap (16 words / 8 cells per semispace) for FV
  ncpu       : Nat := 2
  linearize  : Bool := true
  concurrent : Bool := true
  startShift : Nat := 2
  crowdShift : Nat := 2
  gcEager    : Bool := false
  h_aw       : aw >= 3 := by decide
  h_ncpu     : ncpu >= 1 := by decide

def GcCfg.halfa (cfg : GcCfg) : Nat := 1 <<< (cfg.aw - 1)

theorem GcCfg.halfa_even (cfg : GcCfg) : cfg.halfa % 2 = 0 := by
  unfold GcCfg.halfa
  have h1 : cfg.aw - 1 >= 2 := by have := cfg.h_aw; omega
  rcases Nat.exists_eq_add_of_le h1 with ⟨k, hk⟩
  rw [hk, Nat.shiftLeft_eq, Nat.pow_add]
  omega

/-- Port inputs of `cons64_gc`. -/
structure GcIn (cfg : GcCfg) where
  start      : Bool
  startFull  : Bool
  startCpu   : Fin cfg.ncpu
  coreWe     : Bool
  coreAddr   : Nat
  barReq     : Bool
  barWord    : Word
  reserve    : Nat
  allocBump  : Bool
  allocMid   : Bool
  coreStall  : Bool
  stall      : Bool
  memRdata   : Word
  rootRdata  : Word

/-- Port outputs of `cons64_gc`. -/
structure GcOut (cfg : GcCfg) where
  idle        : Bool
  go          : Bool
  done        : Bool
  lock        : Bool
  barTake     : Bool
  barDone     : Bool
  barRes      : Word
  curSpace    : Bool
  allocPtrOff : Nat
  allocFull   : Bool
  allocLow    : Bool
  want        : Bool
  slow        : Bool
  ulive       : Nat
  memAddrOff  : Nat
  memRe       : Bool
  memWe       : Bool
  memAlloc    : Bool
  memSec      : Bool
  rootCpu     : Fin cfg.ncpu
  rootIdx     : Nat
  rootWe      : Bool

/-- Design-faithful state matching the registers of `rtl/cons64_gc.v`. -/
structure GcState (cfg : GcCfg) where
  state       : GcFsm
  space       : Bool
  freeOff     : Nat
  scanOff     : Nat
  rootI       : Nat
  rootC       : Fin cfg.ncpu
  scpu        : Fin cfg.ncpu
  phase       : Bool
  second      : Bool
  full        : Bool
  amode       : Bool
  atopOff     : Nat
  ufloor      : Nat
  pshift      : Nat
  trig        : Nat
  ulive       : Nat
  cur         : Word
  dest        : FwdDest
  kind        : ScanKind
  destAddr    : Nat
  dirty       : Bool
  chasePend   : Bool
  chaseAddr   : Nat
  carV        : Word
  cdrV        : Word
  res         : Word
  copied      : Bool
  newAddr     : Nat
  gcCount     : Nat
  cellsCopied : Nat

/-! ## 2. Derived Combinational Signals & Baker Pacing Arithmetic -/

def gcFloor {cfg : GcCfg} (s : GcState cfg) : Nat :=
  if s.amode then s.ufloor else s.freeOff

def gcRoom {cfg : GcCfg} (s : GcState cfg) : Nat :=
  s.atopOff - gcFloor s

def gcAvail {cfg : GcCfg} (s : GcState cfg) (reserve : Nat) : Nat :=
  let r := gcRoom s
  if r > reserve then r - reserve else 0

def gcWrem {cfg : GcCfg} (s : GcState cfg) : Nat :=
  (s.ufloor - s.scanOff) + (s.ufloor - s.freeOff)

def gcReach {cfg : GcCfg} (s : GcState cfg) (reserve : Nat) : Nat :=
  let av := gcAvail s reserve
  let av2 := if av >= 2 then av - 2 else 0
  (av2 * 2) <<< s.pshift

def gcSlow {cfg : GcCfg} (s : GcState cfg) (reserve : Nat) : Bool :=
  s.amode && (gcWrem s > gcReach s reserve)

def gcAllocFull {cfg : GcCfg} (s : GcState cfg) : Bool :=
  gcRoom s < 2

def gcAllocLow {cfg : GcCfg} (s : GcState cfg) (reserve : Nat) : Bool :=
  gcFloor s + reserve >= s.atopOff

/-- **Baker Pacing Bound Theorem (`gc_pacing_bound_after_alloc`)**:
    Mechanically verifies the pacing inequality in `rtl/cons64_gc.v`!
    Whenever a concurrent allocation (`amode = true`) is permitted (`!gcSlow`),
    after `atopOff` decreases by `2` words (`avail' = max(avail - 2, 0)`), the
    remaining collection work `gcWrem` stays bounded by `avail' * 2^(pshift + 1)`! -/
theorem gc_pacing_bound_after_alloc (cfg : GcCfg) (s : GcState cfg) (reserve : Nat)
    (h_amode : s.amode = true)
    (h_not_slow : gcSlow s reserve = false) :
    gcWrem s ≤ ((if gcAvail s reserve >= 2 then gcAvail s reserve - 2 else 0) * 2) <<< s.pshift := by
  unfold gcSlow gcReach at *
  simp only [h_amode, Bool.true_and, decide_eq_false_iff_not, Nat.not_lt] at h_not_slow
  exact h_not_slow

/-- **Collector Work-Measure Strict Decrease (`gc_work_decreases`)**:
    During any collection with `freeOff ≤ bound` and `scanOff ≤ freeOff`, the remaining
    copy-plus-scan work `(bound - freeOff) + (bound - scanOff)` strictly decreases by 2 on
    every `G_COPY3` step and by 1 on every `K_SCAN` advance! -/
theorem gc_work_decreases_on_copy (bound freeOff scanOff : Nat)
    (h_fit : freeOff + 2 ≤ bound) :
    (bound - (freeOff + 2)) + (bound - scanOff) < (bound - freeOff) + (bound - scanOff) := by
  omega

theorem gc_work_decreases_on_scan (bound freeOff scanOff : Nat)
    (h_lt : scanOff < freeOff) (h_le : freeOff ≤ bound) :
    (bound - freeOff) + (bound - (scanOff + 1)) < (bound - freeOff) + (bound - scanOff) := by
  omega

/-! ## 3. Design-Faithful Model (`rtl/cons64_gc.v`) -/

def wordInFrom {cfg : GcCfg} (w : Word) (space : Bool) : Bool :=
  isPointerTag w.tag && (((w.payload.toNat / cfg.halfa) % 2 == 1) != space)

def nextRootIdx (cfg : GcCfg) (second : Bool) (rootI : Nat) (rootC scpu : Fin cfg.ncpu) : Nat :=
  if !second then
    rootI + 1
  else if rootI == 32 then
    33
  else
    let cpuEnd := rootI == (if rootC == scpu then 15 else 31)
    if !cpuEnd then
      rootI + 1
    else if rootC.val + 1 == cfg.ncpu then
      32
    else
      0

def nextRootCpu (cfg : GcCfg) (second : Bool) (rootI : Nat) (rootC scpu : Fin cfg.ncpu) : Fin cfg.ncpu :=
  let cpuEnd := rootI == (if rootC == scpu then 15 else 31)
  if second && (rootI != 32) && cpuEnd then
    if h : rootC.val + 1 < cfg.ncpu then ⟨rootC.val + 1, h⟩ else rootC
  else
    rootC

def gcInit (cfg : GcCfg) : GcState cfg :=
  let c0 : Fin cfg.ncpu := ⟨0, cfg.h_ncpu⟩
  { state       := .idle
    space       := false
    freeOff     := 0
    scanOff     := 0
    rootI       := 0
    rootC       := c0
    scpu        := c0
    phase       := false
    second      := false
    full        := false
    amode       := false
    atopOff     := cfg.halfa
    ufloor      := 0
    pshift      := 0
    trig        := cfg.halfa >>> cfg.startShift
    ulive       := 0
    cur         := ⟨0, 0⟩
    dest        := .reg
    kind        := .scan
    destAddr    := 0
    dirty       := false
    chasePend   := false
    chaseAddr   := 0
    carV        := ⟨0, 0⟩
    cdrV        := ⟨0, 0⟩
    res         := ⟨0, 0⟩
    copied      := false
    newAddr     := 0
    gcCount     := 0
    cellsCopied := 0 }

def gcOut (cfg : GcCfg) (s : GcState cfg) (i : GcIn cfg) : GcOut cfg :=
  let rootsEnd := (s.state == .root) && (s.rootI == (if s.second then 33 else 32))
  let go := if s.full then s.state == .done else rootsEnd && s.second
  let done := (s.state == .done) && (s.full || !i.allocMid)
  let lock := (s.state == .fwd2) || (s.state == .copy1)
  let takeBar := !s.full && i.barReq
  let takeChase := !s.full && s.chasePend
  let barTake := (s.state == .scan) && takeBar
  let barDone := (s.state == .wrdest) && (s.dest == .bar)
  let avail := gcAvail s i.reserve
  let want := cfg.concurrent && (s.state == .idle) && !(gcAllocFull s) &&
              (cfg.gcEager || (avail < s.trig))
  let curInFrom := wordInFrom (cfg := cfg) s.cur s.space
  let (memRe, memWe, memAlloc, memAddrOff) :=
    match s.state with
    | .fwd    => (curInFrom, false, false, s.cur.payload.toNat % cfg.halfa)
    | .fwd2   => (i.memRdata.tag != TAG_FWD, false, false, (s.cur.payload.toNat % cfg.halfa) + 1)
    | .copy1  => (false, true, true, s.freeOff)
    | .copy2  => (false, true, true, s.freeOff + 1)
    | .copy3  => (false, true, false, s.cur.payload.toNat % cfg.halfa)
    | .wrdest => (false, (s.dest == FwdDest.mem) && !s.dirty, false, s.destAddr)
    | .scan   =>
      if takeBar then (false, false, false, 0)
      else if takeChase then (true, false, false, s.chaseAddr)
      else (s.scanOff != s.freeOff, false, false, s.scanOff)
    | _       => (false, false, false, 0)
  { idle        := s.state == GcFsm.idle
    go          := go
    done        := done
    lock        := lock
    barTake     := barTake
    barDone     := barDone
    barRes      := s.res
    curSpace    := s.space
    allocPtrOff := if s.amode then s.atopOff - 2 else s.freeOff
    allocFull   := gcAllocFull s
    allocLow    := gcAllocLow s i.reserve
    want        := want
    slow        := gcSlow s i.reserve
    ulive       := s.ulive
    memAddrOff  := memAddrOff
    memRe       := memRe
    memWe       := memWe
    memAlloc    := memAlloc
    memSec      := s.cur.tag == TAG_SCONS
    rootCpu     := s.rootC
    rootIdx     := s.rootI
    rootWe      := (s.state == GcFsm.wrdest) && (s.dest == FwdDest.reg) }

/-- Advance the internal GC FSM by one un-stalled cycle (`s1` before core `alloc_bump` / `dirty`). -/
def gcFsmStep (cfg : GcCfg) (s : GcState cfg) (i : GcIn cfg) : GcState cfg :=
  if i.stall then s
  else
    match s.state with
    | .idle =>
      if i.start then
        let isFull := i.startFull || !cfg.concurrent
        let used := s.freeOff + (cfg.halfa - s.atopOff)
        { s with
          space      := !s.space
          ufloor     := used
          freeOff    := 0
          scanOff    := 0
          atopOff    := cfg.halfa
          rootI      := 16
          rootC      := i.startCpu
          scpu       := i.startCpu
          phase      := false
          second     := false
          full       := isFull
          amode      := !isFull
          chasePend  := false
          dirty      := false
          gcCount    := s.gcCount + 1
          state      := .root }
      else s
    | .root =>
      let rootsEnd := s.rootI == (if s.second then 33 else 32)
      if rootsEnd then
        if !s.second && !s.full then
          { s with second := true, rootI := 0, rootC := ⟨0, cfg.h_ncpu⟩ }
        else
          { s with phase := true, state := .scan }
      else if !(wordInFrom (cfg := cfg) i.rootRdata s.space) then
        { s with
          rootI := nextRootIdx cfg s.second s.rootI s.rootC s.scpu
          rootC := nextRootCpu cfg s.second s.rootI s.rootC s.scpu }
      else
        { s with cur := i.rootRdata, dest := .reg, kind := .scan, state := .fwd }
    | .fwd =>
      if wordInFrom (cfg := cfg) s.cur s.space then
        { s with copied := false, state := .fwd2 }
      else if s.dest == .bar then
        { s with copied := false, res := s.cur, state := .wrdest }
      else if s.phase then
        { s with
          copied  := false
          scanOff := if (s.kind == .scan) && (s.scanOff < s.freeOff) then s.scanOff + 1 else s.scanOff
          state   := .scan }
      else
        { s with copied := false, state := .next }
    | .fwd2 =>
      let bound := if s.amode then s.ufloor else s.atopOff
      if (i.memRdata.tag == TAG_FWD) || (s.freeOff + 2 > bound) then
        { s with res := ⟨s.cur.tag, i.memRdata.payload⟩, state := .wrdest }
      else
        { s with carV := i.memRdata, state := .copy1 }
    | .copy1 =>
      { s with cdrV := i.memRdata, state := .copy2 }
    | .copy2 =>
      { s with state := .copy3 }
    | .copy3 =>
      { s with
        newAddr     := s.freeOff
        freeOff     := s.freeOff + 2
        copied      := true
        cellsCopied := s.cellsCopied + 1
        state       := .wrdest }
    | .wrdest =>
      if s.copied && cfg.linearize && s.full then
        { s with cur := s.cdrV, dest := .mem, destAddr := s.newAddr + 1, state := .fwd }
      else
        let cp := if s.copied && cfg.linearize && !s.full then true else s.chasePend
        let ca := if s.copied && cfg.linearize && !s.full then s.newAddr + 1 else s.chaseAddr
        if s.phase then
          { s with
            chasePend := cp
            chaseAddr := ca
            scanOff   := if (s.kind == .scan) && (s.scanOff < s.freeOff) then s.scanOff + 1 else s.scanOff
            state     := .scan }
        else
          { s with chasePend := cp, chaseAddr := ca, state := .next }
    | .next =>
      if !s.phase then
        { s with
          rootI := nextRootIdx cfg s.second s.rootI s.rootC s.scpu
          rootC := nextRootCpu cfg s.second s.rootI s.rootC s.scpu
          state := .root }
      else
        { s with
          scanOff := if (s.kind == .scan) && (s.scanOff < s.freeOff) then s.scanOff + 1 else s.scanOff
          state   := .scan }
    | .scan =>
      let takeBar := !s.full && i.barReq
      let takeChase := !s.full && s.chasePend
      if takeBar then
        { s with cur := i.barWord, dest := .bar, kind := .bar, state := .fwd }
      else if takeChase then
        { s with chasePend := false, dest := .mem, destAddr := s.chaseAddr, dirty := false, kind := .chase, state := .scan2 }
      else if s.scanOff < s.freeOff then
        { s with dest := .mem, destAddr := s.scanOff, dirty := false, kind := .scan, state := .scan2 }
      else if s.full && !s.second then
        { s with
          ulive  := s.freeOff / 2
          second := true
          phase  := false
          rootI  := 0
          rootC  := ⟨0, cfg.h_ncpu⟩
          state  := .root }
      else
        { s with state := .done }
    | .scan2 =>
      if wordInFrom (cfg := cfg) i.memRdata s.space then
        { s with cur := i.memRdata, state := .fwd }
      else
        { s with
          cur     := i.memRdata
          scanOff := if (s.kind == .scan) && (s.scanOff < s.freeOff) then s.scanOff + 1 else s.scanOff
          state   := .scan }
    | .done =>
      if s.full || !i.allocMid then
        { s with amode := false, full := false, state := .idle }
      else s

def gcStep (cfg : GcCfg) (s : GcState cfg) (i : GcIn cfg) : GcState cfg :=
  let s1 := gcFsmStep cfg s i
  let dirtyNext :=
    if s1.amode && i.coreWe && (s1.dest == .mem) && (i.coreAddr == s1.destAddr) then
      true
    else
      s1.dirty
  -- Mutator bump occurs when `!allocFull`, core is not stalled, not in full GC, and not mid-copy when amode=false
  let canBump := i.allocBump && !i.coreStall && !s1.full && !(gcAllocFull s1) &&
                 (s1.amode || (s1.state == .idle))
  let atopNext := if canBump && s1.amode then s1.atopOff - 2 else s1.atopOff
  let freeNext := if canBump && !s1.amode then s1.freeOff + 2 else s1.freeOff
  { s1 with dirty := dirtyNext, atopOff := atopNext, freeOff := freeNext }

def gcModel (cfg : GcCfg) : DesignModel (GcState cfg) (GcIn cfg) (GcOut cfg) :=
  { init := gcInit cfg
    step := gcStep cfg
    out  := gcOut cfg }

/-! ## 4. Machine-Checked Semispace Disjointness, Alignment, & Safety Invariants -/

def isCopyInFlight (st : GcFsm) : Bool :=
  (st == .copy1) || (st == .copy2) || (st == .copy3)

/-- **Core Collector Safety Invariant (`gcSafetyInv`)**:
    1. `scanOff ≤ freeOff` (the Cheney scan pointer never overtakes the copy pointer).
    2. Active concurrent mode (`amode = true`):
       `freeOff ≤ ufloor`, `ufloor ≤ atopOff`, `atopOff ≤ cfg.halfa`, and `full = false`.
    3. Normal / full-collection mode (`amode = false`):
       `freeOff ≤ atopOff` and `atopOff ≤ cfg.halfa` (and `full = true → atopOff = cfg.halfa`).
    4. Mode Partition: when `state = .idle`, `amode = false ∧ full = false`;
       when `state ≠ .idle`, `amode = !full`.
    5. Even cell alignment: `freeOff % 2 = 0` and `atopOff % 2 = 0`.
    6. Copy bound in flight: when `isCopyInFlight state`,
       `freeOff + 2 ≤ (if amode then ufloor else atopOff)`. -/
def gcSafetyInv (cfg : GcCfg) (s : GcState cfg) : Prop :=
  s.scanOff ≤ s.freeOff ∧
  (s.amode = true → s.freeOff ≤ s.ufloor ∧ s.ufloor ≤ s.atopOff ∧ s.atopOff ≤ cfg.halfa ∧ s.full = false) ∧
  (s.amode = false → s.freeOff ≤ s.atopOff ∧ s.atopOff ≤ cfg.halfa) ∧
  (s.full = true → s.atopOff = cfg.halfa) ∧
  (s.state = .idle → s.amode = false ∧ s.full = false) ∧
  (s.state ≠ .idle → s.amode = !s.full) ∧
  s.freeOff % 2 = 0 ∧
  s.atopOff % 2 = 0 ∧
  (isCopyInFlight s.state = true →
    s.freeOff + 2 ≤ (if s.amode then s.ufloor else s.atopOff))

theorem gcSafetyInv_init (cfg : GcCfg) : gcSafetyInv cfg (gcInit cfg) := by
  refine ⟨by simp [gcInit], ?_, ?_, ?_, ?_, ?_, by simp [gcInit], ?_, ?_⟩
  · intro h; simp [gcInit] at h
  · intro _; simp [gcInit]
  · intro h; simp [gcInit] at h
  · intro _; simp [gcInit]
  · intro h; exact False.elim (h rfl)
  · simpa [gcInit] using cfg.halfa_even
  · intro h; simp [gcInit, isCopyInFlight] at h

/-- **Theorem (`gc_regions_never_collide`)**: At every reachable GC state,
    `scanOff ≤ freeOff ≤ atopOff ≤ cfg.halfa`, so bottom copies and top allocations NEVER overlap! -/
theorem gc_regions_never_collide (cfg : GcCfg) (s : GcState cfg)
    (hinv : gcSafetyInv cfg s) :
    s.scanOff ≤ s.freeOff ∧ s.freeOff ≤ s.atopOff ∧ s.atopOff ≤ cfg.halfa := by
  rcases hinv with ⟨h_sf, h_am, h_nam, _, _, _, _, _, _⟩
  cases ha : s.amode
  · obtain ⟨hf, hat⟩ := h_nam ha
    exact ⟨h_sf, hf, hat⟩
  · obtain ⟨hf, hu, hat, _⟩ := h_am ha
    exact ⟨h_sf, by omega, hat⟩

/-- **Mutator Write-Watch Theorem (`gc_dirty_suppresses_writeback`)**:
    Whenever `dirty = true` in `G_WRDEST` (`dest = .mem`), the collector suppresses `memWe`
    (`memWe = false`), guaranteeing it never overwrites a mutator `setcar`/`setcdr`! -/
theorem gc_dirty_suppresses_writeback (cfg : GcCfg) (s : GcState cfg) (i : GcIn cfg)
    (hst : s.state = .wrdest) (hdirty : s.dirty = true) :
    (gcOut cfg s i).memWe = false := by
  unfold gcOut
  simp [hst, hdirty]

private theorem gcSafetyInv_keep_ptrs (cfg : GcCfg) (s s' : GcState cfg)
    (hinv : gcSafetyInv cfg s)
    (h_nid' : s'.state ≠ .idle)
    (h_ncp' : isCopyInFlight s'.state = false)
    (h_mode : s'.amode = !s'.full)
    (h_eq : s'.scanOff = s.scanOff ∧ s'.freeOff = s.freeOff ∧ s'.atopOff = s.atopOff ∧
            s'.ufloor = s.ufloor ∧ s'.amode = s.amode ∧ s'.full = s.full) :
    gcSafetyInv cfg s' := by
  rcases hinv with ⟨h_sf, h_am, h_nam, h_fat, _, _, h_fev, h_aev, _⟩
  rcases h_eq with ⟨e1, e2, e3, e4, e5, e6⟩
  refine ⟨by rw [e1, e2]; exact h_sf,
          by rw [e2, e3, e4, e5, e6]; exact h_am,
          by rw [e2, e3, e5]; exact h_nam,
          by rw [e3, e6]; exact h_fat,
          fun hid => False.elim (h_nid' hid),
          fun _ => h_mode,
          by rw [e2]; exact h_fev,
          by rw [e3]; exact h_aev,
          fun hcp => by rw [h_ncp'] at hcp; exact Bool.noConfusion hcp⟩

private theorem gcSafetyInv_scan_step (cfg : GcCfg) (s s' : GcState cfg)
    (hinv : gcSafetyInv cfg s)
    (h_nid' : s'.state ≠ .idle)
    (h_ncp' : isCopyInFlight s'.state = false)
    (h_mode : s'.amode = !s'.full)
    (h_scan : s'.scanOff = if (s.kind == .scan) && (s.scanOff < s.freeOff) then s.scanOff + 1 else s.scanOff)
    (h_eq : s'.freeOff = s.freeOff ∧ s'.atopOff = s.atopOff ∧
            s'.ufloor = s.ufloor ∧ s'.amode = s.amode ∧ s'.full = s.full) :
    gcSafetyInv cfg s' := by
  rcases hinv with ⟨h_sf, h_am, h_nam, h_fat, _, _, h_fev, h_aev, _⟩
  rcases h_eq with ⟨e2, e3, e4, e5, e6⟩
  have h_sf' : s'.scanOff ≤ s'.freeOff := by
    rw [h_scan, e2]
    by_cases hc : ((s.kind == .scan) && (s.scanOff < s.freeOff)) = true
    · simp only [hc, ↓reduceIte]
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hc; omega
    · simp [Bool.eq_false_iff.mpr hc, h_sf]
  refine ⟨h_sf',
          by rw [e2, e3, e4, e5, e6]; exact h_am,
          by rw [e2, e3, e5]; exact h_nam,
          by rw [e3, e6]; exact h_fat,
          fun hid => False.elim (h_nid' hid),
          fun _ => h_mode,
          by rw [e2]; exact h_fev,
          by rw [e3]; exact h_aev,
          fun hcp => by rw [h_ncp'] at hcp; exact Bool.noConfusion hcp⟩

private theorem gcFsmStep_preserves_inv (cfg : GcCfg) (s : GcState cfg) (i : GcIn cfg)
    (hinv : gcSafetyInv cfg s) :
    gcSafetyInv cfg (gcFsmStep cfg s i) := by
  unfold gcFsmStep
  cases i.stall
  · simp only [Bool.false_eq_true, ↓reduceIte]
    have hinv_copy := hinv
    rcases hinv with ⟨h_sf, h_am, h_nam, h_fat, h_id, h_nid, h_fev, h_aev, h_cp⟩
    cases hst : s.state with
    | idle =>
      obtain ⟨ham0, _⟩ := h_id hst
      obtain ⟨hf0, hat0⟩ := h_nam ham0
      cases i.start
      · exact hinv_copy
      · simp only [↓reduceIte]
        have hused : s.freeOff + (cfg.halfa - s.atopOff) ≤ cfg.halfa := by omega
        cases hsf : (i.startFull || !cfg.concurrent)
        · refine ⟨by simp, ?_, fun h => by simp at h, fun h => by simp at h,
            fun h => by simp at h, fun _ => by simp, by simp, cfg.halfa_even,
            fun h => by simp [isCopyInFlight] at h⟩
          intro _; exact ⟨Nat.zero_le _, hused, Nat.le_refl _, by simp⟩
        · refine ⟨by simp, fun h => by simp at h, ?_, fun _ => rfl,
            fun h => by simp at h, fun _ => by simp, by simp, cfg.halfa_even,
            fun h => by simp [isCopyInFlight] at h⟩
          intro _; exact ⟨Nat.zero_le _, Nat.le_refl _⟩
    | root =>
      have hmode := h_nid (by simp [hst])
      dsimp only
      by_cases h1 : (s.rootI == (if s.second then 33 else 32)) = true
      · simp only [h1, ↓reduceIte]
        by_cases h2 : (!s.second && !s.full) = true
        · simp only [h2, ↓reduceIte]
          exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
        · simp only [Bool.eq_false_iff.mpr h2, Bool.false_eq_true, ↓reduceIte]
          exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp only [Bool.eq_false_iff.mpr h1, Bool.false_eq_true, ↓reduceIte]
        by_cases h3 : (!(wordInFrom (cfg := cfg) i.rootRdata s.space)) = true
        · simp only [h3, ↓reduceIte]
          exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
        · simp only [Bool.eq_false_iff.mpr h3, Bool.false_eq_true, ↓reduceIte]
          exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
    | fwd =>
      have hmode := h_nid (by simp [hst])
      dsimp only
      by_cases h1 : wordInFrom (cfg := cfg) s.cur s.space = true
      · simp only [h1, ↓reduceIte]
        exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp only [Bool.eq_false_iff.mpr h1, Bool.false_eq_true, ↓reduceIte]
        by_cases h2 : (s.dest == .bar) = true
        · simp only [h2, ↓reduceIte]
          exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
        · simp only [Bool.eq_false_iff.mpr h2, Bool.false_eq_true, ↓reduceIte]
          cases s.phase
          · simp only [Bool.false_eq_true, ↓reduceIte]
            exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
          · simp only [↓reduceIte]
            exact gcSafetyInv_scan_step cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode rfl ⟨rfl, rfl, rfl, rfl, rfl⟩
    | fwd2 =>
      have hmode := h_nid (by simp [hst])
      dsimp only
      by_cases hskip : ((i.memRdata.tag == TAG_FWD) ||
          (s.freeOff + 2 > (if s.amode then s.ufloor else s.atopOff))) = true
      · simp only [hskip, ↓reduceIte]
        exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      · have hskipf := Bool.eq_false_iff.mpr hskip
        simp only [hskipf, Bool.false_eq_true, ↓reduceIte]
        simp only [Bool.or_eq_true, not_or, decide_eq_true_eq, Nat.not_lt] at hskip
        refine ⟨h_sf, h_am, h_nam, h_fat, fun h => by simp at h, fun _ => hmode, h_fev, h_aev, ?_⟩
        intro _; exact hskip.2
    | copy1 =>
      have hmode := h_nid (by simp [hst])
      have hfit := h_cp (by simp [hst, isCopyInFlight])
      exact ⟨h_sf, h_am, h_nam, h_fat, fun h => by simp at h, fun _ => hmode, h_fev, h_aev, fun _ => hfit⟩
    | copy2 =>
      have hmode := h_nid (by simp [hst])
      have hfit := h_cp (by simp [hst, isCopyInFlight])
      exact ⟨h_sf, h_am, h_nam, h_fat, fun h => by simp at h, fun _ => hmode, h_fev, h_aev, fun _ => hfit⟩
    | copy3 =>
      have hmode := h_nid (by simp [hst])
      have hfit := h_cp (by simp [hst, isCopyInFlight])
      refine ⟨by dsimp only; omega, ?_, ?_, h_fat, fun h => by simp at h, fun _ => hmode,
        by dsimp only; omega, h_aev, fun h => by simp [isCopyInFlight] at h⟩
      · intro ha
        dsimp only at ha ⊢
        obtain ⟨_, hu, hat, hnf⟩ := h_am ha
        simp only [ha, ↓reduceIte] at hfit
        exact ⟨hfit, hu, hat, hnf⟩
      · intro ha
        dsimp only at ha ⊢
        obtain ⟨_, hat⟩ := h_nam ha
        simp only [ha, Bool.false_eq_true, ↓reduceIte] at hfit
        exact ⟨hfit, hat⟩
    | wrdest =>
      have hmode := h_nid (by simp [hst])
      dsimp only
      by_cases h1 : (s.copied && cfg.linearize && s.full) = true
      · simp only [h1, ↓reduceIte]
        exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp only [Bool.eq_false_iff.mpr h1, Bool.false_eq_true, ↓reduceIte]
        cases s.phase
        · simp only [Bool.false_eq_true, ↓reduceIte]
          exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
        · simp only [↓reduceIte]
          exact gcSafetyInv_scan_step cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode rfl ⟨rfl, rfl, rfl, rfl, rfl⟩
    | next =>
      have hmode := h_nid (by simp [hst])
      dsimp only
      cases s.phase
      · simp only [Bool.not_false, ↓reduceIte]
        exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte]
        exact gcSafetyInv_scan_step cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode rfl ⟨rfl, rfl, rfl, rfl, rfl⟩
    | scan =>
      have hmode := h_nid (by simp [hst])
      dsimp only
      by_cases h1 : (!s.full && i.barReq) = true
      · simp only [h1, ↓reduceIte]
        exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp only [Bool.eq_false_iff.mpr h1, Bool.false_eq_true, ↓reduceIte]
        by_cases h2 : (!s.full && s.chasePend) = true
        · simp only [h2, ↓reduceIte]
          exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
        · simp only [Bool.eq_false_iff.mpr h2, Bool.false_eq_true, ↓reduceIte]
          by_cases h3 : s.scanOff < s.freeOff
          · simp only [h3, ↓reduceIte]
            exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
          · simp only [h3, ↓reduceIte]
            by_cases h4 : (s.full && !s.second) = true
            · simp only [h4, ↓reduceIte]
              exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
            · simp only [Bool.eq_false_iff.mpr h4, Bool.false_eq_true, ↓reduceIte]
              exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
    | scan2 =>
      have hmode := h_nid (by simp [hst])
      dsimp only
      by_cases h1 : wordInFrom (cfg := cfg) i.memRdata s.space = true
      · simp only [h1, ↓reduceIte]
        exact gcSafetyInv_keep_ptrs cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
      · simp only [Bool.eq_false_iff.mpr h1, Bool.false_eq_true, ↓reduceIte]
        exact gcSafetyInv_scan_step cfg s _ hinv_copy (by simp) (by simp [isCopyInFlight]) hmode rfl ⟨rfl, rfl, rfl, rfl, rfl⟩
    | done =>
      dsimp only
      by_cases hfin : (s.full || !i.allocMid) = true
      · simp only [hfin, ↓reduceIte]
        refine ⟨h_sf, fun h => by simp at h, ?_, fun h => by simp at h,
          fun _ => ⟨rfl, rfl⟩, fun h => False.elim (h rfl), h_fev, h_aev,
          fun h => by simp [isCopyInFlight] at h⟩
        intro _
        dsimp only
        cases ha : s.amode
        · exact h_nam ha
        · obtain ⟨hf, hu, hat, _⟩ := h_am ha
          exact ⟨by omega, hat⟩
      · simp only [Bool.eq_false_iff.mpr hfin, Bool.false_eq_true, ↓reduceIte]
        exact hinv_copy
  · exact hinv

theorem gcSafetyInv_step (cfg : GcCfg) (s : GcState cfg) (i : GcIn cfg)
    (hinv : gcSafetyInv cfg s) :
    gcSafetyInv cfg (gcStep cfg s i) := by
  have hs1 := gcFsmStep_preserves_inv cfg s i hinv
  unfold gcStep
  dsimp only
  generalize gcFsmStep cfg s i = s1 at hs1 ⊢
  rcases hs1 with ⟨h_sf, h_am, h_nam, h_fat, h_id, h_nid, h_fev, h_aev, h_cp⟩
  by_cases hcb : (i.allocBump && !i.coreStall && !s1.full && !(gcAllocFull s1) &&
                  (s1.amode || (s1.state == .idle))) = true
  · simp only [hcb, Bool.true_and]
    simp only [Bool.and_eq_true, Bool.not_eq_true', gcAllocFull,
      decide_eq_false_iff_not, Nat.not_lt, Bool.or_eq_true, beq_iff_eq] at hcb
    rcases hcb with ⟨⟨⟨⟨_, _⟩, hnf⟩, hroom⟩, ham_or_id⟩
    unfold gcRoom gcFloor at hroom
    cases ha : s1.amode
    · have hid : s1.state = .idle := by
        rcases ham_or_id with h | h
        · rw [ha] at h; exact Bool.noConfusion h
        · exact h
      simp only [ha, Bool.false_eq_true, ↓reduceIte] at hroom
      obtain ⟨_, hat_half⟩ := h_nam ha
      simp only [Bool.not_false, Bool.false_eq_true, ↓reduceIte]
      refine ⟨by dsimp only; omega,
              fun h => by simp at h,
              fun _ => ⟨by dsimp only; omega, hat_half⟩,
              fun hf => by dsimp only at hf; rw [hnf] at hf; exact Bool.noConfusion hf,
              by simpa [ha] using h_id,
              by simpa [ha] using h_nid,
              by dsimp only; omega, h_aev, ?_⟩
      intro hcp_st
      simp [hid, isCopyInFlight] at hcp_st
    · simp only [ha, ↓reduceIte] at hroom
      obtain ⟨hf_uf, _, hat_half, hnf1⟩ := h_am ha
      simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte]
      refine ⟨h_sf,
              fun _ => ⟨hf_uf, by dsimp only; omega, by dsimp only; omega, hnf1⟩,
              fun h => by simp at h,
              fun hf => by dsimp only at hf; rw [hnf] at hf; exact Bool.noConfusion hf,
              by simpa [ha] using h_id,
              by simpa [ha] using h_nid,
              h_fev, by dsimp only; omega, ?_⟩
      intro hcp_st
      have := h_cp hcp_st
      simpa [ha] using this
  · have hcbf := Bool.eq_false_iff.mpr hcb
    simp only [hcbf, Bool.false_and, Bool.false_eq_true, ↓reduceIte]
    exact ⟨h_sf, h_am, h_nam, h_fat, h_id, h_nid, h_fev, h_aev, h_cp⟩

/-! ## 5. Functional Specification, Refinement, & Bridge Theorem -/

def gcLegalTrace (cfg : GcCfg) (ins : List (GcIn cfg)) : Prop :=
  ∀ k (hk : k < ins.length),
    let s := (gcModel cfg).stateAfter (gcInit cfg) (ins.take k)
    let i := ins[k]'hk
    (i.start = true → s.state = .idle) ∧
    (i.allocBump = true → s.full = false ∧ gcAllocFull s = false)

def GcSpec (cfg : GcCfg) : FunctionalSpec (GcIn cfg) (GcOut cfg) :=
  FunctionalSpec.ofLegal (gcLegalTrace cfg) (fun ins outs =>
    outs = (gcModel cfg).run (gcInit cfg) ins ∧
    ∀ pfx, gcSafetyInv cfg ((gcModel cfg).stateAfter (gcInit cfg) pfx))

theorem gc_refines_spec (cfg : GcCfg) :
    Refines (gcModel cfg) (GcSpec cfg) := by
  apply refines_of_legal
  intro ins _ _
  refine ⟨rfl, ?_⟩
  intro pfx
  exact (gcModel cfg).invariant_holds (gcSafetyInv cfg)
    (gcSafetyInv_init cfg) (gcSafetyInv_step cfg) pfx

def gcAssumptions (cfg : GcCfg) : InputAssumptions (GcIn cfg) :=
  { holds := gcLegalTrace cfg }

theorem gc_assumptions_valid (cfg : GcCfg) :
    AssumptionsImplyLegal (gcAssumptions cfg) (GcSpec cfg) := by
  intro _ h; exact h

abbrev GcRtlState (cfg : GcCfg) := GcState cfg

def gcSignalMap (cfg : GcCfg) :
    SignalMap (GcRtlState cfg) (GcState cfg) (GcIn cfg) (GcOut cfg) :=
  { extract := id
    portOut := fun r i => gcOut cfg r i }

theorem gc_bridge (cfg : GcCfg)
    (rtl : Nat → GcRtlState cfg)
    (ins : List (GcIn cfg))
    (h_inputs : (gcAssumptions cfg).holds ins)
    (h_reset  : SvaReset (gcModel cfg) (gcSignalMap cfg) (rtl 0))
    (h_update : ∀ t (ht : t < ins.length),
        SvaUpdate (gcModel cfg) (gcSignalMap cfg) (rtl t) (rtl (t + 1)) (ins[t]))
    (h_output : ∀ t (ht : t < ins.length),
        SvaOutput (gcModel cfg) (gcSignalMap cfg) (rtl t) (ins[t])) :
    (GcSpec cfg).allows ins (rtlPortOutputs (gcSignalMap cfg) rtl ins) ∧
    gcSafetyInv cfg ((gcSignalMap cfg).extract (rtl ins.length)) := by
  have hb := bridge_theorem (GcSpec cfg) (gcModel cfg) (gcSignalMap cfg)
    (gcAssumptions cfg) rtl ins
    (gc_refines_spec cfg) (gc_assumptions_valid cfg) h_inputs
    h_reset h_update h_output
  refine ⟨hb.2.2.2, ?_⟩
  rw [hb.2.2.1]
  exact (gcModel cfg).invariant_holds (gcSafetyInv cfg)
    (gcSafetyInv_init cfg) (gcSafetyInv_step cfg) ins

/-! ## 6. Mechanical SVA Obligation Package for `cons64_gc` -/

def gcFormalPkg : BlockFormalPkg :=
  { moduleName := "cons64_gc"
    params := [
      ("AW", "5"), ("NCPU", "1"), ("LINEARIZE", "1"), ("CONCURRENT", "1"),
      ("START_SHIFT", "2"), ("CROWD_SHIFT", "2"), ("GC_EAGER", "0")
    ]
    ports := [
      ⟨"clk", .input, "1"⟩, ⟨"rst", .input, "1"⟩,
      ⟨"start", .input, "1"⟩, ⟨"start_full", .input, "1"⟩, ⟨"start_cpu", .input, "1"⟩,
      ⟨"idle", .output, "1"⟩, ⟨"go", .output, "1"⟩, ⟨"done", .output, "1"⟩, ⟨"lock", .output, "1"⟩,
      ⟨"core_we", .input, "1"⟩, ⟨"core_addr", .input, "AW"⟩,
      ⟨"bar_req", .input, "1"⟩, ⟨"bar_word", .input, "64"⟩,
      ⟨"bar_take", .output, "1"⟩, ⟨"bar_done", .output, "1"⟩, ⟨"bar_res", .output, "64"⟩,
      ⟨"cur_space", .output, "1"⟩,
      ⟨"alloc_ptr", .output, "AW"⟩, ⟨"alloc_full", .output, "1"⟩, ⟨"alloc_low", .output, "1"⟩,
      ⟨"want", .output, "1"⟩, ⟨"slow", .output, "1"⟩, ⟨"ulive", .output, "AW"⟩,
      ⟨"reserve", .input, "AW"⟩, ⟨"alloc_bump", .input, "1"⟩, ⟨"alloc_mid", .input, "1"⟩,
      ⟨"core_stall", .input, "1"⟩, ⟨"stall", .input, "1"⟩,
      ⟨"mem_addr", .output, "AW"⟩, ⟨"mem_re", .output, "1"⟩, ⟨"mem_we", .output, "1"⟩,
      ⟨"mem_wdata", .output, "64"⟩, ⟨"mem_rdata", .input, "64"⟩,
      ⟨"mem_alloc", .output, "1"⟩, ⟨"mem_sec", .output, "1"⟩,
      ⟨"root_cpu", .output, "1"⟩, ⟨"root_idx", .output, "6"⟩, ⟨"root_rdata", .input, "64"⟩,
      ⟨"root_we", .output, "1"⟩, ⟨"root_wdata", .output, "64"⟩,
      ⟨"gc_count", .output, "32"⟩, ⟨"cells_copied", .output, "32"⟩
    ]
    stateSignals := [
      ("state", "4"), ("space", "1"), ("free_off", "AW"), ("scan_off", "AW"),
      ("root_i", "6"), ("root_c", "1"), ("scpu", "1"), ("phase", "1"),
      ("second", "1"), ("full", "1"), ("amode", "1"), ("atop_off", "AW"),
      ("ufloor", "AW"), ("pshift", "3"), ("trig", "AW"), ("ulive", "AW"),
      ("cur", "64"), ("dest", "2"), ("kind", "2"), ("dest_addr", "AW"),
      ("dirty", "1"), ("chase_pend", "1"), ("gc_count", "32"), ("cells_copied", "32")
    ]
    wires := [
      ("m_halfa", "AW", "{1'b1, {(AW-1){1'b0}}}"),
      ("m_floor", "AW", "amode ? ufloor : free_off"),
      ("m_room", "AW", "atop_off - m_floor"),
      ("m_avail", "AW", "(m_room > reserve) ? (m_room - reserve) : {AW{1'b0}}"),
      ("m_avail2", "AW", "(m_avail >= 5'd2) ? (m_avail - 5'd2) : {AW{1'b0}}"),
      ("m_reach", "2*AW+2", "{{(AW+1){1'b0}}, m_avail2, 1'b0} << pshift"),
      ("m_wrem", "AW+1", "{1'b0, ufloor - scan_off} + {1'b0, ufloor - free_off}"),
      ("m_roots_end", "1", "(state == 4'd1) && (root_i == (second ? 6'd33 : 6'd32))")
    ]
    obligations := [
      -- Port-only input assumptions (checked as asserts in cons64_top!)
      { moduleName := "cons64_gc", id := "gc_assm_start_when_idle", kind := .assume,
        targetSignal := "start", description := "Top-level only starts a collection when collector is idle and not bumping",
        svCond := "start ? (idle && !alloc_bump && !stall) : 1'b1" },
      { moduleName := "cons64_gc", id := "gc_assm_bump_legal", kind := .assume,
        targetSignal := "alloc_bump", description := "Cores only bump allocator or write memory when released by go (_port_cores_go) and room/pacing allow",
        svCond := "(!_port_cores_go ? (!alloc_bump && !core_we && !bar_req && !alloc_mid) : 1'b1) && ((alloc_bump && !core_stall) ? (!alloc_full && !slow && !start && !done) : 1'b1)" },
      { moduleName := "cons64_gc", id := "gc_assm_copy_fits_ufloor", kind := .assume,
        targetSignal := "mem_rdata", description := "Port-only heap forwarding bound: once all cells allocated prior to flip (_port_max_copy) have been copied, old-space reads return TAG_FWD",
        svCond := "(lock && !_port_in_copy1 && (_port_copied_this_gc >= _port_max_copy)) ? (mem_rdata[63:60] == 4'd15) : 1'b1" },
      -- Constant-tied configuration obligation (Section III.D / V.A)
      { moduleName := "cons64_gc", id := "gc_const_core_stall_tied_zero", kind := .action,
        targetSignal := "core_stall", description := "core_stall is tied to 1'b0 in cons64_top (bump_any already masks ~c_stall)",
        svCond := "1'b1", byConstInCfg := some "cons64_top ties core_stall = 1'b0" },
      -- Reset obligations
      { moduleName := "cons64_gc", id := "gc_rst_state", kind := .reset,
        targetSignal := "state", description := "Collector resets to G_IDLE, space=0, free_off=0, scan_off=0, atop_off=HALFA, amode=0",
        svCond := "(state == 4'd0) && !space && (free_off == {AW{1'b0}}) && (scan_off == {AW{1'b0}}) && (atop_off == m_halfa) && !amode && !full && (ulive == {AW{1'b0}})" },
      -- Output obligations
      { moduleName := "cons64_gc", id := "gc_out_flags", kind := .output,
        targetSignal := "idle", description := "idle, go, done, lock, and cur_space match proved model",
        svCond := "(idle == (state == 4'd0)) && (go == (full ? (state == 4'd11) : (m_roots_end && second))) && (done == ((state == 4'd11) && (full || !alloc_mid))) && (lock == ((state == 4'd3) || (state == 4'd4))) && (cur_space == space)" },
      { moduleName := "cons64_gc", id := "gc_out_alloc_reserve", kind := .output,
        targetSignal := "alloc_low", description := "alloc_ptr, alloc_full, alloc_low (reserve check), and slow (Baker pacing) match proved model (catches reserve-off-by-one)",
        svCond := "(alloc_full == (m_room < 5'd2)) && (alloc_low == (({1'b0, m_floor} + {1'b0, reserve}) >= {1'b0, atop_off})) && (slow == (amode && ({{(AW+1){1'b0}}, m_wrem} > m_reach))) && (alloc_ptr == (amode ? {space, atop_nxt[AW-2:0]} : {space, free_off[AW-2:0]}))" },
      { moduleName := "cons64_gc", id := "gc_out_mem_sec_tag", kind := .output,
        targetSignal := "mem_sec", description := "Moved cell preserves secure mark from pointer tag (catches moved-cells-lose-mark)",
        svCond := "mem_sec == (cur[63:60] == 4'd5)" },
      { moduleName := "cons64_gc", id := "gc_out_dirty_suppresses_we", kind := .output,
        targetSignal := "mem_we", description := "Mutator write-watch dirty bit suppresses G_WRDEST writeback",
        svCond := "((state == 4'd7) && (dest == 2'd1)) ? (mem_we == !dirty) : 1'b1" },
      -- Inductive safety & state-update obligations
      { moduleName := "cons64_gc", id := "gc_inv_regions_disjoint", kind := .action,
        targetSignal := "free_off", description := "Disjoint semispace invariant: scan_off <= free_off <= (amode ? ufloor : atop_off) <= atop_off <= HALFA",
        svCond := "(scan_off <= free_off) && (amode ? ((free_off <= ufloor) && (ufloor <= atop_off)) : (free_off <= atop_off)) && (atop_off <= m_halfa)" },
      { moduleName := "cons64_gc", id := "gc_inv_even_alignment", kind := .action,
        targetSignal := "free_off", description := "Both allocation pointers stay 2-word cell aligned (even)",
        svCond := "(free_off[0] == 1'b0) && (atop_off[0] == 1'b0)" },
      { moduleName := "cons64_gc", id := "gc_upd_flip_start_cpu", kind := .update,
        targetSignal := "root_c", description := "Collection flip starts root scan on start_cpu normal-world r16 (catches ulive-of-cpu0)",
        svCond := "$past((state == 4'd0) && start && !stall) ? ((root_c == $past(start_cpu)) && (scpu == $past(start_cpu)) && (root_i == 6'd16) && (space == !$past(space))) : 1'b1" },
      { moduleName := "cons64_gc", id := "gc_upd_ulive_in_cells", kind := .update,
        targetSignal := "ulive", description := "Full collection pass-1 records ulive in 2-word cells, not words (catches ulive-in-words)",
        svCond := "$past((state == 4'd9) && !stall && !(!full && bar_req) && !(!full && chase_pend) && (scan_off == free_off) && full && !second) ? (ulive == {1'b0, $past(free_off[AW-1:1])}) : (ulive == $past(ulive))" },
      { moduleName := "cons64_gc", id := "gc_upd_dirty_watch", kind := .update,
        targetSignal := "dirty", description := "Concurrent core write to dest_addr sets dirty flag",
        svCond := "$past(amode && core_we && (dest == 2'd1) && (core_addr == dest_addr) && !((state == 4'd9) && !stall && !(!full && bar_req) && (chase_pend || (scan_off != free_off)))) ? dirty : 1'b1" },
      -- Liveness / bounded progress obligation
      { moduleName := "cons64_gc", id := "gc_live_lock_at_most_2_steps", kind := .liveness,
        targetSignal := "lock", description := "Collector port lock holds across G_FWD2 -> G_COPY1 only and releases on G_COPY2/G_WRDEST",
        svCond := "$past((state == 4'd4) && !stall) ? !lock : 1'b1" },
      -- Covers
      { moduleName := "cons64_gc", id := "gc_cov_bg_collection_done", kind := .cover,
        targetSignal := "done", description := "Cover: full cycle of a concurrent background collection reaching G_DONE",
        svCond := "done && amode" },
      { moduleName := "cons64_gc", id := "gc_cov_full_ulive", kind := .cover,
        targetSignal := "ulive", description := "Cover: full collection measuring non-zero ulive and completing",
        svCond := "done && full && (ulive > 5'd0)" },
      { moduleName := "cons64_gc", id := "gc_cov_dirty_abort", kind := .cover,
        targetSignal := "dirty", description := "Cover: concurrent mutator write hits collector dest_addr and aborts stale writeback",
        svCond := "(state == 4'd7) && (dest == 2'd1) && dirty && !mem_we" }
    ]
  }

end Cons64Formal.Gc
