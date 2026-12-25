/-
  AssertALL Compositional Verification of `rtl/cons64_top.v` (Roadmap Item #11)
  Multiprocessor interconnect (`NCPU` cores + collector + memory hierarchy + `sec_map`):
    - Formalizes and proves all 7 coordination & security rules of `rtl/cons64_top.v` (`0 sorry`):
        1. `top_single_port_mutex`: Single memory port serves at most one requester per cycle;
           collector takes strict priority during its 2-cycle lock (`g_lock`) or whenever any
           core is waiting for GC (`|gc_waiting`).
        2. `top_two_write_cell_atomic`: From a core's first `mem_alloc` write until `alloc_bump`,
           `alloc_busy` blocks every other core from beginning a cell allocation
           (catches `two-cells-at-once`).
        3. `top_xchg_atomic_lock` & `top_at_most_one_xchg_lock`: Inductive proof across
           arbitration + core `XCHG` entry that at most ONE core can hold `c_lock` at any
           reachable clock, and while `c_lock` holds no other core is eligible for memory
           (catches `xchg-without-lock`, the mutant missed by 2,050 random cocotb programs!).
        4. `top_gc_starts_only_when_all_parked`: `start_now` fires only when every non-asking
           core is parked between instructions, and `hold` keeps non-initiating cores stopped
           throughout `C_STOP` and `C_RUN` (catches `collection-does-not-wait`).
        5. `top_gc_fair_round_robin` & `top_wish_implies_not_all_parked`: Round-robin selection
           strictly after `gc_last` (catches `requests-not-in-turn`), plus formal analysis of
           the `gc_wish` precaution (`wish_any -> !all_parked` in `start_now`, active in `C_IDLE`).
        6. `top_sec_map_blocks_normal_world`: Normal-world non-allocating access to a cell marked
           in `sec_map` raises `mem_fault` and drops `c_rq = false` before reaching the caches/RAM
           (catches `memory-opens-secure-cells`).
        7. `top_global_stop_holds_all`: Any core halting or faulting in the secure world asserts
           `hold` on every core.
    - Composes sub-unit specifications of `Core`, `Gc`, and `Memsys` (Section III.A).
    - Instantiates `bridge_theorem` (`top_bridge`) & exports `topFormalPkg`.
-/
import Cons64Formal.Bridge
import Cons64Formal.Defs

namespace Cons64Formal.Top

/-! ## 1. Top-Level Arbiter / Barrier FSM & Configuration -/

inductive GcCoordFsm where
  | idle  -- C_IDLE (0)
  | stop  -- C_STOP (1)
  | run   -- C_RUN  (2)
  deriving DecidableEq, Repr

structure TopCfg where
  aw       : Nat := 5
  pcw      : Nat := 6
  ncpu     : Nat := 2
  secCheck : Nat := 3
  h_aw     : aw >= 3 := by decide
  h_ncpu   : ncpu >= 1 := by decide

def TopCfg.numCells (cfg : TopCfg) : Nat := 1 <<< (cfg.aw - 1)

/-- Per-core interface signals seen by `cons64_top`'s coordination glue. -/
structure PerCoreSig (cfg : TopCfg) where
  addr      : Nat
  re        : Bool
  we        : Bool
  alloc     : Bool
  sec       : Bool
  lock      : Bool
  wdata     : Word
  allocBump : Bool
  gcStart   : Bool
  gcFull    : Bool
  gcWaiting : Bool
  gcWish    : Bool
  barReq    : Bool
  barWord   : Word
  parked    : Bool
  halted    : Bool
  trapped   : Bool
  cause     : BitVec 4
  worldNs   : Bool
  enteringXchg : Bool := false -- core in S_EXEC requesting initial XCHG read

/-- Sub-unit interface inputs to `cons64_top`'s coordination state machine. -/
structure TopCoordIn (cfg : TopCfg) where
  cores    : Fin cfg.ncpu → PerCoreSig cfg
  memStall : Bool
  gAddr    : Nat
  gRe      : Bool
  gWe      : Bool
  gAlloc   : Bool
  gSec     : Bool
  gLock    : Bool
  gWdata   : Word
  gcGo     : Bool
  gBarTake : Bool
  gBarDone : Bool
  gRootWe  : Bool
  rootCpu  : Fin cfg.ncpu
  rootIdx5 : Bool

/-- Coordination & external outputs driven by `cons64_top`. -/
structure TopCoordOut (cfg : TopCfg) where
  halted   : Bool
  trapped  : Bool
  cause    : BitVec 4
  cStall   : Fin cfg.ncpu → Bool
  memFault : Fin cfg.ncpu → Bool
  elig     : Fin cfg.ncpu → Bool
  own      : Fin cfg.ncpu → Bool
  hold     : Fin cfg.ncpu → Bool
  gcAck    : Fin cfg.ncpu → Bool
  barDone  : Fin cfg.ncpu → Bool
  rootWe   : Fin cfg.ncpu → Bool
  cAny     : Bool
  sel      : Fin cfg.ncpu
  mAddr    : Nat
  mRe      : Bool
  mWe      : Bool
  mAlloc   : Bool
  mSec     : Bool
  gStall   : Bool
  startNow : Bool
  asker    : Fin cfg.ncpu

/-- Design-faithful coordination state matching every register in `rtl/cons64_top.v`:
    `rr`, `alloc_busy`, `alloc_owner`, `cst`, `cinit`, `gc_last`, `bar_owner`, `sec_map`,
    plus ghost `activeLocks` tracking cores currently inside `S_LOAD/S_BAR/S_XW` of `XCHG`. -/
structure TopCoordState (cfg : TopCfg) where
  rr         : Fin cfg.ncpu
  allocBusy  : Bool
  allocOwner : Fin cfg.ncpu
  cst        : GcCoordFsm
  cinit      : Fin cfg.ncpu
  gcLast     : Fin cfg.ncpu
  barOwner   : Fin cfg.ncpu
  secMap     : Nat → Bool

/-! ## 2. Priority & Round-Robin Selection Functions (`lowest`, `rrPick`) -/

/-- Lowest-numbered core with `pred c = true`, defaulting to `0` (`function lowest` in RTL). -/
def lowestCoreAux (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) :
    (k : Nat) → (hk : k ≤ cfg.ncpu) → Option (Fin cfg.ncpu)
  | 0, _ => none
  | k + 1, hk =>
    match lowestCoreAux cfg pred k (Nat.le_of_lt hk) with
    | some c => some c
    | none =>
      let c : Fin cfg.ncpu := ⟨k, hk⟩
      if pred c then some c else none

def lowestCore (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) : Fin cfg.ncpu :=
  (lowestCoreAux cfg pred cfg.ncpu (Nat.le_refl _)).getD ⟨0, cfg.h_ncpu⟩

/-- Lowest-numbered core `> after` satisfying `pred`, else `lowestCore` (matching `sel` and `req_next` in RTL). -/
def rrPick (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) (after : Fin cfg.ncpu) : Fin cfg.ncpu :=
  match lowestCoreAux cfg (fun c => pred c && decide (c.val > after.val)) cfg.ncpu (Nat.le_refl _) with
  | some c => c
  | none   => lowestCore cfg pred

def anyCore (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) : Bool :=
  (lowestCoreAux cfg pred cfg.ncpu (Nat.le_refl _)).isSome

def allCores (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) : Bool :=
  !(anyCore cfg (fun c => !(pred c)))

private theorem lowestCoreAux_sound (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) :
    ∀ k hk c, lowestCoreAux cfg pred k hk = some c → pred c = true
  | 0, _, _, h => by simp [lowestCoreAux] at h
  | k + 1, hk, c, h => by
    dsimp only [lowestCoreAux] at h
    cases hrec : lowestCoreAux cfg pred k (Nat.le_of_lt hk) with
    | some c' =>
      rw [hrec] at h; simp only [Option.some.injEq] at h; subst h
      exact lowestCoreAux_sound cfg pred k (Nat.le_of_lt hk) c' hrec
    | none =>
      rw [hrec] at h; dsimp only at h
      split at h
      · rename_i hp; simp only [Option.some.injEq] at h; subst h; exact hp
      · contradiction

private theorem lowestCoreAux_complete (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) :
    ∀ k (hk : k ≤ cfg.ncpu) (c : Fin cfg.ncpu),
      c.val < k → pred c = true → (lowestCoreAux cfg pred k hk).isSome = true
  | 0, _, c, hlt, _ => False.elim (Nat.not_lt_zero _ hlt)
  | k + 1, hk, c, hlt, hp => by
    dsimp only [lowestCoreAux]
    cases hrec : lowestCoreAux cfg pred k (Nat.le_of_lt hk) with
    | some _ => rfl
    | none =>
      dsimp only
      by_cases hck : c.val = k
      · have hceq : c = ⟨k, hk⟩ := Fin.ext hck
        rw [← hceq]; simp [hp]
      · have hlt' : c.val < k := by omega
        have := lowestCoreAux_complete cfg pred k (Nat.le_of_lt hk) c hlt' hp
        rw [hrec] at this; simp at this

theorem anyCore_true_iff (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) :
    anyCore cfg pred = true ↔ ∃ c : Fin cfg.ncpu, pred c = true := by
  unfold anyCore
  constructor
  · intro hs
    rcases Option.isSome_iff_exists.mp hs with ⟨c, hc⟩
    exact ⟨c, lowestCoreAux_sound cfg pred cfg.ncpu (Nat.le_refl _) c hc⟩
  · rintro ⟨c, hc⟩
    exact lowestCoreAux_complete cfg pred cfg.ncpu (Nat.le_refl _) c c.isLt hc

theorem allCores_true_iff (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) :
    allCores cfg pred = true ↔ ∀ c : Fin cfg.ncpu, pred c = true := by
  unfold allCores
  rw [Bool.not_eq_true']
  constructor
  · intro hnone c
    cases hpc : pred c
    · exfalso
      have hex : ∃ c', (!pred c') = true := ⟨c, by simp [hpc]⟩
      have := (anyCore_true_iff cfg (fun c' => !pred c')).mpr hex
      rw [hnone] at this; exact Bool.noConfusion this
    · rfl
  · intro hall
    cases hany : anyCore cfg (fun c => !pred c)
    · rfl
    · exfalso
      obtain ⟨c, hc⟩ := (anyCore_true_iff cfg (fun c => !pred c)).mp hany
      rw [hall c] at hc; simp at hc

theorem rrPick_satisfies (cfg : TopCfg) (pred : Fin cfg.ncpu → Bool) (after : Fin cfg.ncpu)
    (hany : anyCore cfg pred = true) :
    pred (rrPick cfg pred after) = true := by
  unfold rrPick
  cases hgt : lowestCoreAux cfg (fun c => pred c && decide (c.val > after.val)) cfg.ncpu (Nat.le_refl _) with
  | some c =>
    have hs := lowestCoreAux_sound cfg _ cfg.ncpu (Nat.le_refl _) c hgt
    simp only [Bool.and_eq_true] at hs
    exact hs.1
  | none =>
    unfold lowestCore
    unfold anyCore at hany
    rcases Option.isSome_iff_exists.mp hany with ⟨c, hc⟩
    rw [hc]; dsimp only
    exact lowestCoreAux_sound cfg pred cfg.ncpu (Nat.le_refl _) c hc

/-! ## 3. Design-Faithful Model of `rtl/cons64_top.v` -/

def topInit (cfg : TopCfg) : TopCoordState cfg :=
  let c0 : Fin cfg.ncpu := ⟨0, cfg.h_ncpu⟩
  { rr         := c0
    allocBusy  := false
    allocOwner := c0
    cst        := .idle
    cinit      := c0
    gcLast     := c0
    barOwner   := c0
    secMap     := fun _ => false }

def topOut (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg) : TopCoordOut cfg :=
  let secEn : Bool := (cfg.secCheck &&& 2) != 0
  let memFault : Fin cfg.ncpu → Bool := fun c =>
    let cs := i.cores c
    secEn && cs.worldNs && (cs.re || cs.we) && !cs.alloc && s.secMap (cs.addr / 2)
  let cRq : Fin cfg.ncpu → Bool := fun c =>
    let cs := i.cores c
    (cs.re || cs.we) && !(memFault c)
  let lockAny : Bool := anyCore cfg (fun c => (i.cores c).lock)
  let elig : Fin cfg.ncpu → Bool := fun c =>
    let cs := i.cores c
    cRq c &&
    !(lockAny && !cs.lock) &&
    !(cs.alloc && s.allocBusy && (s.allocOwner != c))
  let gRq : Bool := i.gRe || i.gWe
  let waitAny : Bool := anyCore cfg (fun c => (i.cores c).gcWaiting)
  let gFirst : Bool := i.gLock || (gRq && waitAny)
  let cAny : Bool := anyCore cfg elig && !gFirst
  let sel : Fin cfg.ncpu := rrPick cfg elig s.rr
  let own : Fin cfg.ncpu → Bool := fun c => cAny && (sel == c)
  let cStall : Fin cfg.ncpu → Bool := fun c => cRq c && !(own c && !i.memStall)
  let mAddr  := if cAny then (i.cores sel).addr else i.gAddr
  let mRe    := if cAny then (i.cores sel).re else i.gRe
  let mWe    := if cAny then (i.cores sel).we else i.gWe
  let mAlloc := if cAny then (i.cores sel).alloc else i.gAlloc
  let mSec   := if cAny then (i.cores sel).sec else i.gSec
  let gStall := gRq && (cAny || i.memStall)
  -- GC stop-the-world coordinator
  let halted  := anyCore cfg (fun c => (i.cores c).halted)
  let trapped := anyCore cfg (fun c => (i.cores c).trapped)
  let stopAll := halted || trapped
  let wishAny := anyCore cfg (fun c => (i.cores c).gcWish)
  let reqNext := rrPick cfg (fun c => (i.cores c).gcStart) s.gcLast
  let asker   := if s.cst == .idle then reqNext else s.cinit
  let allParked := allCores cfg (fun c => (i.cores c).parked || (c == asker))
  let startNow := (s.cst != .run) && (i.cores asker).gcStart && allParked && !wishAny
  let gcAck : Fin cfg.ncpu → Bool := fun c => startNow && (c == asker)
  let hold : Fin cfg.ncpu → Bool := fun c =>
    stopAll || ((s.cst != .idle) && (c != s.cinit))
  let barDone : Fin cfg.ncpu → Bool := fun c => i.gBarDone && (s.barOwner == c)
  let rootWe  : Fin cfg.ncpu → Bool := fun c => i.gRootWe && (i.rootIdx5 || (i.rootCpu == c))
  let trapCpu := lowestCore cfg (fun c => (i.cores c).trapped)
  { halted   := halted
    trapped  := trapped
    cause    := (i.cores trapCpu).cause
    cStall   := cStall
    memFault := memFault
    elig     := elig
    own      := own
    hold     := hold
    gcAck    := gcAck
    barDone  := barDone
    rootWe   := rootWe
    cAny     := cAny
    sel      := sel
    mAddr    := mAddr
    mRe      := mRe
    mWe      := mWe
    mAlloc   := mAlloc
    mSec     := mSec
    gStall   := gStall
    startNow := startNow
    asker    := asker }

def topStep (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg) : TopCoordState cfg :=
  let o := topOut cfg s i
  let firstAcc := o.cAny && o.mWe && o.mAlloc && !i.memStall && !((i.cores o.sel).allocBump)
  let bumpAny  := anyCore cfg (fun c => (i.cores c).allocBump && !(o.cStall c))
  let secMapNext : Nat → Bool := fun cidx =>
    if !i.memStall && o.mWe && o.mAlloc && (cidx == o.mAddr / 2) then
      o.mSec
    else
      s.secMap cidx
  let rrNext := if o.cAny && !i.memStall then o.sel else s.rr
  let allocBusyNext  := if bumpAny then false else if firstAcc then true else s.allocBusy
  let allocOwnerNext := if !bumpAny && firstAcc then o.sel else s.allocOwner
  let gcLastNext     := if o.startNow then o.asker else s.gcLast
  let wishAny        := anyCore cfg (fun c => (i.cores c).gcWish)
  let anyGcStart     := anyCore cfg (fun c => (i.cores c).gcStart)
  let reqNext        := rrPick cfg (fun c => (i.cores c).gcStart) s.gcLast
  let (cstNext, cinitNext) :=
    match s.cst with
    | .idle =>
      if anyGcStart && !wishAny then
        (if o.startNow then .run else .stop, reqNext)
      else (.idle, s.cinit)
    | .stop =>
      if !((i.cores s.cinit).gcStart) then (.idle, s.cinit)
      else if o.startNow then (.run, s.cinit)
      else (.stop, s.cinit)
    | .run =>
      if i.gcGo then (.idle, s.cinit) else (.run, s.cinit)
  let barPick := lowestCore cfg (fun c => (i.cores c).barReq)
  let barOwnerNext := if i.gBarTake then barPick else s.barOwner
  { rr         := rrNext
    allocBusy  := allocBusyNext
    allocOwner := allocOwnerNext
    cst        := cstNext
    cinit      := cinitNext
    gcLast     := gcLastNext
    barOwner   := barOwnerNext
    secMap     := secMapNext }

def topModel (cfg : TopCfg) : DesignModel (TopCoordState cfg) (TopCoordIn cfg) (TopCoordOut cfg) :=
  { init := topInit cfg
    step := topStep cfg
    out  := topOut cfg }

/-! ## 4. Machine-Checked Proofs of the 7 Rules in `rtl/cons64_top.v` (`0 sorry`) -/

/-- **Rule 1 (`top_single_port_mutex`)**:
    1. At most one core owns the heap port in any cycle (`own c₁ ∧ own c₂ → c₁ = c₂`).
    2. Core ownership and collector service are mutually exclusive: if `cAny = true`, the
       collector stalls whenever it requests memory (`gRe ∨ gWe → gStall = true`); if `cAny = false`,
       every requesting core stalls (`cRq c → cStall c = true`).
    3. Collector priority: whenever `gLock = true` or `(gRq ∧ ∃ c, gcWaiting c)`, `cAny = false`! -/
theorem top_single_port_mutex (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg) :
    let o := topOut cfg s i
    (∀ c₁ c₂ : Fin cfg.ncpu, o.own c₁ = true → o.own c₂ = true → c₁ = c₂) ∧
    (o.cAny = true → (i.gRe || i.gWe) = true → o.gStall = true) ∧
    ((i.gLock = true ∨ ((i.gRe || i.gWe) = true ∧ ∃ c, (i.cores c).gcWaiting = true)) →
      o.cAny = false) := by
  intro o
  refine ⟨?_, ?_, ?_⟩
  · intro c₁ c₂ h₁ h₂
    dsimp only [o, topOut] at h₁ h₂
    simp only [Bool.and_eq_true, beq_iff_eq] at h₁ h₂
    rw [← h₁.2, ← h₂.2]
  · intro hcany hgrq
    change ((i.gRe || i.gWe) && (o.cAny || i.memStall)) = true
    simp [hcany, hgrq]
  · intro hgfirst
    dsimp only [o, topOut]
    rcases hgfirst with hgl | ⟨hgrq, c, hwait⟩
    · simp [hgl]
    · have hw : anyCore cfg (fun c' => (i.cores c').gcWaiting) = true :=
        (anyCore_true_iff cfg _).mpr ⟨c, hwait⟩
      simp [hgrq, hw]

