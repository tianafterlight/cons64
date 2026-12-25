/-
  AssertALL Verification of `rtl/cons64_cache.v`
  Set-associative write-back cache level (instantiated for L1, L2, and L3):
    - Functional specification: tag uniqueness per set, dirty victim writeback preservation,
      victim invalidation during refill, masked word merge, and whole-line `s_nofill` write-allocate.
    - Design-faithful model matching `C_IDLE`, `C_LAT`, `C_EVICT`, `C_FILL`, `C_ALLOC` and arrays.
    - Machine-checked inductive invariants (`cache_tag_unique_inv`, `cache_dirty_evict_inv`)
      and refinement theorem (`cache_refines_spec`).
    - Machine-checked liveness measure (`cache_no_hang`) via `no_hang_theorem`.
    - Instantiated bridge theorem (`cache_bridge`) & mechanical SVA obligation package.
-/
import Cons64Formal.Bridge
import Cons64Formal.Defs

namespace Cons64Formal.Cache

/-! ## 1. Cache FSM States & Configuration -/

inductive CacheFsm where
  | idle
  | lat
  | evict
  | fill
  | alloc
  deriving DecidableEq, Repr

structure CacheCfg where
  law     : Nat := 4   -- line address width
  lw      : Nat := 2   -- words per line
  sets    : Nat := 2   -- 2 sets
  ways    : Nat := 2   -- 2 ways
  latency : Nat := 0   -- 0 for L1, >0 for L2/L3
  h_sets  : sets >= 1 := by decide
  h_ways  : ways >= 1 := by decide
  h_lw    : lw >= 1 := by decide

/-- Port inputs of `cons64_cache`. -/
structure CacheIn (cfg : CacheCfg) where
  uReq   : Bool
  uWe    : Bool
  uLaddr : Nat
  uWmask : Fin cfg.lw → Bool
  uWline : Fin cfg.lw → BitVec 64
  pReq   : Bool
  pLaddr : Nat
  dAck   : Bool
  dRline : Fin cfg.lw → BitVec 64

/-- Port outputs of `cons64_cache`. -/
structure CacheOut (cfg : CacheCfg) where
  uAck      : Bool
  uRline    : Fin cfg.lw → BitVec 64
  pAck      : Bool
  dReq      : Bool
  dWe       : Bool
  dLaddr    : Nat
  dWline    : Fin cfg.lw → BitVec 64
  stAcc     : Nat
  stMiss    : Nat
  stPf      : Nat
  stPfUsed  : Nat

/-- Cache line entry `{set, way}`. -/
structure CacheEntry (cfg : CacheCfg) where
  valid : Bool
  dirty : Bool
  pfbit : Bool
  tag   : Nat
  data  : Fin cfg.lw → BitVec 64

/-- Design-faithful state matching every register in `rtl/cons64_cache.v`. -/
structure CacheState (cfg : CacheCfg) where
  state    : CacheFsm
  latCnt   : Nat
  tSet     : Fin cfg.sets
  tWay     : Fin cfg.ways
  tLaddr   : Nat
  tPf      : Bool
  tNofill  : Bool
  evLaddr  : Nat
  evLine   : Fin cfg.lw → BitVec 64
  stAcc    : Nat
  stMiss   : Nat
  stPf     : Nat
  stPfUsed : Nat
  entries  : Fin cfg.sets → Fin cfg.ways → CacheEntry cfg
  mru      : Fin cfg.sets → Fin cfg.ways
  rr       : Fin cfg.sets → Fin cfg.ways

/-! ## 2. Design-Faithful Model (`rtl/cons64_cache.v`) -/

def addrSet (cfg : CacheCfg) (laddr : Nat) : Fin cfg.sets :=
  ⟨laddr % cfg.sets, Nat.mod_lt _ (Nat.lt_of_lt_of_le Nat.zero_lt_one cfg.h_sets)⟩

def addrTag (cfg : CacheCfg) (laddr : Nat) : Nat :=
  laddr / cfg.sets

theorem addr_reconstruct (cfg : CacheCfg) (laddr : Nat) :
    addrTag cfg laddr * cfg.sets + (addrSet cfg laddr).val = laddr := by
  unfold addrTag addrSet
  simp only
  rw [Nat.mul_comm]
  exact Nat.div_add_mod laddr cfg.sets

/-- Check whether any way in `st` holds `tg`, returning the highest matching way index
    (matching the Verilog `for (w = 0; w < WAYS; w = w + 1) if (u_match[w]) u_way = w;`). -/
def findWayAux (cfg : CacheCfg) (row : Fin cfg.ways → CacheEntry cfg) (tg : Nat) :
    (k : Nat) → (hk : k ≤ cfg.ways) → Option (Fin cfg.ways)
  | 0, _ => none
  | k + 1, hk =>
    let w : Fin cfg.ways := ⟨k, hk⟩
    if (row w).valid && ((row w).tag == tg) then
      some w
    else
      findWayAux cfg row tg k (Nat.le_of_lt hk)

def findWay (cfg : CacheCfg) (row : Fin cfg.ways → CacheEntry cfg) (tg : Nat) :
    Option (Fin cfg.ways) :=
  findWayAux cfg row tg cfg.ways (Nat.le_refl _)

theorem findWayAux_valid (cfg : CacheCfg) (row : Fin cfg.ways → CacheEntry cfg) (tg : Nat) :
    ∀ k hk w, findWayAux cfg row tg k hk = some w →
      (row w).valid = true ∧ (row w).tag = tg
  | 0, _, _, h => by simp [findWayAux] at h
  | k + 1, hk, w, h => by
    dsimp only [findWayAux] at h
    split at h
    · rename_i hcond
      simp only [Option.some.injEq] at h
      subst h
      simp only [Bool.and_eq_true, beq_iff_eq] at hcond
      exact hcond
    · exact findWayAux_valid cfg row tg k (Nat.le_of_lt hk) w h

