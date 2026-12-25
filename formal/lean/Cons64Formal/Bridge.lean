/-
  AssertALL Compositional Verification Framework in Lean 4
  Based on: "Compositional RTL Verification with Theorem Proving and Model Checking"
  (Zeng & Swanson, arXiv:2612.32439v1)

  This file is design-independent:
    1. FunctionalSpec: pure history-level specification with explicit input legality
       ("no promise" on illegal inputs).
    2. DesignModel & Action: clocked, stateful design-faithful model whose state fields
       correspond to RTL registers.
    3. Refines: proof obligation that every port trace of the design-faithful model
       satisfies the functional specification.
    4. InputAssumptions: port-only environment rules proved to imply spec legality.
    5. SignalMap & Per-Clock SVA Obligations: reset, state-update, and port-output checks,
       including field-decomposed obligations.
    6. bridge_theorem & bounded_bridge_theorem: proved once by induction over clocks;
       composes per-clock local model-checking results into a block-level guarantee.
    7. no_hang_theorem: proved once by strong induction on a work measure; composes
       model progress with per-action RTL liveness checks.
    8. Obligation & SV expression IR used by the mechanical SVA generator.
-/

namespace Cons64Formal

/-! ## 1. Functional Specification -/

/-- A pure, untimed functional specification over port input and output histories.
    Inputs breaking `legal` receive "no promise" (any output is permitted). -/
structure FunctionalSpec (In Out : Type) where
  legal      : List In → Prop
  allows     : List In → List Out → Prop
  no_promise : ∀ ins outs, ¬ legal ins → allows ins outs

/-- Build a FunctionalSpec from a legality predicate and a relation required on legal inputs. -/
def FunctionalSpec.ofLegal {In Out : Type}
    (legal : List In → Prop)
    (rel   : List In → List Out → Prop) : FunctionalSpec In Out where
  legal := legal
  allows := fun ins outs => legal ins → rel ins outs
  no_promise := by
    intro ins outs hnot hleg
    exact False.elim (hnot hleg)

/-- Build a deterministic FunctionalSpec where legal input histories map to a pure function. -/
def FunctionalSpec.ofFn {In Out : Type}
    (legal : List In → Prop)
    (fn    : List In → List Out) : FunctionalSpec In Out :=
  FunctionalSpec.ofLegal legal (fun ins outs => outs = fn ins)

/-! ## 2. Design-Faithful Model and Actions -/

/-- An action in a design-faithful model: a firing condition, state update, and port output. -/
structure HwAction (St In Out : Type) where
  name    : String
  cond    : St → In → Bool
  update  : St → In → St
  produce : St → In → Out

/-- A clocked design-faithful model whose state fields match RTL registers. -/
structure DesignModel (St In Out : Type) where
  init : St
  step : St → In → St
  out  : St → In → Out

/-- Port output trace produced by running `m` from starting state `s` on `ins`. -/
def DesignModel.run {St In Out : Type} (m : DesignModel St In Out) : St → List In → List Out
  | _, []      => []
  | s, i :: is => m.out s i :: m.run (m.step s i) is

/-- State reached after processing `ins` from starting state `s`. -/
def DesignModel.stateAfter {St In Out : Type} (m : DesignModel St In Out) : St → List In → St
  | s, []      => s
  | s, i :: is => m.stateAfter (m.step s i) is

@[simp] theorem DesignModel.run_length {St In Out : Type}
    (m : DesignModel St In Out) (s : St) (ins : List In) :
    (m.run s ins).length = ins.length := by
  induction ins generalizing s with
  | nil => rfl
  | cons i is ih => simp [DesignModel.run, ih]

@[simp] theorem DesignModel.stateAfter_append {St In Out : Type}
    (m : DesignModel St In Out) (s : St) (xs ys : List In) :
    m.stateAfter s (xs ++ ys) = m.stateAfter (m.stateAfter s xs) ys := by
  induction xs generalizing s with
  | nil => rfl
  | cons x xs ih => simp [DesignModel.stateAfter, ih]

/-! ## 3. Refinement and Inductive Invariants -/

/-- The design-faithful model refines the functional specification if every port output
    sequence it produces is allowed by the specification. -/
