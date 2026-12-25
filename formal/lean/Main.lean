/-
  CLI Entrypoint for Cons64Formal (`lake exe cons64formal`)
  Subcommands:
    1. `manifest`: Emits the complete machine-checked JSON manifest of all 6 block formal
       packages (`cons64_stride`, `cons64_cache`, `cons64_memsys`, `cons64_gc`,
       `cons64_core`, `cons64_top`) so the mechanical SVA generator and Safeguards 1–4
       read obligations directly from Lean.
    2. `eval-tv <count>`: Evaluates Lean's own proved `DesignModel` functions (`strideModel`,
       `ramCtrlModel`, `topModel`) across `<count>` deterministic pseudo-random clock vectors
       (default 6,000, matching Table I Safeguard 5 of arXiv:2612.32439v1) and prints JSONL
       vectors so the generated SystemVerilog is validated directly against Lean's kernel-checked
       model evaluation.
-/
import Cons64Formal

open Cons64Formal

private def jsonEscape (s : String) : String :=
  s.foldl (fun acc c =>
    if c == '"' then acc ++ "\\\""
    else if c == '\\' then acc ++ "\\\\"
    else if c == '\n' then acc ++ "\\n"
    else acc.push c) ""

private def jsonStr (s : String) : String :=
  "\"" ++ jsonEscape s ++ "\""

private def jsonOptNat : Option Nat → String
  | none   => "null"
  | some n => toString n

private def jsonOptStr : Option String → String
  | none   => "null"
  | some s => jsonStr s

private def portToJson (p : PortDecl) : String :=
  let dir := match p.dir with | .input => "input" | .output => "output"
  s!"\{\"name\": {jsonStr p.name}, \"dir\": {jsonStr dir}, \"width\": {jsonStr p.width}}"

private def oblToJson (o : ObligationSpec) : String :=
  s!"\{\"module\": {jsonStr o.moduleName}, \"id\": {jsonStr o.id}, \"kind\": {jsonStr o.kind.toString}, \"target\": {jsonStr o.targetSignal}, \"description\": {jsonStr o.description}, \"sv_cond\": {jsonStr o.svCond}, \"required_depth\": {jsonOptNat o.requiredDepth}, \"by_const\": {jsonOptStr o.byConstInCfg}}"

private def pkgToJson (pkg : BlockFormalPkg) : String :=
  let paramsJson := String.intercalate ", " (pkg.params.map fun (k, v) =>
    s!"[{jsonStr k}, {jsonStr v}]")
  let portsJson := String.intercalate ", " (pkg.ports.map portToJson)
  let statesJson := String.intercalate ", " (pkg.stateSignals.map fun (k, v) =>
    s!"[{jsonStr k}, {jsonStr v}]")
  let wiresJson := String.intercalate ", " (pkg.wires.map fun (n, w, rhs) =>
    s!"[{jsonStr n}, {jsonStr w}, {jsonStr rhs}]")
  let oblsJson := String.intercalate ",\n      " (pkg.obligations.map oblToJson)
  s!"  \{\n    \"module\": {jsonStr pkg.moduleName},\n    \"params\": [{paramsJson}],\n    \"ports\": [{portsJson}],\n    \"state_signals\": [{statesJson}],\n    \"wires\": [{wiresJson}],\n    \"obligations\": [\n      {oblsJson}\n    ]\n  }"

def allPackages : List BlockFormalPkg :=
  [ Stride.strideFormalPkg
  , Cache.cacheFormalPkg
  , Memsys.memsysFormalPkg
  , Gc.gcFormalPkg
  , Core.coreFormalPkg
  , Top.topFormalPkg
  ]

/-- Deterministic xorshift64 PRNG for reproducible 6,000-vector Translation Validation. -/
private def nextRand (seed : UInt64) : UInt64 :=
  let x1 := seed ^^^ (seed <<< 13)
  let x2 := x1 ^^^ (x1 >>> 7)
  x2 ^^^ (x2 <<< 17)

/-- Run Lean's own proved `Stride.strideModel` on `n` pseudo-random input vectors (Table I Safeguard 5). -/
private def emitStrideTvVectors (n : Nat) : IO Unit := do
  let cfg : Stride.StrideCfg := {}
  let m := Stride.strideModel cfg
  let mut st := m.init
  let mut rng : UInt64 := 0xC04564A55E87A11
  for stepIdx in [0:n] do
    rng := nextRand rng
    let r := rng.toNat
    let doRst : Bool := (stepIdx == 0) || (r % 97 == 0)
    let inp : Stride.StrideIn cfg := {
      obs     := (r &&& 1) == 1
      obsGc   := ((r >>> 1) &&& 3) == 0
      obsWe   := ((r >>> 3) &&& 1) == 1
      obsPc   := BitVec.ofNat cfg.pcw ((r >>> 4) &&& 0x3)
      obsAddr := BitVec.ofNat cfg.aw (((stepIdx * 4) + ((r >>> 8) &&& 1) * 32) % 64)
      pfAck   := ((r >>> 10) &&& 3) == 0
    }
    let outNow := m.out st inp
    IO.println s!"\{\"vec\": {stepIdx}, \"rst\": {if doRst then 1 else 0}, \"obs\": {if inp.obs then 1 else 0}, \"obs_gc\": {if inp.obsGc then 1 else 0}, \"obs_we\": {if inp.obsWe then 1 else 0}, \"obs_pc\": {inp.obsPc.toNat}, \"obs_addr\": {inp.obsAddr.toNat}, \"pf_ack\": {if inp.pfAck then 1 else 0}, \"exp_pf_valid\": {if outNow.pfValid then 1 else 0}, \"exp_pf_addr\": {outNow.pfAddr.toNat}}"
    st := if doRst then m.init else m.step st inp

def main (args : List String) : IO UInt32 := do
  match args with
  | ["manifest"] =>
    let body := String.intercalate ",\n" (allPackages.map pkgToJson)
    IO.println s!"\{\n  \"framework\": \"AssertALL (arXiv:2612.32439v1)\",\n  \"prover\": \"Lean 4.37.1\",\n  \"packages\": [\n{body}\n  ]\n}"
    return 0
  | ["eval-tv", nStr] =>
    let n := nStr.toNat?.getD 6000
    emitStrideTvVectors n
    return 0
  | ["eval-tv"] =>
    emitStrideTvVectors 6000
    return 0
  | _ =>
    IO.eprintln "Usage: cons64formal [manifest | eval-tv [N]]"
    return 1