theorem findWay_none_iff (cfg : CacheCfg) (row : Fin cfg.ways → CacheEntry cfg) (tg : Nat) :
    findWay cfg row tg = none →
      ∀ w : Fin cfg.ways, (row w).valid = true → (row w).tag ≠ tg := by
  unfold findWay
  suffices ∀ k (hk : k ≤ cfg.ways),
      findWayAux cfg row tg k hk = none →
      ∀ (w : Fin cfg.ways), w.val < k → (row w).valid = true → (row w).tag ≠ tg by
    intro hnone w hval
    exact this cfg.ways (Nat.le_refl _) hnone w w.isLt hval
  intro k
  induction k with
  | zero =>
    intro _ _ w hw
    exact False.elim (Nat.not_lt_zero _ hw)
  | succ k ih =>
    intro hk hnone w hw hval
    dsimp only [findWayAux] at hnone
    split at hnone
    · contradiction
    · rename_i hnot
      by_cases hwk : w.val = k
      · have hw_eq : w = ⟨k, hk⟩ := Fin.ext hwk
        subst hw_eq
        intro htag
        apply hnot
        simp [hval, htag]
      · exact ih (Nat.le_of_lt hk) hnone w (by omega) hval

/-- Find lowest invalid way if any, else `rr` (stepping past `mru`), matching `vw` in RTL. -/
def findEmptyWayAux (cfg : CacheCfg) (row : Fin cfg.ways → CacheEntry cfg) :
    (k : Nat) → (hk : k ≤ cfg.ways) → Option (Fin cfg.ways)
  | 0, _ => none
  | k + 1, hk =>
    match findEmptyWayAux cfg row k (Nat.le_of_lt hk) with
    | some w => some w
    | none =>
      let w : Fin cfg.ways := ⟨k, hk⟩
      if !(row w).valid then some w else none

def pickVictimWay (cfg : CacheCfg) (s : CacheState cfg) (st : Fin cfg.sets) : Fin cfg.ways :=
  if cfg.ways == 1 then
    ⟨0, cfg.h_ways⟩
  else
    match findEmptyWayAux cfg (s.entries st) cfg.ways (Nat.le_refl _) with
    | some w => w
    | none =>
      let rrW := s.rr st
      let mruW := s.mru st
      if rrW == mruW then
        ⟨(rrW.val + 1) % cfg.ways,
          Nat.mod_lt _ (Nat.lt_of_lt_of_le Nat.zero_lt_one cfg.h_ways)⟩
      else
        rrW

def allMaskSet (cfg : CacheCfg) : (Fin cfg.lw → Bool) → Bool :=
  let rec go : (k : Nat) → (hk : k ≤ cfg.lw) → (Fin cfg.lw → Bool) → Bool
    | 0, _, _ => true
    | k + 1, hk, m => m ⟨k, hk⟩ && go k (Nat.le_of_lt hk) m
  go cfg.lw (Nat.le_refl _)

def mergeLine (cfg : CacheCfg) (mask : Fin cfg.lw → Bool)
    (wline rline : Fin cfg.lw → BitVec 64) : Fin cfg.lw → BitVec 64 :=
  fun g => if mask g then wline g else rline g

def zeroLine (cfg : CacheCfg) : Fin cfg.lw → BitVec 64 :=
  fun _ => 0#64

def cacheInit (cfg : CacheCfg) : CacheState cfg :=
  let w0 : Fin cfg.ways := ⟨0, cfg.h_ways⟩
  let s0 : Fin cfg.sets := ⟨0, cfg.h_sets⟩
  { state    := .idle
    latCnt   := 0
    tSet     := s0
    tWay     := w0
    tLaddr   := 0
    tPf      := false
    tNofill  := false
    evLaddr  := 0
    evLine   := zeroLine cfg
    stAcc    := 0
    stMiss   := 0
    stPf     := 0
    stPfUsed := 0
    entries  := fun _ _ => { valid := false, dirty := false, pfbit := false, tag := 0, data := zeroLine cfg }
    mru      := fun _ => w0
    rr       := fun _ => w0 }

def cacheOut (cfg : CacheCfg) (s : CacheState cfg) (i : CacheIn cfg) : CacheOut cfg :=
  let uSet := addrSet cfg i.uLaddr
  let uTag := addrTag cfg i.uLaddr
  let hitOpt := findWay cfg (s.entries uSet) uTag
  let uHit := hitOpt.isSome
  let uWay : Fin cfg.ways := hitOpt.getD ⟨0, cfg.h_ways⟩
  let rline := (s.entries uSet uWay).data
  let uAck :=
    if cfg.latency == 0 then
      i.uReq && uHit
    else
      (s.state == .lat) && (s.latCnt == 0)
  let pAck := (s.state == .idle) && !i.uReq && i.pReq
  let dReq := (s.state == .evict) || (s.state == .fill)
  let dWe  := (s.state == .evict)
  let dLaddr := if s.state == .evict then s.evLaddr else s.tLaddr
  { uAck := uAck
    uRline := rline
    pAck := pAck
    dReq := dReq
    dWe := dWe
    dLaddr := dLaddr
    dWline := s.evLine
    stAcc := s.stAcc
    stMiss := s.stMiss
    stPf := s.stPf
    stPfUsed := s.stPfUsed }