def Refines {St In Out : Type} (m : DesignModel St In Out) (spec : FunctionalSpec In Out) : Prop :=
  ∀ ins : List In, spec.allows ins (m.run m.init ins)

/-- Because illegal inputs carry "no promise", refinement only needs to check legal traces. -/
theorem refines_of_legal {St In Out : Type}
    (m : DesignModel St In Out) (spec : FunctionalSpec In Out)
    (h : ∀ ins, spec.legal ins → spec.allows ins (m.run m.init ins)) :
    Refines m spec := by
  intro ins
  by_cases hleg : spec.legal ins
  · exact h ins hleg
  · exact spec.no_promise ins (m.run m.init ins) hleg

/-- Standard inductive invariant lemma: an invariant holding at `init` and preserved by `step`
    holds at every reachable state of the design-faithful model. -/
theorem DesignModel.invariant_holds {St In Out : Type}
    (m : DesignModel St In Out) (inv : St → Prop)
    (h_init : inv m.init)
    (h_step : ∀ s i, inv s → inv (m.step s i))
    (ins : List In) :
    inv (m.stateAfter m.init ins) := by
  suffices ∀ s, inv s → inv (m.stateAfter s ins) from this m.init h_init
  induction ins with
  | nil => intro s hs; exact hs
  | cons i is ih =>
    intro s hs
    exact ih (m.step s i) (h_step s i hs)