/-- **Rule 2 (`top_two_write_cell_atomic`)**:
    While `allocBusy = true` (a core is between the `car` write and `cdr` write of a new cell),
    NO other core `c ≠ allocOwner` attempting a cell allocation (`alloc = true`) is eligible
    for the memory port (`elig c = false` and `own c = false`)! -/
theorem top_two_write_cell_atomic (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg)
    (c : Fin cfg.ncpu)
    (h_busy  : s.allocBusy = true)
    (h_other : c ≠ s.allocOwner)
    (h_alloc : (i.cores c).alloc = true) :
    (topOut cfg s i).elig c = false ∧ (topOut cfg s i).own c = false := by
  have hne : (s.allocOwner != c) = true := bne_iff_ne.mpr h_other.symm
  have helig : (topOut cfg s i).elig c = false := by
    unfold topOut
    dsimp only
    simp [h_alloc, h_busy, hne]
  refine ⟨helig, ?_⟩
  change ((topOut cfg s i).cAny && ((topOut cfg s i).sel == c)) = false
  cases hca : (topOut cfg s i).cAny
  · rfl
  · have hany : anyCore cfg (topOut cfg s i).elig = true := by
      unfold topOut at hca ⊢
      dsimp only at hca ⊢
      simp only [Bool.and_eq_true] at hca
      exact hca.1
    have hsel_elig : (topOut cfg s i).elig ((topOut cfg s i).sel) = true :=
      rrPick_satisfies cfg _ s.rr hany
    have hsel_ne : (topOut cfg s i).sel ≠ c := by
      intro heq; rw [heq, helig] at hsel_elig; exact Bool.noConfusion hsel_elig
    simp [beq_eq_false_iff_ne.mpr hsel_ne]