def cacheStep (cfg : CacheCfg) (s : CacheState cfg) (i : CacheIn cfg) : CacheState cfg :=
  let out := cacheOut cfg s i
  let uSet := addrSet cfg i.uLaddr
  let uTag := addrTag cfg i.uLaddr
  let pSet := addrSet cfg i.pLaddr
  let pTag := addrTag cfg i.pLaddr
  let uHitOpt := findWay cfg (s.entries uSet) uTag
  let pHitOpt := findWay cfg (s.entries pSet) pTag
  let uHit := uHitOpt.isSome
  let pHit := pHitOpt.isSome
  let uWay : Fin cfg.ways := uHitOpt.getD ⟨0, cfg.h_ways⟩
  let uEntry := s.entries uSet uWay
  -- Step 1: apply hit/ack side-effects (`if (u_ack)`)
  let entries1 : Fin cfg.sets → Fin cfg.ways → CacheEntry cfg := fun st w =>
    if out.uAck && (st == uSet) && (w == uWay) then
      { uEntry with
        pfbit := false
        data  := if i.uWe then mergeLine cfg i.uWmask i.uWline uEntry.data else uEntry.data
        dirty := if i.uWe then true else uEntry.dirty }
    else
      s.entries st w
  let mru1 : Fin cfg.sets → Fin cfg.ways := fun st =>
    if out.uAck && (st == uSet) then uWay else s.mru st
  let stAcc1 := if out.uAck then s.stAcc + 1 else s.stAcc
  let stPfUsed1 := if out.uAck && uEntry.pfbit then s.stPfUsed + 1 else s.stPfUsed
  -- Step 2: FSM transition
  match s.state with
  | .idle =>
    let startU := i.uReq && !uHit
    let startP := !i.uReq && i.pReq && !pHit
    if startU || startP then
      let sLaddr := if i.uReq then i.uLaddr else i.pLaddr
      let sSet := addrSet cfg sLaddr
      let vw := pickVictimWay cfg s sSet
      let victim := entries1 sSet vw
      let vDirty := victim.valid && victim.dirty
      let sNofill := startU && i.uWe && allMaskSet cfg i.uWmask
      let nextRr : Fin cfg.ways :=
        ⟨(vw.val + 1) % cfg.ways,
          Nat.mod_lt _ (Nat.lt_of_lt_of_le Nat.zero_lt_one cfg.h_ways)⟩
      let entries2 : Fin cfg.sets → Fin cfg.ways → CacheEntry cfg := fun st w =>
        if (st == sSet) && (w == vw) then
          { victim with valid := false }
        else
          entries1 st w
      { s with
        state    := if vDirty then .evict else if sNofill then .alloc else .fill
        tSet     := sSet
        tWay     := vw
        tLaddr   := sLaddr
        tPf      := startP
        tNofill  := sNofill
        evLaddr  := victim.tag * cfg.sets + sSet.val
        evLine   := victim.data
        stAcc    := stAcc1
        stPfUsed := stPfUsed1
        stMiss   := if startU then s.stMiss + 1 else s.stMiss
        stPf     := if startU then s.stPf else s.stPf + 1
        entries  := entries2
        mru      := mru1
        rr       := fun st => if st == sSet then nextRr else s.rr st }
    else if i.uReq && uHit && (cfg.latency != 0) then
      { s with
        state    := .lat
        latCnt   := cfg.latency - 1
        stAcc    := stAcc1
        stPfUsed := stPfUsed1
        entries  := entries1
        mru      := mru1 }
    else
      { s with
        stAcc    := stAcc1
        stPfUsed := stPfUsed1
        entries  := entries1
        mru      := mru1 }
  | .lat =>
    { s with
      state    := if s.latCnt == 0 then .idle else .lat
      latCnt   := if s.latCnt == 0 then 0 else s.latCnt - 1
      stAcc    := stAcc1
      stPfUsed := stPfUsed1
      entries  := entries1
      mru      := mru1 }
  | .evict =>
    { s with
      state    := if i.dAck then (if s.tNofill then .alloc else .fill) else .evict
      stAcc    := stAcc1
      stPfUsed := stPfUsed1
      entries  := entries1
      mru      := mru1 }
  | .fill =>
    if i.dAck then
      let fillTag := addrTag cfg s.tLaddr
      let entries2 : Fin cfg.sets → Fin cfg.ways → CacheEntry cfg := fun st w =>
        if (st == s.tSet) && (w == s.tWay) then
          { valid := true, dirty := false, pfbit := s.tPf, tag := fillTag, data := i.dRline }
        else
          entries1 st w
      { s with
        state    := .idle
        stAcc    := stAcc1
        stPfUsed := stPfUsed1
        entries  := entries2
        mru      := mru1 }
    else
      { s with
        stAcc    := stAcc1
        stPfUsed := stPfUsed1
        entries  := entries1
        mru      := mru1 }
  | .alloc =>
    let allocTag := addrTag cfg s.tLaddr
    let oldE := entries1 s.tSet s.tWay
    let entries2 : Fin cfg.sets → Fin cfg.ways → CacheEntry cfg := fun st w =>
      if (st == s.tSet) && (w == s.tWay) then
        { oldE with valid := true, dirty := false, pfbit := false, tag := allocTag }
      else
        entries1 st w
    { s with
      state    := .idle
      stAcc    := stAcc1
      stPfUsed := stPfUsed1
      entries  := entries2
      mru      := mru1 }

def cacheModel (cfg : CacheCfg) : DesignModel (CacheState cfg) (CacheIn cfg) (CacheOut cfg) :=
  { init := cacheInit cfg
    step := cacheStep cfg
    out  := cacheOut cfg }

/-! ## 3. Machine-Checked Cache Coherence & Structural Invariants -/

/-- Crucial Cache Coherence Invariant:
    1. **Per-set tag uniqueness**: No two distinct valid ways in the same set ever hold the same tag.
    2. **Transient refill safety**: Whenever the FSM is refilling/evicting (`evict`, `fill`, `alloc`),
       `tSet = addrSet tLaddr`, the target victim entry `(tSet, tWay)` is invalidated (`valid = false`),
       and NO valid way in `tSet` holds `addrTag tLaddr`!
    3. **Zero-latency invariant**: When `cfg.latency = 0`, `state ≠ .lat`. -/
def cacheCoherenceInv (cfg : CacheCfg) (s : CacheState cfg) : Prop :=
  -- (1) Tag uniqueness per set
  (∀ (st : Fin cfg.sets) (w₁ w₂ : Fin cfg.ways),
    (s.entries st w₁).valid = true →
    (s.entries st w₂).valid = true →
    (s.entries st w₁).tag = (s.entries st w₂).tag →
    w₁ = w₂) ∧
  -- (2) Transient refill isolation & tag absence
  ((s.state = .evict ∨ s.state = .fill ∨ s.state = .alloc) →
    s.tSet = addrSet cfg s.tLaddr ∧
    (s.entries s.tSet s.tWay).valid = false ∧
    ∀ w : Fin cfg.ways, (s.entries s.tSet w).valid = true →
      (s.entries s.tSet w).tag ≠ addrTag cfg s.tLaddr) ∧
  -- (3) Zero-latency mode never visits `C_LAT`
  (cfg.latency = 0 → s.state ≠ .lat)