/-- Stepwise port safety lifted to full trace refinement via an inductive state invariant. -/
theorem refines_of_step_invariant {St In Out : Type}
    (m : DesignModel St In Out)
    (legal : List In → Prop)
    (stepSafe : In → Out → Prop)
    (inv : St → Prop)
    (h_init : inv m.init)
    (h_step : ∀ s i, inv s → inv (m.step s i))
    (h_out  : ∀ s i, inv s → stepSafe i (m.out s i)) :
    Refines m (FunctionalSpec.ofLegal legal
      (fun ins outs => ∃ (h_len : ins.length = outs.length),
        ∀ k (hk : k < ins.length),
          stepSafe (ins[k]) (outs[k]'(by omega)))) := by
  have h_all : ∀ (ins : List In) (s : St), inv s → ∀ k (hk : k < ins.length),
      stepSafe (ins[k]) ((m.run s ins)[k]'(by rw [m.run_length]; exact hk)) := by
    intro ins
    induction ins with
    | nil =>
      intro _ _ k hk
      exact False.elim (Nat.not_lt_zero k hk)
    | cons i is ih =>
      intro s hs k hk
      cases k with
      | zero =>
        simpa [DesignModel.run] using h_out s i hs
      | succ k' =>
        have hk' : k' < is.length := Nat.lt_of_succ_lt_succ hk
        simpa [DesignModel.run] using ih (m.step s i) (h_step s i hs) k' hk'
  intro ins _hleg
  exact ⟨(m.run_length m.init ins).symm, h_all ins m.init h_init⟩

/-- Compositional sub-unit reuse (Section III.A): if a parent block delegates a stage to a
    previously verified sub-unit whose outputs satisfy `subSpec`, the parent inherits `subSpec`
    without re-proving the sub-unit's internals. -/
theorem compose_subunit {InSub OutSub InTop OutTop : Type}
    (subSpec : FunctionalSpec InSub OutSub)
    (projIn  : List InTop → List InSub)
    (projOut : List OutTop → List OutSub)
    (topLegal : List InTop → Prop)
    (h_leg   : ∀ ins, topLegal ins → subSpec.legal (projIn ins))
    (ins     : List InTop) (outs : List OutTop)
    (h_top   : topLegal ins)
    (h_sub   : subSpec.allows (projIn ins) (projOut outs)) :
    subSpec.legal (projIn ins) ∧ subSpec.allows (projIn ins) (projOut outs) :=
  ⟨h_leg ins h_top, h_sub⟩

/-! ## 4. Input Assumptions (Section III.E) -/

/-- Port-only environment assumptions over the block's input history. -/
structure InputAssumptions (In : Type) where
  holds : List In → Prop

/-- Lean proof obligation that the input assumptions guarantee specification legality. -/
def AssumptionsImplyLegal {In Out : Type}
    (assm : InputAssumptions In) (spec : FunctionalSpec In Out) : Prop :=
  ∀ ins, assm.holds ins → spec.legal ins

/-! ## 5. Signal Map and Local Per-Clock SVA Obligations (Sections III.C–III.D) -/

/-- Signal map tying model state fields to RTL registers and port events to RTL port wires. -/
structure SignalMap (RtlSt St In Out : Type) where
  extract : RtlSt → St
  portOut : RtlSt → In → Out

/-- Local SVA obligation 1: after reset, RTL registers match `m.init`. -/
def SvaReset {RtlSt St In Out : Type}
    (m : DesignModel St In Out) (sm : SignalMap RtlSt St In Out) (r0 : RtlSt) : Prop :=
  sm.extract r0 = m.init

/-- Local SVA obligation 2: on one clock edge, RTL next-state registers match `m.step`. -/
def SvaUpdate {RtlSt St In Out : Type}
    (m : DesignModel St In Out) (sm : SignalMap RtlSt St In Out)
    (r rNext : RtlSt) (i : In) : Prop :=
  sm.extract rNext = m.step (sm.extract r) i

/-- Local SVA obligation 3: on one clock edge, RTL port outputs match `m.out`. -/
def SvaOutput {RtlSt St In Out : Type}
    (m : DesignModel St In Out) (sm : SignalMap RtlSt St In Out)
    (r : RtlSt) (i : In) : Prop :=
  sm.portOut r i = m.out (sm.extract r) i

/-- Decomposition lemma (Section III.D): per-field / per-entry SVAs compose into `SvaUpdate`
    whenever the checked field projections jointly determine the model state (`ext`). -/
theorem svaUpdate_of_fields {RtlSt St In Out : Type} {Idx : Type}
    (m : DesignModel St In Out) (sm : SignalMap RtlSt St In Out)
    (field : Idx → St → Nat)
    (h_ext : ∀ s₁ s₂ : St, (∀ k, field k s₁ = field k s₂) → s₁ = s₂)
    (r rNext : RtlSt) (i : In)
    (h_fields : ∀ k, field k (sm.extract rNext) = field k (m.step (sm.extract r) i)) :
    SvaUpdate m sm r rNext i :=
  h_ext (sm.extract rNext) (m.step (sm.extract r) i) h_fields

/-- Port output history observed on an RTL state trajectory `rtl : Nat → RtlSt` from offset `t₀`. -/
def rtlPortOutputsAux {RtlSt St In Out : Type}
    (sm : SignalMap RtlSt St In Out) (rtl : Nat → RtlSt) : Nat → List In → List Out
  | _, []      => []
  | t, i :: is => sm.portOut (rtl t) i :: rtlPortOutputsAux sm rtl (t + 1) is

/-- Port output history observed on an RTL state trajectory `rtl : Nat → RtlSt` over `ins`. -/
def rtlPortOutputs {RtlSt St In Out : Type}
    (sm : SignalMap RtlSt St In Out) (rtl : Nat → RtlSt) (ins : List In) : List Out :=
  rtlPortOutputsAux sm rtl 0 ins

@[simp] theorem rtlPortOutputsAux_length {RtlSt St In Out : Type}
    (sm : SignalMap RtlSt St In Out) (rtl : Nat → RtlSt) (t : Nat) (ins : List In) :
    (rtlPortOutputsAux sm rtl t ins).length = ins.length := by
  induction ins generalizing t with
  | nil => rfl
  | cons i is ih => simp [rtlPortOutputsAux, ih]

/-! ## 6. The Bridge Theorem (Section III.D) -/

/-- Auxiliary induction lemma over arbitrary starting clock offset `t₀` and model state `s`. -/
private theorem rtl_tracks_model_aux {RtlSt St In Out : Type}
    (m : DesignModel St In Out) (sm : SignalMap RtlSt St In Out)
    (rtl : Nat → RtlSt) :
    ∀ (ins : List In) (t₀ : Nat) (s : St),
      sm.extract (rtl t₀) = s →
      (∀ k (hk : k < ins.length),
        SvaUpdate m sm (rtl (t₀ + k)) (rtl (t₀ + k + 1)) (ins[k])) →
      (∀ k (hk : k < ins.length),
        SvaOutput m sm (rtl (t₀ + k)) (ins[k])) →
      (rtlPortOutputsAux sm rtl t₀ ins = m.run s ins) ∧
      (sm.extract (rtl (t₀ + ins.length)) = m.stateAfter s ins)
  | [], t₀, s, h_st, _, _ => by
    simp [rtlPortOutputsAux, DesignModel.run, DesignModel.stateAfter, h_st]
  | i :: is, t₀, s, h_st, h_upd, h_out => by
    have h_upd0 : sm.extract (rtl (t₀ + 1)) = m.step s i := by
      have h0 := h_upd 0 (Nat.zero_lt_succ is.length)
      simpa [SvaUpdate, h_st] using h0
    have h_out0 : sm.portOut (rtl t₀) i = m.out s i := by
      have h0 := h_out 0 (Nat.zero_lt_succ is.length)
      simpa [SvaOutput, h_st] using h0
    have ih := rtl_tracks_model_aux m sm rtl is (t₀ + 1) (m.step s i) h_upd0
      (fun k hk => by
        have h1 := h_upd (k + 1) (Nat.succ_lt_succ hk)
        simpa [Nat.add_assoc, Nat.add_comm 1 k] using h1)
      (fun k hk => by
        have h1 := h_out (k + 1) (Nat.succ_lt_succ hk)
        simpa [Nat.add_assoc, Nat.add_comm 1 k] using h1)
    constructor
    · simp [rtlPortOutputsAux, DesignModel.run, h_out0, ih.1]
    · simpa [DesignModel.stateAfter, Nat.add_assoc, Nat.add_comm 1 is.length] using ih.2

/-- **The AssertALL Bridge Theorem (Unbounded)**:
    If the RTL's state after reset matches `m.init`, every generated per-clock SVA holds
    on every clock, the port input assumptions hold (and imply spec legality), and `m`
    refines `spec`, then the RTL's port output sequence is equal to the design-faithful
    model's output sequence and is allowed by the functional specification. -/
theorem bridge_theorem {RtlSt St In Out : Type}
    (spec : FunctionalSpec In Out)
    (m    : DesignModel St In Out)
    (sm   : SignalMap RtlSt St In Out)
    (assm : InputAssumptions In)
    (rtl  : Nat → RtlSt)
    (ins  : List In)
    (h_refines : Refines m spec)
    (h_assm_ok : AssumptionsImplyLegal assm spec)
    (h_inputs  : assm.holds ins)
    (h_reset   : SvaReset m sm (rtl 0))
    (h_update  : ∀ t (ht : t < ins.length), SvaUpdate m sm (rtl t) (rtl (t + 1)) (ins[t]))
    (h_output  : ∀ t (ht : t < ins.length), SvaOutput m sm (rtl t) (ins[t])) :
    spec.legal ins ∧
    rtlPortOutputs sm rtl ins = m.run m.init ins ∧
    sm.extract (rtl ins.length) = m.stateAfter m.init ins ∧
    spec.allows ins (rtlPortOutputs sm rtl ins) := by
  have h_leg : spec.legal ins := h_assm_ok ins h_inputs
  have h_track := rtl_tracks_model_aux m sm rtl ins 0 m.init h_reset
    (fun k hk => by simpa using h_update k hk)
    (fun k hk => by simpa using h_output k hk)
  have h_outs : rtlPortOutputs sm rtl ins = m.run m.init ins := by
    simpa [rtlPortOutputs] using h_track.1
  have h_end : sm.extract (rtl ins.length) = m.stateAfter m.init ins := by
    simpa using h_track.2
  refine ⟨h_leg, h_outs, h_end, ?_⟩
  rw [h_outs]
  exact h_refines ins

/-- **The AssertALL Bridge Theorem with Bounded Obligations (Table I, Safeguard 1)**:
    When model-checking proves local obligations up to depth `bound` (recorded as a named
    assumption in the obligation ledger), the block-level specification guarantee holds
    for every execution of length `≤ bound`. -/
theorem bounded_bridge_theorem {RtlSt St In Out : Type}
    (spec  : FunctionalSpec In Out)
    (m     : DesignModel St In Out)
    (sm    : SignalMap RtlSt St In Out)
    (assm  : InputAssumptions In)
    (bound : Nat)
    (rtl   : Nat → RtlSt)
    (ins   : List In)
    (h_depth   : ins.length ≤ bound)
    (h_refines : Refines m spec)
    (h_assm_ok : AssumptionsImplyLegal assm spec)
    (h_inputs  : assm.holds ins)
    (h_reset   : SvaReset m sm (rtl 0))
    (h_update_bounded : ∀ t, t < bound → ∀ (ht : t < ins.length),
        SvaUpdate m sm (rtl t) (rtl (t + 1)) (ins[t]))
    (h_output_bounded : ∀ t, t < bound → ∀ (ht : t < ins.length),
        SvaOutput m sm (rtl t) (ins[t])) :
    spec.legal ins ∧
    rtlPortOutputs sm rtl ins = m.run m.init ins ∧
    spec.allows ins (rtlPortOutputs sm rtl ins) := by
  have hb := bridge_theorem spec m sm assm rtl ins h_refines h_assm_ok h_inputs h_reset
    (fun t ht => h_update_bounded t (Nat.lt_of_lt_of_le ht h_depth) ht)
    (fun t ht => h_output_bounded t (Nat.lt_of_lt_of_le ht h_depth) ht)
  exact ⟨hb.1, hb.2.1, hb.2.2.2⟩

/-! ## 7. Liveness: Design-Independent No-Hang Theorem (Section III.F) -/

/-- State trajectory on an infinite clock stream `ins : Nat → In`. -/
def DesignModel.streamState {St In Out : Type}
    (m : DesignModel St In Out) (s₀ : St) (ins : Nat → In) : Nat → St
  | 0     => s₀
  | t + 1 => m.step (m.streamState s₀ ins t) (ins t)

theorem DesignModel.streamState_shift {St In Out : Type}
    (m : DesignModel St In Out) (s₀ : St) (ins : Nat → In) (a b : Nat) :
    m.streamState s₀ ins (a + b) =
      m.streamState (m.streamState s₀ ins a) (fun k => ins (a + k)) b := by
  induction b with
  | zero => simp [DesignModel.streamState]
  | succ b ih =>
    simp [DesignModel.streamState, ih]

/-- **Design-Independent No-Hang Theorem (Section III.F)**:
    Every accepted operation eventually finishes (`work = 0`) if:
      1. `h_noninc`: no step increases the remaining work measure `work : St → Nat`;
      2. `h_dec`: every `progress` step strictly reduces `work`;
      3. `h_rtl_prog`: under fair neighbours, whenever `work > 0`, some progress step fires
         within `latencyBound + 1` clocks;
      4. `h_track`: the RTL state tracks the design-faithful model clock-by-clock. -/
theorem no_hang_theorem {RtlSt St In Out : Type}
    (m            : DesignModel St In Out)
    (sm           : SignalMap RtlSt St In Out)
    (work         : St → Nat)
    (progress     : St → In → Bool)
    (latencyBound : Nat)
    (rtl          : Nat → RtlSt)
    (ins          : Nat → In)
    (h_noninc     : ∀ s i, work (m.step s i) ≤ work s)
    (h_dec        : ∀ s i, progress s i = true → work (m.step s i) < work s)
    (h_track      : ∀ t, sm.extract (rtl t) = m.streamState (sm.extract (rtl 0)) ins t)
    (h_fair_prog  : ∀ t, work (m.streamState (sm.extract (rtl 0)) ins t) > 0 →
                      ∃ d ≤ latencyBound,
                        progress (m.streamState (sm.extract (rtl 0)) ins (t + d)) (ins (t + d)) = true) :
    ∃ t ≤ work (sm.extract (rtl 0)) * (latencyBound + 1),
      work (sm.extract (rtl t)) = 0 := by
  have mono : ∀ s₀ (f : Nat → In) (k : Nat),
      work (m.streamState s₀ f k) ≤ work s₀ := by
    intro s₀ f k
    induction k with
    | zero => exact Nat.le_refl _
    | succ k ih =>
      exact Nat.le_trans (h_noninc (m.streamState s₀ f k) (f k)) ih
  suffices ∀ w t₀, work (m.streamState (sm.extract (rtl 0)) ins t₀) ≤ w →
      ∃ dt ≤ w * (latencyBound + 1),
        work (m.streamState (sm.extract (rtl 0)) ins (t₀ + dt)) = 0 by
    obtain ⟨dt, hdt_le, hdt_zero⟩ := this (work (sm.extract (rtl 0))) 0 (Nat.le_refl _)
    refine ⟨dt, hdt_le, ?_⟩
    rw [h_track dt]
    simpa using hdt_zero
  intro w
  induction w with
  | zero =>
    intro t₀ hw
    refine ⟨0, Nat.zero_le _, ?_⟩
    simpa using Nat.eq_zero_of_le_zero hw
  | succ w ih =>
    intro t₀ hw
    by_cases hzero : work (m.streamState (sm.extract (rtl 0)) ins t₀) = 0
    · exact ⟨0, Nat.zero_le _, by simpa using hzero⟩
    · have hpos : work (m.streamState (sm.extract (rtl 0)) ins t₀) > 0 :=
        Nat.pos_of_ne_zero hzero
      obtain ⟨d, hd_le, hprog⟩ := h_fair_prog t₀ hpos
      let t₁ := t₀ + d + 1
      have h_at_d : work (m.streamState (sm.extract (rtl 0)) ins (t₀ + d)) ≤ w + 1 := by
        rw [m.streamState_shift _ _ t₀ d]
        exact Nat.le_trans (mono _ _ d) hw
      have h_after_prog : work (m.streamState (sm.extract (rtl 0)) ins t₁) ≤ w := by
        have hlt := h_dec (m.streamState (sm.extract (rtl 0)) ins (t₀ + d)) (ins (t₀ + d)) hprog
        have hstep : m.streamState (sm.extract (rtl 0)) ins t₁ =
            m.step (m.streamState (sm.extract (rtl 0)) ins (t₀ + d)) (ins (t₀ + d)) := rfl
        rw [hstep]
        omega
      obtain ⟨dt₂, hdt₂_le, hdt₂_zero⟩ := ih t₁ h_after_prog
      refine ⟨d + 1 + dt₂, ?_, ?_⟩
      · calc d + 1 + dt₂
            ≤ (latencyBound + 1) + w * (latencyBound + 1) := by omega
          _ = (w + 1) * (latencyBound + 1) := by rw [Nat.succ_mul, Nat.add_comm]
      · have hassoc : t₀ + (d + 1 + dt₂) = t₁ + dt₂ := by omega
        rw [hassoc]
        exact hdt₂_zero

/-! ## 8. Mechanical Obligation and SystemVerilog Generator IR (Section III.C) -/

/-- Kind of obligation emitted from a proved Lean model. -/
inductive ObligationKind where
  | reset
  | update
  | output
  | action
  | assume
  | liveness
  | cover
  deriving Repr, DecidableEq

def ObligationKind.toString : ObligationKind → String
  | .reset    => "reset"
  | .update   => "update"
  | .output   => "output"
  | .action   => "action"
  | .assume   => "assume"
  | .liveness => "liveness"
  | .cover    => "cover"

/-- One formal obligation declared by a proved Lean block model.
    `svExpr` is synthesized directly from the proved Lean model functions over
    signal-map identifiers, never from the RTL. -/
structure ObligationSpec where
  moduleName    : String
  id            : String
  kind          : ObligationKind
  targetSignal  : String
  description   : String
  svCond        : String
  requiredDepth : Option Nat := none
  byConstInCfg  : Option String := none
  deriving Repr

/-- Port declaration in the signal map, used by the Port Inventory and Empty-Box safeguards. -/
inductive PortDir where
  | input
  | output
  deriving Repr, DecidableEq

structure PortDecl where
  name  : String
  dir   : PortDir
  width : String
  deriving Repr

/-- Block-level formal verification package exported by Lean to the mechanical SVA generator. -/
structure BlockFormalPkg where
  moduleName   : String
  params       : List (String × String)
  ports        : List PortDecl
  stateSignals : List (String × String)   -- (model/RTL state signal, SV width)
  wires        : List (String × String × String) -- (wire name, width, SV rhs from Lean model)
  obligations  : List ObligationSpec
  deriving Repr

end Cons64Formal