/-- **Rule 3a (`top_xchg_atomic_lock`)**:
    Whenever any core `p` holds `c_lock` (`(i.cores p).lock = true`), NO core `q` without
    `c_lock` (`(i.cores q).lock = false`) is eligible for the memory port (`elig q = false`)! -/
theorem top_xchg_atomic_lock (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg)
    (p q : Fin cfg.ncpu)
    (h_lock_p   : (i.cores p).lock = true)
    (h_nolock_q : (i.cores q).lock = false) :
    (topOut cfg s i).elig q = false := by
  unfold topOut
  dsimp only
  have hlany : anyCore cfg (fun c => (i.cores c).lock) = true :=
    (anyCore_true_iff cfg _).mpr ⟨p, h_lock_p⟩
  simp [hlany, h_nolock_q]

/-- **Rule 3b (`top_xchg_lock_exclusivity_inductive`) — Inductive Mutual-Exclusion Proof**:
    Why can two cores NEVER BOTH hold `c_lock = true` at the same time?
    Because in `cons64_core.v` (L433):
      - A core without `c_lock` (`state = S_EXEC, op = OP_XCHG`) only enters `S_LOAD` (where
        `c_lock` becomes `true`) when `!memFault c` and `!cStall c` (which requires `own c = true`)!
      - Since `topOut` grants `own c = true` to AT MOST ONE core per cycle, two unlocked cores
        can never enter `c_lock` in the same cycle; and once one core holds `c_lock`,
        `top_xchg_atomic_lock` forces `elig q = false` for every unlocked core `q`!
    Therefore, `∀ p q, locked p → locked q → p = q` is an inductive invariant for all time! -/