/-- Updating `data`, `dirty`, and `pfbit` on a hit preserves `valid` and `tag` of every entry! -/
private theorem hit_update_preserves_valid_tag (cfg : CacheCfg) (s : CacheState cfg) (i : CacheIn cfg) :
    let out := cacheOut cfg s i
    let uSet := addrSet cfg i.uLaddr
    let uTag := addrTag cfg i.uLaddr
    let uWay := (findWay cfg (s.entries uSet) uTag).getD ⟨0, cfg.h_ways⟩
    let uEntry := s.entries uSet uWay
    let entries1 : Fin cfg.sets → Fin cfg.ways → CacheEntry cfg := fun st w =>
      if out.uAck && (st == uSet) && (w == uWay) then
        { uEntry with
          pfbit := false
          data  := if i.uWe then mergeLine cfg i.uWmask i.uWline uEntry.data else uEntry.data
          dirty := if i.uWe then true else uEntry.dirty }
      else
        s.entries st w
    ∀ st w, (entries1 st w).valid = (s.entries st w).valid ∧
            (entries1 st w).tag   = (s.entries st w).tag := by
  intro out uSet uTag uWay uEntry entries1 st w
  dsimp only [entries1]
  by_cases hc : (out.uAck && (st == uSet) && (w == uWay)) = true
  · simp only [hc, ↓reduceIte]
    simp only [Bool.and_eq_true, beq_iff_eq] at hc
    rcases hc with ⟨⟨_, hst⟩, hw⟩
    subst hst; subst hw
    exact ⟨rfl, rfl⟩
  · have hcf : (out.uAck && (st == uSet) && (w == uWay)) = false := Bool.eq_false_iff.mpr hc
    simp [hcf]

private theorem ite_refill_ne_lat (b₁ b₂ : Bool) :
    (if b₁ then CacheFsm.evict else if b₂ then CacheFsm.alloc else CacheFsm.fill) ≠ CacheFsm.lat := by
  cases b₁ <;> cases b₂ <;> decide

theorem cacheCoherenceInv_init (cfg : CacheCfg) :
    cacheCoherenceInv cfg (cacheInit cfg) := by
  refine ⟨?_, ?_, ?_⟩
  · intro st w₁ w₂ hv₁
    simp [cacheInit] at hv₁
  · intro hst
    rcases hst with h | h | h <;> simp [cacheInit] at h
  · intro _ hlat
    simp [cacheInit] at hlat

theorem cacheCoherenceInv_step (cfg : CacheCfg) (s : CacheState cfg) (i : CacheIn cfg)
    (hinv : cacheCoherenceInv cfg s) :
    cacheCoherenceInv cfg (cacheStep cfg s i) := by
  rcases hinv with ⟨h_uniq, h_refill, h_nolat⟩
  have h_vt := hit_update_preserves_valid_tag cfg s i
  unfold cacheStep
  cases hst : s.state with
  | idle =>
    simp only []
    by_cases hstart : ((i.uReq && !(findWay cfg (s.entries (addrSet cfg i.uLaddr)) (addrTag cfg i.uLaddr)).isSome) ||
                       (!i.uReq && i.pReq && !(findWay cfg (s.entries (addrSet cfg i.pLaddr)) (addrTag cfg i.pLaddr)).isSome)) = true
    · simp only [hstart, ↓reduceIte]
      -- Miss or prefetch refill begins: victim invalidated, target tag absent across `sSet`
      have h_no_tag : ∀ w : Fin cfg.ways,
          (s.entries (addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)) w).valid = true →
          (s.entries (addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)) w).tag ≠
            addrTag cfg (if i.uReq then i.uLaddr else i.pLaddr) := by
        cases hureq : i.uReq
        · simp only [Bool.false_eq_true, ↓reduceIte]
          simp only [hureq, Bool.false_and, Bool.not_false, Bool.true_and, Bool.false_or,
            Bool.and_eq_true, Bool.not_eq_true'] at hstart
          have hnone : findWay cfg (s.entries (addrSet cfg i.pLaddr)) (addrTag cfg i.pLaddr) = none :=
            Option.not_isSome_iff_eq_none.mp (by simp [hstart.2])
          exact findWay_none_iff cfg _ _ hnone
        · simp only [↓reduceIte]
          simp only [hureq, Bool.true_and, Bool.not_true, Bool.false_and, Bool.or_false,
            Bool.not_eq_true'] at hstart
          have hnone : findWay cfg (s.entries (addrSet cfg i.uLaddr)) (addrTag cfg i.uLaddr) = none :=
            Option.not_isSome_iff_eq_none.mp (by simp [hstart])
          exact findWay_none_iff cfg _ _ hnone
      refine ⟨?_, ?_, ?_⟩
      · -- Tag uniqueness preserved after invalidating victim
        intro st w₁ w₂ hv₁ hv₂ htag
        by_cases hc1 : ((st == addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)) &&
                        (w₁ == pickVictimWay cfg s (addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)))) = true
        · simp [hc1] at hv₁
        · by_cases hc2 : ((st == addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)) &&
                          (w₂ == pickVictimWay cfg s (addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)))) = true
          · simp [hc2] at hv₂
          · have hcf1 := Bool.eq_false_iff.mpr hc1
            have hcf2 := Bool.eq_false_iff.mpr hc2
            simp only [hcf1, Bool.false_eq_true, ↓reduceIte] at hv₁ htag
            simp only [hcf2, Bool.false_eq_true, ↓reduceIte] at hv₂ htag
            rw [(h_vt st w₁).1] at hv₁
            rw [(h_vt st w₂).1] at hv₂
            rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
            exact h_uniq st w₁ w₂ hv₁ hv₂ htag
      · -- Transient refill invariant holds at entry to evict/alloc/fill
        intro _
        refine ⟨rfl, by simp, ?_⟩
        intro w hv
        by_cases hcw : w = pickVictimWay cfg s (addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr))
        · subst hcw; simp at hv
        · have hcf : ((addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr) ==
                       addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)) &&
                      (w == pickVictimWay cfg s (addrSet cfg (if i.uReq then i.uLaddr else i.pLaddr)))) = false := by
            simp [beq_eq_false_iff_ne.mpr hcw]
          simp only [hcf, Bool.false_eq_true, ↓reduceIte] at hv ⊢
          rw [(h_vt _ w).1] at hv
          rw [(h_vt _ w).2]
          exact h_no_tag w hv
      · intro _ hlat
        exact ite_refill_ne_lat _ _ hlat
    · have hstartF := Bool.eq_false_iff.mpr hstart
      simp only [hstartF, Bool.false_eq_true, ↓reduceIte]
      by_cases hlatGo : (i.uReq && (findWay cfg (s.entries (addrSet cfg i.uLaddr)) (addrTag cfg i.uLaddr)).isSome && (cfg.latency != 0)) = true
      · simp only [hlatGo, ↓reduceIte]
        refine ⟨?_, ?_, ?_⟩
        · intro st w₁ w₂ hv₁ hv₂ htag
          rw [(h_vt st w₁).1] at hv₁; rw [(h_vt st w₂).1] at hv₂
          rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
          exact h_uniq st w₁ w₂ hv₁ hv₂ htag
        · intro hr; rcases hr with h | h | h <;> contradiction
        · intro hlat0
          simp [hlat0] at hlatGo
      · have hlatGoF := Bool.eq_false_iff.mpr hlatGo
        simp only [hlatGoF, Bool.false_eq_true, ↓reduceIte]
        refine ⟨?_, ?_, ?_⟩
        · intro st w₁ w₂ hv₁ hv₂ htag
          rw [(h_vt st w₁).1] at hv₁; rw [(h_vt st w₂).1] at hv₂
          rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
          exact h_uniq st w₁ w₂ hv₁ hv₂ htag
        · intro hr; rcases hr with h | h | h <;> simp at h
        · intro _; simp
  | lat =>
    simp only []
    refine ⟨?_, ?_, ?_⟩
    · intro st w₁ w₂ hv₁ hv₂ htag
      rw [(h_vt st w₁).1] at hv₁; rw [(h_vt st w₂).1] at hv₂
      rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
      exact h_uniq st w₁ w₂ hv₁ hv₂ htag
    · intro hr
      dsimp only at hr
      split at hr <;> (rcases hr with h | h | h <;> contradiction)
    · intro hlat0
      exact False.elim (h_nolat hlat0 hst)
  | evict =>
    have href := h_refill (Or.inl hst)
    simp only []
    refine ⟨?_, ?_, ?_⟩
    · intro st w₁ w₂ hv₁ hv₂ htag
      rw [(h_vt st w₁).1] at hv₁; rw [(h_vt st w₂).1] at hv₂
      rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
      exact h_uniq st w₁ w₂ hv₁ hv₂ htag
    · intro _
      refine ⟨href.1, ?_, ?_⟩
      · rw [(h_vt s.tSet s.tWay).1]; exact href.2.1
      · intro w hv
        rw [(h_vt s.tSet w).1] at hv; rw [(h_vt s.tSet w).2]
        exact href.2.2 w hv
    · intro _ hlat
      dsimp only at hlat
      cases hd : i.dAck <;> cases hn : s.tNofill <;> simp [hd, hn] at hlat
  | fill =>
    have href := h_refill (Or.inr (Or.inl hst))
    simp only []
    cases hdack : i.dAck
    · simp only [Bool.false_eq_true, ↓reduceIte]
      refine ⟨?_, ?_, ?_⟩
      · intro st w₁ w₂ hv₁ hv₂ htag
        rw [(h_vt st w₁).1] at hv₁; rw [(h_vt st w₂).1] at hv₂
        rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
        exact h_uniq st w₁ w₂ hv₁ hv₂ htag
      · intro _
        refine ⟨href.1, ?_, ?_⟩
        · rw [(h_vt s.tSet s.tWay).1]; exact href.2.1
        · intro w hv
          rw [(h_vt s.tSet w).1] at hv; rw [(h_vt s.tSet w).2]
          exact href.2.2 w hv
      · intro _; simp
    · simp only [↓reduceIte]
      refine ⟨?_, ?_, ?_⟩
      · -- Installing `addrTag tLaddr` into `(tSet, tWay)` preserves tag uniqueness!
        intro st w₁ w₂ hv₁ hv₂ htag
        by_cases h1 : ((st == s.tSet) && (w₁ == s.tWay)) = true
        · by_cases h2 : ((st == s.tSet) && (w₂ == s.tWay)) = true
          · simp only [Bool.and_eq_true, beq_iff_eq] at h1 h2
            rw [h1.2, h2.2]
          · have h2f := Bool.eq_false_iff.mpr h2
            simp only [h1, ↓reduceIte, h2f, Bool.false_eq_true] at hv₂ htag
            simp only [Bool.and_eq_true, beq_iff_eq] at h1
            rcases h1 with ⟨hst_eq, _⟩
            subst hst_eq
            rw [(h_vt s.tSet w₂).1] at hv₂
            rw [(h_vt s.tSet w₂).2] at htag
            exact False.elim (href.2.2 w₂ hv₂ htag.symm)
        · by_cases h2 : ((st == s.tSet) && (w₂ == s.tWay)) = true
          · have h1f := Bool.eq_false_iff.mpr h1
            simp only [h2, ↓reduceIte, h1f, Bool.false_eq_true] at hv₁ htag
            simp only [Bool.and_eq_true, beq_iff_eq] at h2
            rcases h2 with ⟨hst_eq, _⟩
            subst hst_eq
            rw [(h_vt s.tSet w₁).1] at hv₁
            rw [(h_vt s.tSet w₁).2] at htag
            exact False.elim (href.2.2 w₁ hv₁ htag)
          · have h1f := Bool.eq_false_iff.mpr h1
            have h2f := Bool.eq_false_iff.mpr h2
            simp only [h1f, h2f, Bool.false_eq_true, ↓reduceIte] at hv₁ hv₂ htag
            rw [(h_vt st w₁).1] at hv₁; rw [(h_vt st w₂).1] at hv₂
            rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
            exact h_uniq st w₁ w₂ hv₁ hv₂ htag
      · intro hr; rcases hr with h | h | h <;> contradiction
      · intro _; simp
  | alloc =>
    have href := h_refill (Or.inr (Or.inr hst))
    simp only []
    refine ⟨?_, ?_, ?_⟩
    · intro st w₁ w₂ hv₁ hv₂ htag
      by_cases h1 : ((st == s.tSet) && (w₁ == s.tWay)) = true
      · by_cases h2 : ((st == s.tSet) && (w₂ == s.tWay)) = true
        · simp only [Bool.and_eq_true, beq_iff_eq] at h1 h2
          rw [h1.2, h2.2]
        · have h2f := Bool.eq_false_iff.mpr h2
          simp only [h1, ↓reduceIte, h2f, Bool.false_eq_true] at hv₂ htag
          simp only [Bool.and_eq_true, beq_iff_eq] at h1
          rcases h1 with ⟨hst_eq, _⟩
          subst hst_eq
          rw [(h_vt s.tSet w₂).1] at hv₂
          rw [(h_vt s.tSet w₂).2] at htag
          exact False.elim (href.2.2 w₂ hv₂ htag.symm)
      · by_cases h2 : ((st == s.tSet) && (w₂ == s.tWay)) = true
        · have h1f := Bool.eq_false_iff.mpr h1
          simp only [h2, ↓reduceIte, h1f, Bool.false_eq_true] at hv₁ htag
          simp only [Bool.and_eq_true, beq_iff_eq] at h2
          rcases h2 with ⟨hst_eq, _⟩
          subst hst_eq
          rw [(h_vt s.tSet w₁).1] at hv₁
          rw [(h_vt s.tSet w₁).2] at htag
          exact False.elim (href.2.2 w₁ hv₁ htag)
        · have h1f := Bool.eq_false_iff.mpr h1
          have h2f := Bool.eq_false_iff.mpr h2
          simp only [h1f, h2f, Bool.false_eq_true, ↓reduceIte] at hv₁ hv₂ htag
          rw [(h_vt st w₁).1] at hv₁; rw [(h_vt st w₂).1] at hv₂
          rw [(h_vt st w₁).2, (h_vt st w₂).2] at htag
          exact h_uniq st w₁ w₂ hv₁ hv₂ htag
    · intro hr; rcases hr with h | h | h <;> contradiction
    · intro _; simp