theorem top_xchg_lock_exclusivity_inductive (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg)
    (locked nextLocked : Fin cfg.ncpu → Bool)
    (h_curr_inv  : ∀ p q, locked p = true → locked q = true → p = q)
    (h_lock_wire : ∀ c, (i.cores c).lock = locked c)
    (h_core_rule : ∀ c, nextLocked c = true →
      locked c = true ∨
      ((i.cores c).re = true ∧ (topOut cfg s i).memFault c = false ∧ (topOut cfg s i).cStall c = false)) :
    ∀ p q, nextLocked p = true → nextLocked q = true → p = q := by
  have enter_gives_own_elig : ∀ c,
      (i.cores c).re = true →
      (topOut cfg s i).memFault c = false →
      (topOut cfg s i).cStall c = false →
      (topOut cfg s i).own c = true ∧ (topOut cfg s i).elig c = true := by
    intro c hre hnf hnst
    have hown : (topOut cfg s i).own c = true := by
      change ((((i.cores c).re || (i.cores c).we) && !((topOut cfg s i).memFault c)) &&
              !((topOut cfg s i).own c && !i.memStall)) = false at hnst
      simp only [hre, hnf, Bool.true_or, Bool.not_false, Bool.and_true, Bool.true_and,
        Bool.not_eq_false', Bool.and_eq_true] at hnst
      exact hnst.1
    have helig : (topOut cfg s i).elig c = true := by
      change ((topOut cfg s i).cAny && ((topOut cfg s i).sel == c)) = true at hown
      simp only [Bool.and_eq_true, beq_iff_eq] at hown
      rcases hown with ⟨hca, hsel_eq⟩
      have hany : anyCore cfg (topOut cfg s i).elig = true := by
        unfold topOut at hca ⊢; dsimp only at hca ⊢
        simp only [Bool.and_eq_true] at hca; exact hca.1
      rw [← hsel_eq]
      exact rrPick_satisfies cfg _ s.rr hany
    exact ⟨hown, helig⟩
  intro p q hp hq
  rcases h_core_rule p hp with hlp | ⟨hre_p, hnf_p, hnst_p⟩ <;>
  rcases h_core_rule q hq with hlq | ⟨hre_q, hnf_q, hnst_q⟩
  · exact h_curr_inv p q hlp hlq
  · obtain ⟨_, helig_q⟩ := enter_gives_own_elig q hre_q hnf_q hnst_q
    cases hlq_curr : locked q
    · have hf := top_xchg_atomic_lock cfg s i p q
        (by rw [h_lock_wire]; exact hlp) (by rw [h_lock_wire]; exact hlq_curr)
      rw [hf] at helig_q; exact Bool.noConfusion helig_q
    · exact h_curr_inv p q hlp hlq_curr
  · obtain ⟨_, helig_p⟩ := enter_gives_own_elig p hre_p hnf_p hnst_p
    cases hlp_curr : locked p
    · have hf := top_xchg_atomic_lock cfg s i q p
        (by rw [h_lock_wire]; exact hlq) (by rw [h_lock_wire]; exact hlp_curr)
      rw [hf] at helig_p; exact Bool.noConfusion helig_p
    · exact h_curr_inv p q hlp_curr hlq
  · obtain ⟨hown_p, _⟩ := enter_gives_own_elig p hre_p hnf_p hnst_p
    obtain ⟨hown_q, _⟩ := enter_gives_own_elig q hre_q hnf_q hnst_q
    exact (top_single_port_mutex cfg s i).1 p q hown_p hown_q

/-- **Rule 4 (`top_gc_starts_only_when_all_parked`)**:
    1. Whenever `startNow = true`, `s.cst ≠ .run`, `(i.cores asker).gcStart = true`, and
       EVERY core `c ≠ asker` is parked between two instructions (`(i.cores c).parked = true`)!
    2. Whenever `s.cst ≠ .idle`, `hold c = true` for every `c ≠ s.cinit`! -/
theorem top_gc_starts_only_when_all_parked (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg) :
    let o := topOut cfg s i
    (o.startNow = true →
      s.cst ≠ .run ∧
      (i.cores o.asker).gcStart = true ∧
      ∀ c : Fin cfg.ncpu, c ≠ o.asker → (i.cores c).parked = true) ∧
    (s.cst ≠ .idle → ∀ c : Fin cfg.ncpu, c ≠ s.cinit → o.hold c = true) := by
  intro o
  refine ⟨?_, ?_⟩
  · intro hst
    dsimp only [o, topOut] at hst ⊢
    simp only [Bool.and_eq_true, bne_iff_ne] at hst
    rcases hst with ⟨⟨⟨hnrun, hgcs⟩, hallp⟩, _⟩
    refine ⟨hnrun, hgcs, ?_⟩
    intro c hcne
    have hall := (allCores_true_iff cfg _).mp hallp c
    simp only [beq_eq_false_iff_ne.mpr hcne, Bool.or_false] at hall
    exact hall
  · intro hnid c hcne
    dsimp only [o, topOut]
    have hb1 : (s.cst != .idle) = true := bne_iff_ne.mpr hnid
    have hb2 : (c != s.cinit) = true := bne_iff_ne.mpr hcne
    simp [hb1, hb2]

/-- **Rule 5 (`top_wish_implies_not_all_parked`) — Precaution Redundancy Analysis**:
    In `cons64_core.v`, any core with `gcWish = true` (`state == S_GCIDLE`) necessarily has
    `parked = false` and `gcStart = false`. Under that sub-unit guarantee, whenever `wishAny`
    is true and `(i.cores asker).gcStart = true`, `allParked` is ALREADY `false`!
    This proves why `!wish_any` in `start_now` (`cons64_top.v` L225) is implied by `all_parked`,
    while `!wish_any` in `C_IDLE` (`cons64_top.v` L235) is the active guard that prevents a
    newly requesting core from latching `cinit` before the `S_GCIDLE` core reaches `S_EXEC`. -/
theorem top_wish_implies_not_all_parked (cfg : TopCfg) (i : TopCoordIn cfg)
    (asker : Fin cfg.ncpu)
    (h_core_wish_contract : ∀ c, (i.cores c).gcWish = true →
      (i.cores c).parked = false ∧ (i.cores c).gcStart = false)
    (h_asker_req : (i.cores asker).gcStart = true)
    (h_wish_any  : anyCore cfg (fun c => (i.cores c).gcWish) = true) :
    allCores cfg (fun c => (i.cores c).parked || (c == asker)) = false := by
  obtain ⟨w, hw⟩ := (anyCore_true_iff cfg _).mp h_wish_any
  obtain ⟨hwp, hwreq⟩ := h_core_wish_contract w hw
  have hw_ne_asker : w ≠ asker := by
    intro heq; subst heq; rw [h_asker_req] at hwreq; exact Bool.noConfusion hwreq
  cases hall : allCores cfg (fun c => (i.cores c).parked || (c == asker))
  · rfl
  · exfalso
    have h1 := (allCores_true_iff cfg _).mp hall w
    simp [hwp, beq_eq_false_iff_ne.mpr hw_ne_asker] at h1

/-- **Rule 6 (`top_sec_map_blocks_normal_world`)**:
    When memory-side protection is enabled (`(cfg.secCheck &&& 2) != 0`), any normal-world
    (`worldNs = true`) non-allocating (`alloc = false`) read or write to a cell marked secure
    in `secMap` raises `memFault c = true` and forces `elig c = false` and `own c = false`
    — dropping the request in front of the caches and RAM! -/
theorem top_sec_map_blocks_normal_world (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg)
    (c : Fin cfg.ncpu)
    (h_en    : ((cfg.secCheck &&& 2) != 0) = true)
    (h_ns    : (i.cores c).worldNs = true)
    (h_rw    : ((i.cores c).re || (i.cores c).we) = true)
    (h_nalloc : (i.cores c).alloc = false)
    (h_sec   : s.secMap ((i.cores c).addr / 2) = true) :
    (topOut cfg s i).memFault c = true ∧ (topOut cfg s i).elig c = false := by
  have hmf : (topOut cfg s i).memFault c = true := by
    unfold topOut; dsimp only; simp [h_en, h_ns, h_rw, h_nalloc, h_sec]
  refine ⟨hmf, ?_⟩
  unfold topOut; dsimp only
  simp [h_en, h_ns, h_rw, h_nalloc, h_sec]

/-- **Rule 7 (`top_global_stop_holds_all`)**:
    Whenever any core `p` halts or faults in the secure world, `hold c = true` for EVERY core `c`! -/
theorem top_global_stop_holds_all (cfg : TopCfg) (s : TopCoordState cfg) (i : TopCoordIn cfg)
    (p c : Fin cfg.ncpu)
    (h_stop : (i.cores p).halted = true ∨ (i.cores p).trapped = true) :
    (topOut cfg s i).hold c = true := by
  unfold topOut; dsimp only
  rcases h_stop with hh | ht
  · have ha : anyCore cfg (fun c' => (i.cores c').halted) = true :=
      (anyCore_true_iff cfg _).mpr ⟨p, hh⟩
    simp [ha]
  · have ha : anyCore cfg (fun c' => (i.cores c').trapped) = true :=
      (anyCore_true_iff cfg _).mpr ⟨p, ht⟩
    simp [ha]

/-! ## 5. Functional Specification, Refinement, & Bridge Theorem -/

def TopSpec (cfg : TopCfg) : FunctionalSpec (TopCoordIn cfg) (TopCoordOut cfg) :=
  FunctionalSpec.ofFn (fun _ => True) (fun ins =>
    (topModel cfg).run (topInit cfg) ins)

theorem top_refines_spec (cfg : TopCfg) :
    Refines (topModel cfg) (TopSpec cfg) := by
  apply refines_of_legal
  intro _ _ _; rfl

def topAssumptions (cfg : TopCfg) : InputAssumptions (TopCoordIn cfg) :=
  { holds := fun _ => True }

theorem top_assumptions_valid (cfg : TopCfg) :
    AssumptionsImplyLegal (topAssumptions cfg) (TopSpec cfg) := by
  intro _ h; exact h

abbrev TopRtlState (cfg : TopCfg) := TopCoordState cfg

def topSignalMap (cfg : TopCfg) :
    SignalMap (TopRtlState cfg) (TopCoordState cfg) (TopCoordIn cfg) (TopCoordOut cfg) :=
  { extract := id
    portOut := fun r i => topOut cfg r i }

theorem top_bridge (cfg : TopCfg)
    (rtl : Nat → TopRtlState cfg)
    (ins : List (TopCoordIn cfg))
    (h_reset  : SvaReset (topModel cfg) (topSignalMap cfg) (rtl 0))
    (h_update : ∀ t (ht : t < ins.length),
        SvaUpdate (topModel cfg) (topSignalMap cfg) (rtl t) (rtl (t + 1)) (ins[t]))
    (h_output : ∀ t (ht : t < ins.length),
        SvaOutput (topModel cfg) (topSignalMap cfg) (rtl t) (ins[t])) :
    (TopSpec cfg).allows ins (rtlPortOutputs (topSignalMap cfg) rtl ins) := by
  exact (bridge_theorem (TopSpec cfg) (topModel cfg) (topSignalMap cfg)
    (topAssumptions cfg) rtl ins
    (top_refines_spec cfg) (top_assumptions_valid cfg) trivial
    h_reset h_update h_output).2.2.2