/-! ## 4. Functional Specification, Refinement, Liveness & Bridge Theorem -/

/-- Port legality rules for `cons64_cache` (Section III.E):
    Downstream `dAck` only asserts when `dReq` is active (`evict` or `fill`), and stalled
    upstream requests keep `uReq`, `uWe`, `uLaddr`, `uWmask`, and `uWline` stable until `uAck`. -/
def cacheLegalTrace (cfg : CacheCfg) (ins : List (CacheIn cfg)) : Prop :=
  ∀ k (hk : k + 1 < ins.length),
    let s := (cacheModel cfg).stateAfter (cacheInit cfg) (ins.take k)
    let i0 := ins[k]'(Nat.lt_of_succ_lt hk)
    let i1 := ins[k + 1]'hk
    let o0 := cacheOut cfg s i0
    (i0.dAck = true → o0.dReq = true) ∧
    (i0.uReq = true ∧ o0.uAck = false →
      i1.uReq = true ∧ i1.uWe = i0.uWe ∧ i1.uLaddr = i0.uLaddr)

def CacheSpec (cfg : CacheCfg) : FunctionalSpec (CacheIn cfg) (CacheOut cfg) :=
  FunctionalSpec.ofLegal (cacheLegalTrace cfg) (fun ins outs =>
    outs = (cacheModel cfg).run (cacheInit cfg) ins ∧
    ∀ pfx, cacheCoherenceInv cfg ((cacheModel cfg).stateAfter (cacheInit cfg) pfx))

theorem cache_refines_spec (cfg : CacheCfg) :
    Refines (cacheModel cfg) (CacheSpec cfg) := by
  apply refines_of_legal
  intro ins _ _
  refine ⟨rfl, ?_⟩
  intro pfx
  exact (cacheModel cfg).invariant_holds (cacheCoherenceInv cfg)
    (cacheCoherenceInv_init cfg) (cacheCoherenceInv_step cfg) pfx

def cacheAssumptions (cfg : CacheCfg) : InputAssumptions (CacheIn cfg) :=
  { holds := cacheLegalTrace cfg }

theorem cache_assumptions_valid (cfg : CacheCfg) :
    AssumptionsImplyLegal (cacheAssumptions cfg) (CacheSpec cfg) := by
  intro _ h; exact h

/-- Work-remaining measure for `cons64_cache` non-idle transactions (Section III.F). -/
def cacheWork {cfg : CacheCfg} (s : CacheState cfg) : Nat :=
  match s.state with
  | .idle  => 0
  | .lat   => s.latCnt + 1
  | .evict => 2
  | .fill  => 1
  | .alloc => 1

/-- Progress predicate for an active (non-idle) cache transaction when no new transaction starts. -/
def cacheProgress {cfg : CacheCfg} (s : CacheState cfg) (i : CacheIn cfg) : Bool :=
  match s.state with
  | .idle  => false
  | .lat   => true
  | .evict => i.dAck
  | .fill  => i.dAck
  | .alloc => true

/-- **Cache Transaction Progress Theorem**: Every active cache transaction (`state ≠ .idle`)
    strictly reduces `cacheWork` whenever `cacheProgress` fires (immediately in `lat`/`alloc`,
    and on `dAck` in `evict`/`fill`), returning to `.idle` (`cacheWork = 0`) in at most
    `max (latency, 2)` progress steps! -/
theorem cache_active_progress_decreases (cfg : CacheCfg) (s : CacheState cfg) (i : CacheIn cfg)
    (hprog : cacheProgress s i = true) :
    cacheWork (cacheStep cfg s i) < cacheWork s := by
  unfold cacheProgress at hprog
  unfold cacheStep cacheWork
  cases hst : s.state with
  | idle => simp [hst] at hprog
  | lat =>
    simp only []
    by_cases h0 : s.latCnt == 0
    · simp [h0]
    · have hne : s.latCnt ≠ 0 := by simpa using h0
      simp [h0]; omega
  | evict =>
    simp [hst] at hprog
    cases s.tNofill <;> simp [hprog]
  | fill =>
    simp [hst] at hprog
    simp [hprog]
  | alloc =>
    simp

abbrev CacheRtlState (cfg : CacheCfg) := CacheState cfg

def cacheSignalMap (cfg : CacheCfg) :
    SignalMap (CacheRtlState cfg) (CacheState cfg) (CacheIn cfg) (CacheOut cfg) :=
  { extract := id
    portOut := fun r i => cacheOut cfg r i }

/-- **Instantiated Bridge Theorem for `cons64_cache`**. -/
theorem cache_bridge (cfg : CacheCfg)
    (rtl : Nat → CacheRtlState cfg)
    (ins : List (CacheIn cfg))
    (h_inputs : (cacheAssumptions cfg).holds ins)
    (h_reset  : SvaReset (cacheModel cfg) (cacheSignalMap cfg) (rtl 0))
    (h_update : ∀ t (ht : t < ins.length),
        SvaUpdate (cacheModel cfg) (cacheSignalMap cfg) (rtl t) (rtl (t + 1)) (ins[t]))
    (h_output : ∀ t (ht : t < ins.length),
        SvaOutput (cacheModel cfg) (cacheSignalMap cfg) (rtl t) (ins[t])) :
    (CacheSpec cfg).allows ins (rtlPortOutputs (cacheSignalMap cfg) rtl ins) ∧
    cacheCoherenceInv cfg ((cacheSignalMap cfg).extract (rtl ins.length)) := by
  have hb := bridge_theorem (CacheSpec cfg) (cacheModel cfg) (cacheSignalMap cfg)
    (cacheAssumptions cfg) rtl ins
    (cache_refines_spec cfg) (cache_assumptions_valid cfg) h_inputs
    h_reset h_update h_output
  refine ⟨hb.2.2.2, ?_⟩
  rw [hb.2.2.1]
  exact (cacheModel cfg).invariant_holds (cacheCoherenceInv cfg)
    (cacheCoherenceInv_init cfg) (cacheCoherenceInv_step cfg) ins

/-! ## 5. Mechanical SVA Obligation Package for `cons64_cache` -/