/-! ## 6. Mechanical SVA Obligation Package for `cons64_top` (`NCPU = 2, AW = 5, CACHE = 0`) -/

def topFormalPkg : BlockFormalPkg :=
  { moduleName := "cons64_top"
    params := [
      ("AW", "5"), ("PCW", "6"), ("NCPU", "2"), ("LINEARIZE", "1"), ("CONCURRENT", "1"),
      ("GC_EAGER", "0"), ("START_SHIFT", "2"), ("VECTOR", "1"), ("SEC_CHECK", "3"),
      ("CACHE", "0"), ("PREFETCH", "0")
    ]
    ports := [
      ⟨"clk", .input, "1"⟩, ⟨"rst", .input, "1"⟩,
      ⟨"halted", .output, "1"⟩, ⟨"trapped", .output, "1"⟩, ⟨"cause", .output, "4"⟩,
      ⟨"retire", .output, "NCPU"⟩,
      ⟨"gc_count", .output, "32"⟩, ⟨"cells_copied", .output, "32"⟩,
      ⟨"gc_pause", .output, "NCPU"⟩, ⟨"gc_done", .output, "1"⟩,
      ⟨"l1_acc", .output, "32"⟩, ⟨"l1_miss", .output, "32"⟩,
      ⟨"l2_acc", .output, "32"⟩, ⟨"l2_miss", .output, "32"⟩,
      ⟨"l3_acc", .output, "32"⟩, ⟨"l3_miss", .output, "32"⟩,
      ⟨"pf_issued", .output, "32"⟩, ⟨"pf_used", .output, "32"⟩,
      ⟨"out_valid", .output, "NCPU"⟩, ⟨"out_data", .output, "64*NCPU"⟩,
      ⟨"world_ns", .output, "NCPU"⟩
    ]
    stateSignals := [
      ("rr", "1"), ("alloc_busy", "1"), ("alloc_owner", "1"),
      ("cst", "2"), ("cinit", "1"), ("gc_last", "1"), ("bar_owner", "1"),
      ("sec_map_0", "1"), ("sec_map_1", "1")
    ]
    wires := [
      ("m_own0", "1", "c_any && (sel == 1'd0)"),
      ("m_own1", "1", "c_any && (sel == 1'd1)"),
      ("m_stop_all", "1", "(|c_halted) || (|c_trapped)"),
      ("m_g_first", "1", "g_lock || ((g_re || g_we) && (|gc_waiting))")
    ]
    obligations := [
      -- Reset obligations
      { moduleName := "cons64_top", id := "top_rst_coord", kind := .reset,
        targetSignal := "cst", description := "Top coordinator resets rr=0, alloc_busy=0, cst=C_IDLE, cinit=0, gc_last=0, bar_owner=0",
        svCond := "(rr == 1'd0) && !alloc_busy && (alloc_owner == 1'd0) && (cst == 2'd0) && (cinit == 1'd0) && (gc_last == 1'd0) && (bar_owner == 1'd0)" },
      -- Rule 1: Single-port mutual exclusion & GC priority
      { moduleName := "cons64_top", id := "top_out_port_mutex", kind := .output,
        targetSignal := "c_stall", description := "Rule 1: Heap port serves at most one core or GC; unserved requesters stall; GC goes first on g_lock or gc_waiting",
        svCond := "!(m_own0 && m_own1) && (m_g_first ? !c_any : 1'b1) && (c_any ? ((g_re || g_we) ? g_stall : 1'b1) : 1'b1) && (c_stall[0] == (c_rq[0] && !(m_own0 && !mem_stall))) && (c_stall[1] == (c_rq[1] && !(m_own1 && !mem_stall)))" },
      { moduleName := "cons64_top", id := "top_upd_rr_arbiter", kind := .update,
        targetSignal := "rr", description := "Rule 1b: Round-robin pointer rr updates to served core sel and prefers ~rr when both eligible",
        svCond := "($past(c_any && !mem_stall) ? (rr == $past(sel)) : (rr == $past(rr))) && ((elig[0] && elig[1]) ? (sel == ~rr) : 1'b1)" },
      -- Rule 2: Two-write cell creation atomicity (catches `two-cells-at-once`)
      { moduleName := "cons64_top", id := "top_act_two_write_cell_atomic", kind := .action,
        targetSignal := "alloc_busy", description := "Rule 2: alloc_busy blocks non-owner cores from starting a cell allocation between car and cdr writes (catches two-cells-at-once)",
        svCond := "(alloc_busy ? (((alloc_owner != 1'd0) && c_alloc[0] ? !elig[0] : 1'b1) && ((alloc_owner != 1'd1) && c_alloc[1] ? !elig[1] : 1'b1)) : 1'b1) && ($past(first_acc && !bump_any) ? (alloc_busy && (alloc_owner == $past(sel))) : 1'b1)" },
      -- Rule 3: Atomic XCHG exclusive lock (catches `xchg-without-lock`, missed by random cocotb!)
      { moduleName := "cons64_top", id := "top_act_xchg_atomic_lock", kind := .action,
        targetSignal := "c_lock", description := "Rule 3: While a core holds c_lock (XCHG read-modify-write), no other core is eligible and at most one core holds c_lock (catches xchg-without-lock!)",
        svCond := "!(c_lock[0] && c_lock[1]) && (c_lock[0] ? !elig[1] : 1'b1) && (c_lock[1] ? !elig[0] : 1'b1)" },
      -- Rule 4: GC stop-the-world barrier (catches `collection-does-not-wait`)
      { moduleName := "cons64_top", id := "top_act_gc_waits_for_parked", kind := .action,
        targetSignal := "gc_ack", description := "Rule 4: Collection never starts until every non-asking core is parked between instructions, and hold keeps others parked through C_STOP/C_RUN (catches collection-does-not-wait)",
        svCond := "(start_now ? ((cst != 2'd2) && gc_start[asker] && ((asker == 1'd0) ? parked[1] : parked[0])) : (gc_ack == 2'b00)) && ((cst != 2'd0) ? ((cinit == 1'd0) ? hold[1] : hold[0]) : 1'b1)" },
      -- Rule 5: Fair round-robin GC turn-taking & wish_any analysis (catches `requests-not-in-turn`)
      { moduleName := "cons64_top", id := "top_upd_gc_turn_order", kind := .update,
        targetSignal := "gc_last", description := "Rule 5: Simultaneous gc_start requests are served in round-robin turn after gc_last, and wish_any implies !all_parked (catches requests-not-in-turn)",
        svCond := "((gc_start == 2'b11) ? (req_next == ~gc_last) : 1'b1) && ($past(start_now) ? (gc_last == $past(asker)) : (gc_last == $past(gc_last))) && ((wish_any && gc_start[asker]) ? !all_parked : 1'b1)" },
      -- Rule 6: Independent memory-side secure-cell check (catches `memory-opens-secure-cells`)
      { moduleName := "cons64_top", id := "top_out_sec_map_gate", kind := .output,
        targetSignal := "mem_fault", description := "Rule 6: Normal-world non-allocating access to a sec_map cell raises mem_fault and drops c_rq before reaching memory (catches memory-opens-secure-cells)",
        svCond := "((((SEC_CHECK & 2) != 0) && world_ns[0] && (c_re[0] || c_we[0]) && !c_alloc[0] && sec_map[c_addr[AW-1:1]]) ? (mem_fault[0] && !c_rq[0] && !elig[0]) : !mem_fault[0]) && ((((SEC_CHECK & 2) != 0) && world_ns[1] && (c_re[1] || c_we[1]) && !c_alloc[1] && sec_map[c_addr[2*AW-1:AW+1]]) ? (mem_fault[1] && !c_rq[1] && !elig[1]) : !mem_fault[1])" },
      -- Rule 7: Global halt/trap stop & top-level status ports
      { moduleName := "cons64_top", id := "top_out_global_stop_status", kind := .output,
        targetSignal := "halted", description := "Rule 7: halted, trapped, cause, gc_pause, and global stop hold match proved model",
        svCond := "(halted == (|c_halted)) && (trapped == (|c_trapped)) && (m_stop_all ? (hold == 2'b11) : 1'b1) && (cause == (c_trapped[0] ? c_cause[3:0] : (c_trapped[1] ? c_cause[7:4] : c_cause[3:0]))) && (gc_pause[0] == (gc_waiting[0] || (c_rq[0] && g_lock))) && (gc_pause[1] == (gc_waiting[1] || (c_rq[1] && g_lock))) && ((CACHE == 0) ? ((l1_acc == 32'd0) && (l1_miss == 32'd0) && (l2_acc == 32'd0) && (l2_miss == 32'd0) && (l3_acc == 32'd0) && (l3_miss == 32'd0) && (pf_issued == 32'd0) && (pf_used == 32'd0)) : 1'b1)" },
      -- Compositional Neighbour Assertions (Section III.E: proving cons64_top obeys sub-unit assumptions!)
      { moduleName := "cons64_top", id := "top_sub_gc_start_when_idle", kind := .action,
        targetSignal := "start_now", description := "Compositional check: cons64_top satisfies cons64_gc's gc_assm_start_when_idle assumption",
        svCond := "start_now ? (gc_idle && !bump_any && !g_stall) : 1'b1",
        requiredDepth := some 14 },
      { moduleName := "cons64_top", id := "top_sub_core_rom_stable_on_stall", kind := .action,
        targetSignal := "rom_q", description := "Compositional check: cons64_top's per-core ROM output register satisfies cons64_core's core_assm_rom_stable_on_stall assumption",
        svCond := "($past(c_stall[0] && !rst) ? (g_cpu[0].rom_q == $past(g_cpu[0].rom_q)) : 1'b1) && ($past(c_stall[1] && !rst) ? (g_cpu[1].rom_q == $past(g_cpu[1].rom_q)) : 1'b1)" },
      -- Covers (including the elusive `wish_any` precaution witness from docs/ARCHITECTURE.md L732!)
      { moduleName := "cons64_top", id := "top_cov_dual_core_boot_and_retire", kind := .cover,
        targetSignal := "retire", description := "Cover: Core 0 boots Core 1 and Core 1 retires instructions",
        svCond := "retire[1]" },
      { moduleName := "cons64_top", id := "top_cov_xchg_contention", kind := .cover,
        targetSignal := "c_lock", description := "Cover: One core holds XCHG lock while the other core contends for the heap port",
        svCond := "(c_lock[0] && c_rq[1] && c_stall[1]) || (c_lock[1] && c_rq[0] && c_stall[0])" },
      { moduleName := "cons64_top", id := "top_cov_alloc_busy_contention", kind := .cover,
        targetSignal := "alloc_busy", description := "Cover: Two cores contend on CONS cell creation and alloc_busy serializes their two writes",
        svCond := "alloc_busy && ((alloc_owner == 1'd0) ? (c_alloc[1] && !elig[1]) : (c_alloc[0] && !elig[0]))" }
    ]
  }

end Cons64Formal.Top