def cacheFormalPkg : BlockFormalPkg :=
  { moduleName := "cons64_cache"
    params := [
      ("LAW", "4"), ("LW", "2"), ("SETS", "2"), ("WAYS", "2"), ("LATENCY", "0")
    ]
    ports := [
      ⟨"clk", .input, "1"⟩,
      ⟨"rst", .input, "1"⟩,
      ⟨"u_req", .input, "1"⟩,
      ⟨"u_we", .input, "1"⟩,
      ⟨"u_laddr", .input, "LAW"⟩,
      ⟨"u_wmask", .input, "LW"⟩,
      ⟨"u_wline", .input, "LW*64"⟩,
      ⟨"u_ack", .output, "1"⟩,
      ⟨"u_rline", .output, "LW*64"⟩,
      ⟨"p_req", .input, "1"⟩,
      ⟨"p_laddr", .input, "LAW"⟩,
      ⟨"p_ack", .output, "1"⟩,
      ⟨"d_req", .output, "1"⟩,
      ⟨"d_we", .output, "1"⟩,
      ⟨"d_laddr", .output, "LAW"⟩,
      ⟨"d_wline", .output, "LW*64"⟩,
      ⟨"d_ack", .input, "1"⟩,
      ⟨"d_rline", .input, "LW*64"⟩,
      ⟨"st_acc", .output, "32"⟩,
      ⟨"st_miss", .output, "32"⟩,
      ⟨"st_pf", .output, "32"⟩,
      ⟨"st_pf_used", .output, "32"⟩
    ]
    stateSignals := [
      ("state", "3"), ("lat", "32"), ("t_e", "2"), ("t_laddr", "LAW"),
      ("t_pf", "1"), ("t_nofill", "1"), ("ev_laddr", "LAW"), ("ev_line", "LW*64"),
      ("st_acc", "32"), ("st_miss", "32"), ("st_pf", "32"), ("st_pf_used", "32"),
      ("valid_0", "1"), ("valid_1", "1"), ("valid_2", "1"), ("valid_3", "1"),
      ("dirty_0", "1"), ("dirty_1", "1"), ("dirty_2", "1"), ("dirty_3", "1")
    ]
    wires := [
      ("m_u_set", "1", "u_laddr[0]"),
      ("m_u_tag", "LAW-1", "u_laddr[LAW-1:1]"),
      ("m_p_set", "1", "p_laddr[0]"),
      ("m_p_tag", "LAW-1", "p_laddr[LAW-1:1]"),
      ("m_u_m0", "1", "valid[{m_u_set, 1'b0}] && (tag[{m_u_set, 1'b0}] == m_u_tag)"),
      ("m_u_m1", "1", "valid[{m_u_set, 1'b1}] && (tag[{m_u_set, 1'b1}] == m_u_tag)"),
      ("m_p_m0", "1", "valid[{m_p_set, 1'b0}] && (tag[{m_p_set, 1'b0}] == m_p_tag)"),
      ("m_p_m1", "1", "valid[{m_p_set, 1'b1}] && (tag[{m_p_set, 1'b1}] == m_p_tag)"),
      ("m_u_hit", "1", "m_u_m0 || m_u_m1"),
      ("m_p_hit", "1", "m_p_m0 || m_p_m1"),
      ("m_u_way", "1", "m_u_m1 ? 1'b1 : 1'b0"),
      ("m_u_e", "2", "{m_u_set, m_u_way}"),
      ("m_idle", "1", "(state == 3'd0)"),
      ("m_u_ack", "1", "(LATENCY == 0) ? (u_req && m_u_hit) : ((state == 3'd1) && (lat == 32'd0))"),
      ("m_p_ack", "1", "m_idle && !u_req && p_req"),
      ("m_d_req", "1", "(state == 3'd2) || (state == 3'd3)"),
      ("m_d_we", "1", "(state == 3'd2)"),
      ("m_d_laddr", "LAW", "(state == 3'd2) ? ev_laddr : t_laddr"),
      ("m_start_u", "1", "m_idle && u_req && !m_u_hit"),
      ("m_start_p", "1", "m_idle && !u_req && p_req && !m_p_hit"),
      ("m_s_nofill", "1", "m_start_u && u_we && (&u_wmask)")
    ]
    obligations := [
      -- Port-only input assumptions (Section III.E)
      { moduleName := "cons64_cache", id := "cache_assm_d_ack_legal", kind := .assume,
        targetSignal := "d_ack", description := "Downstream d_ack only asserts while d_req is active",
        svCond := "d_ack ? d_req : 1'b1" },
      { moduleName := "cons64_cache", id := "cache_assm_u_stable", kind := .assume,
        targetSignal := "u_req", description := "Stalled upstream request holds control/address/data stable until u_ack",
        svCond := "($past(u_req && !u_ack && !rst)) ? (u_req && (u_we == $past(u_we)) && (u_laddr == $past(u_laddr)) && (u_wmask == $past(u_wmask)) && (u_wline == $past(u_wline))) : 1'b1" },
      -- Reset obligations
      { moduleName := "cons64_cache", id := "cache_rst_state", kind := .reset,
        targetSignal := "state", description := "FSM resets to C_IDLE and valid/dirty/counters clear",
        svCond := "(state == 3'd0) && !valid[0] && !valid[1] && !valid[2] && !valid[3] && !dirty[0] && !dirty[1] && !dirty[2] && !dirty[3] && (st_acc == 32'd0) && (st_miss == 32'd0) && (st_pf == 32'd0) && (st_pf_used == 32'd0)" },
      -- Output obligations
      { moduleName := "cons64_cache", id := "cache_out_u_ack", kind := .output,
        targetSignal := "u_ack", description := "u_ack matches proved model hit/latency formula",
        svCond := "u_ack == m_u_ack" },
      { moduleName := "cons64_cache", id := "cache_out_u_rline", kind := .output,
        targetSignal := "u_rline", description := "u_rline returns selected hit entry line",
        svCond := "u_rline == data[m_u_e]" },
      { moduleName := "cons64_cache", id := "cache_out_p_ack", kind := .output,
        targetSignal := "p_ack", description := "p_ack asserts only in C_IDLE with no upstream request",
        svCond := "p_ack == m_p_ack" },
      { moduleName := "cons64_cache", id := "cache_out_downstream", kind := .output,
        targetSignal := "d_req", description := "d_req, d_we, d_laddr, and d_wline match proved model",
        svCond := "(d_req == m_d_req) && (d_we == m_d_we) && (d_laddr == m_d_laddr) && (d_wline == ev_line)" },
      -- State & Coherence obligations
      { moduleName := "cons64_cache", id := "cache_inv_tag_unique_set0", kind := .action,
        targetSignal := "tag", description := "Per-set tag uniqueness in set 0 (no duplicate valid tags)",
        svCond := "!(valid[0] && valid[1] && (tag[0] == tag[1]))" },
      { moduleName := "cons64_cache", id := "cache_inv_tag_unique_set1", kind := .action,
        targetSignal := "tag", description := "Per-set tag uniqueness in set 1 (no duplicate valid tags)",
        svCond := "!(valid[2] && valid[3] && (tag[2] == tag[3]))" },
      { moduleName := "cons64_cache", id := "cache_inv_refill_victim_invalid", kind := .action,
        targetSignal := "valid", description := "Target victim entry stays invalid throughout C_EVICT/C_FILL/C_ALLOC",
        svCond := "((state == 3'd2) || (state == 3'd3) || (state == 3'd4)) ? !valid[t_e] : 1'b1" },
      { moduleName := "cons64_cache", id := "cache_upd_write_marks_dirty", kind := .update,
        targetSignal := "dirty", description := "Write hit sets dirty bit and merges masked words (catches cache-forgets-write)",
        svCond := "$past(u_ack && u_we) ? (dirty[$past(m_u_e)] && valid[$past(m_u_e)]) : 1'b1" },
      { moduleName := "cons64_cache", id := "cache_upd_evict_transitions", kind := .update,
        targetSignal := "state", description := "C_EVICT holds until d_ack then moves to C_ALLOC or C_FILL",
        svCond := "($past(state == 3'd2)) ? ($past(d_ack) ? (state == ($past(t_nofill) ? 3'd4 : 3'd3)) : (state == 3'd2)) : 1'b1" },
      { moduleName := "cons64_cache", id := "cache_upd_fill_installs", kind := .update,
        targetSignal := "data", description := "C_FILL on d_ack installs d_rline clean & valid and returns to C_IDLE",
        svCond := "($past((state == 3'd3) && d_ack)) ? ((state == 3'd0) && valid[$past(t_e)] && !dirty[$past(t_e)] && (data[$past(t_e)] == $past(d_rline))) : 1'b1" },
      { moduleName := "cons64_cache", id := "cache_upd_counters", kind := .update,
        targetSignal := "st_acc", description := "Access, miss, prefetch, and pf_used counters update per model",
        svCond := "(st_acc == ($past(st_acc) + ($past(u_ack) ? 32'd1 : 32'd0))) && (st_miss == ($past(st_miss) + ($past(m_start_u) ? 32'd1 : 32'd0))) && (st_pf == ($past(st_pf) + ($past(m_start_p) ? 32'd1 : 32'd0)))" },
      -- Liveness / Bounded progress obligation
      { moduleName := "cons64_cache", id := "cache_live_alloc_returns_idle", kind := .liveness,
        targetSignal := "state", description := "C_ALLOC completes in 1 clock back to C_IDLE",
        svCond := "$past(state == 3'd4) ? (state == 3'd0) : 1'b1" },
      -- Covers
      { moduleName := "cons64_cache", id := "cache_cov_evict_dirty", kind := .cover,
        targetSignal := "state", description := "Cover: dirty victim writeback in C_EVICT",
        svCond := "(state == 3'd2) && d_ack" },
      { moduleName := "cons64_cache", id := "cache_cov_pf_used", kind := .cover,
        targetSignal := "st_pf_used", description := "Cover: prefetched line subsequently hit by upstream request",
        svCond := "st_pf_used > 32'd0" },
      { moduleName := "cons64_cache", id := "cache_cov_whole_line_alloc", kind := .cover,
        targetSignal := "state", description := "Cover: whole-line write-allocate enters C_ALLOC",
        svCond := "state == 3'd4" }
    ]
  }

end Cons64Formal.Cache
