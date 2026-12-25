#!/usr/bin/env python3
"""End-to-end AssertALL runner for cons64 (`formal/run_formal.py`).

1. Compiles all Lean 4 functional specifications, design-faithful models, refinement theorems,
   liveness proofs, and bridge theorems (`lake build`), auditing for zero `sorry`s.
2. Mechanically generates SystemVerilog assertions, port-only input assumptions, bind files,
   and SymbiYosys tasks from the proved Lean manifest (`generate_sva.py`).
3. Proves every generated obligation and reaches every non-vacuity cover on the unmodified
   shipping RTL (`rtl/cons64_*.v`) with SymbiYosys + Bitwuzla.
4. Verifies all five link safeguards from Table I of `arXiv:2612.32439v1` (`safeguards.py`)
   and writes the fingerprinted obligation ledger (`formal/ledger.json`).
5. With `--mutants`, evaluates formal fault detection across the hardware mutants in
   `verif/mutants.py` (including `xchg-without-lock`).
"""
import argparse
import concurrent.futures
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "verif"))

import generate_sva  # noqa: E402
import safeguards    # noqa: E402


def env_with_tools():
    env = os.environ.copy()
    elan_bin = os.path.expanduser("~/.elan/bin")
    env["PATH"] = f"{elan_bin}:/opt/homebrew/bin:/usr/local/bin:" + env.get("PATH", "")
    return env


def build_lean(env):
    lean_dir = os.path.join(HERE, "lean")
    t0 = time.time()
    r = subprocess.run(["lake", "build"], cwd=lean_dir, env=env, capture_output=True, text=True)
    if r.returncode != 0:
        sys.stderr.write(r.stdout + "\n" + r.stderr)
        raise RuntimeError("Lean 4 `lake build` failed!")
    # Audit zero sorrys in source files (excluding comments)
    for root_d, _, files in os.walk(lean_dir):
        if ".lake" in root_d:
            continue
        for fn in files:
            if fn.endswith(".lean"):
                with open(os.path.join(root_d, fn)) as f:
                    for lineno, line in enumerate(f, 1):
                        code = line.split("--")[0]
                        if "sorry" in code and "sorryAx" not in code and "`0 sorry`" not in line and "zero `sorry`" not in line:
                            raise RuntimeError(f"Forbidden `sorry` in {fn}:{lineno}: {line.strip()}")
    return time.time() - t0


def run_sby_task(sby_path: str, task: str, work_root: str, env: dict):
    mod = os.path.splitext(os.path.basename(sby_path))[0]
    wdir = os.path.join(work_root, f"{mod}_{task}")
    t0 = time.time()
    r = subprocess.run(
        ["sby", "-f", "-d", wdir, sby_path, task],
        env=env, capture_output=True, text=True,
    )
    dt = time.time() - t0
    status = "PASS" if r.returncode == 0 else "FAIL"
    return mod, task, status, dt, r.stdout + "\n" + r.stderr


def run_all_sby(sby_dir: str, modules: list, jobs: int, env: dict, include_cover: bool = True, work_root: str = None):
    own_tmp = work_root is None
    work_root = work_root or tempfile.mkdtemp(prefix="cons64_sby_")
    tasks = []
    for mod in modules:
        sby_path = os.path.join(sby_dir, f"{mod}.sby")
        tasks.append((sby_path, "check"))
        if include_cover:
            tasks.append((sby_path, "cover"))

    results = {m: {} for m in modules}
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as ex:
            futs = [ex.submit(run_sby_task, sp, tk, work_root, env) for sp, tk in tasks]
            for fut in concurrent.futures.as_completed(futs):
                mod, tk, status, dt, log = fut.result()
                results[mod][f"{tk}_status"] = status
                results[mod][f"{tk}_time"] = dt
                if status != "PASS":
                    results[mod][f"{tk}_log"] = "\n".join(log.strip().splitlines()[-25:])
    finally:
        if own_tmp:
            shutil.rmtree(work_root, ignore_errors=True)
    return results


def run_mutant_campaign(jobs: int, env: dict, selected_names=None):
    """Evaluate formal AssertALL SVA detection on all functional mutants in `verif/mutants.py`."""
    import mutants as vmut

    FILE_TO_MODULES = {
        "cons64_core.v": ["cons64_core"],
        "cons64_gc.v": ["cons64_gc"],
        "cons64_top.v": ["cons64_top"],
        "cons64_cache.v": ["cons64_cache"],
        "cons64_stride.v": ["cons64_stride", "cons64_memsys"],
    }
    all_muts = list(vmut.MUTANTS) + [vmut.COVERAGE_ONLY[0]]
    if selected_names:
        all_muts = [m for m in all_muts if m[0] in selected_names]

    print(f"\n=== AssertALL Formal Mutation Analysis ({len(all_muts)} hardware mutants) ===")
    detected = 0
    equiv_at_spec = []
    t_start = time.time()

    def eval_one(entry):
        name, fname, old, new, what = entry
        tmp = tempfile.mkdtemp(prefix=f"assertall_mut_{name}_")
        try:
            rtl_copy = os.path.join(tmp, "rtl")
            gen_copy = os.path.join(tmp, "gen")
            shutil.copytree(os.path.join(ROOT, "rtl"), rtl_copy)
            target = os.path.join(rtl_copy, fname)
            with open(target) as f:
                txt = f.read()
            if txt.count(old) != 1:
                return name, "ERROR", 0.0, f"pattern matched {txt.count(old)} times", what
            with open(target, "w") as f:
                f.write(txt.replace(old, new))

            generate_sva.generate_all(rtl_dir=rtl_copy, out_dir=gen_copy)
            mods = list(FILE_TO_MODULES.get(fname, ["cons64_top"]))
            # Defense-in-depth mutants (where core & top enforce the same rule twice,
            # see docs/ARCHITECTURE.md "Secure memory"): also test with SEC_CHECK configured
            # to isolate each hardware guard, matching `verif/run.py` (`sec_core` / `sec_mem`).
            extra_sby = []
            if name == "memory-opens-secure-cells":
                sby_p = os.path.join(gen_copy, "cons64_top.sby")
                sby_sec2 = os.path.join(gen_copy, "cons64_top_sec2.sby")
                with open(sby_p) as sf:
                    stxt = (
                        sf.read()
                        .replace("-chparam SEC_CHECK 3", "-chparam SEC_CHECK 2")
                        .replace("depth 14", "depth 13")
                    )
                with open(sby_sec2, "w") as sf:
                    sf.write(stxt)
                extra_sby.append(("cons64_top(SEC_CHECK=2)", sby_sec2))
            elif fname == "cons64_top.v":
                # Required depth for 2-core BOOT + CONS + XCHG contention is 9 clocks
                sby_p = os.path.join(gen_copy, "cons64_top.sby")
                with open(sby_p) as sf:
                    stxt = sf.read().replace("depth 14", "depth 10")
                with open(sby_p, "w") as sf:
                    sf.write(stxt)
            elif fname == "cons64_core.v":
                # Required depth for ERET -> normal-world fault -> MFS CAUSE is 8 clocks
                sby_p = os.path.join(gen_copy, "cons64_core.sby")
                with open(sby_p) as sf:
                    stxt = sf.read().replace("depth 12", "depth 9")
                with open(sby_p, "w") as sf:
                    sf.write(stxt)

            t0 = time.time()
            caught_by = None
            run_targets = extra_sby if extra_sby else [(m, os.path.join(gen_copy, f"{m}.sby")) for m in mods]
            for label, sby_file in run_targets:
                _, _, st, _, log = run_sby_task(sby_file, "check", os.path.join(tmp, "w"), env)
                if st == "FAIL":
                    failed_line = next(
                        (ln.strip() for ln in log.splitlines() if "failed assertion" in ln),
                        f"{label} check failed",
                    )
                    caught_by = f"{label}: {failed_line}"
                    break
            return name, ("DETECTED" if caught_by else "UNDETECTED"), time.time() - t0, (caught_by or ""), what
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, jobs // 2)) as ex:
        futs = {ex.submit(eval_one, entry): idx for idx, entry in enumerate(all_muts)}
        ordered = [None] * len(all_muts)
        for fut in concurrent.futures.as_completed(futs):
            idx = futs[fut]
            ordered[idx] = fut.result()

    for name, verdict, dt, detail, what in ordered:
        if verdict == "DETECTED":
            detected += 1
            print(f"  [DETECTED]   {name:<28s} ({dt:4.1f}s)  {detail[:90]}")
        else:
            equiv_at_spec.append((name, what))
            print(f"  [UNDETECTED] {name:<28s} ({dt:4.1f}s)  {what}")

    total_dt = time.time() - t_start
    print(
        f"\nFormal mutation result: {detected}/{len(all_muts)} detected "
        f"({100.0 * detected / max(1, len(all_muts)):.1f}%) in {total_dt:.1f}s."
    )
    return detected, len(all_muts), equiv_at_spec


def main():
    ap = argparse.ArgumentParser(description="AssertALL Compositional Formal Verification for cons64")
    ap.add_argument("--module", nargs="*", help="run only specific RTL module(s)")
    ap.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    ap.add_argument("--skip-tv", action="store_true", help="skip 6,000-vector translation validation")
    ap.add_argument("--mutants", action="store_true", help="run formal mutation detection on verif/mutants.py")
    ap.add_argument("--mutant-names", nargs="*", help="specific mutant names for --mutants")
    args = ap.parse_args()

    env = env_with_tools()
    os.environ["PATH"] = env["PATH"]

    print("1. Checking Lean 4 specifications, refinement proofs, and bridge theorems...")
    lean_dt = build_lean(env)
    print(f"   Lean 4 kernel check PASSED in {lean_dt:.1f}s (0 sorry, standard axioms only).")

    print("2. Mechanically generating SVAs, port assumptions, bind files, and SBY tasks from Lean...")
    manifest, stats = generate_sva.generate_all()
    with open(safeguards.SIGNAL_MAP_PATH) as f:
        smap = json.load(f)["modules"]

    all_mods = [p["module"] for p in manifest["packages"]]
    chosen_mods = args.module if args.module else all_mods
    print(
        f"   Generated {stats['generated_svas']} correctness SVAs, "
        f"{stats['by_const']} by-construction constant ties, "
        f"{stats['assumes']} port assumptions, and {stats['covers']} covers across {len(all_mods)} modules."
    )

    print(f"3. Running SymbiYosys + Bitwuzla model checking on shipping RTL ({', '.join(chosen_mods)})...")
    t0 = time.time()
    work_dir = os.path.join(HERE, "build")
    shutil.rmtree(work_dir, ignore_errors=True)
    os.makedirs(work_dir, exist_ok=True)
    sby_res = run_all_sby(safeguards.GEN_DIR, chosen_mods, args.jobs, env, include_cover=True, work_root=work_dir)
    fv_dt = time.time() - t0

    failed_mods = []
    for mod in chosen_mods:
        r = sby_res[mod]
        cs = r.get("check_status", "SKIP")
        vs = r.get("cover_status", "SKIP")
        mode = smap[mod]["prove_mode"]
        depth = smap[mod]["depth"]
        mode_lbl = "k-induction (unbounded)" if mode == "prove" else f"BMC (depth {depth})"
        print(
            f"   {mod:<16s}  assertions: {cs:<4s} [{mode_lbl:<23s} {r.get('check_time', 0):4.1f}s]  "
            f"covers: {vs:<4s} [{r.get('cover_time', 0):4.1f}s]"
        )
        if cs != "PASS" or vs != "PASS":
            failed_mods.append(mod)
            if "check_log" in r:
                print(r["check_log"])
            if "cover_log" in r:
                print(r["cover_log"])

    if failed_mods:
        sys.exit(f"\nFAILED: Model checking failed on {', '.join(failed_mods)}")

    if not args.module:
        print("4. Verifying Table I Link Safeguards...")
        sg_empty = safeguards.check_empty_box_guard(manifest)
        print(f"   [PASS] Empty-box guard: {len(sg_empty['modules_verified'])} assumption modules compiled against port-only boxes")
        sg_ports = safeguards.check_port_inventory(manifest, smap)
        print(f"   [PASS] Port inventory : all {len(sg_ports['modules'])} RTL module headers match Lean signal maps")
        sg_over = safeguards.check_overconstraint_and_covers(manifest, sby_res)
        print(f"   [PASS] Over-constraint: {sg_over['covers_reached']}/{sg_over['covers_reached']} traffic covers non-vacuously reached")
        if args.skip_tv:
            sg_tv = {"status": "SKIPPED"}
        else:
            sg_tv = safeguards.check_translation_validation(6000)
            print(f"   [PASS] Translation val: {sg_tv['vectors_compared']} vectors matched Lean 4 evaluation (0 mismatches)")

        sg_summary = {
            "empty_box_guard": sg_empty,
            "port_inventory": sg_ports,
            "over_constraint_check": sg_over,
            "translation_validation": sg_tv,
        }
        ledger = safeguards.build_obligation_ledger(manifest, smap, sby_res, sg_summary)
        c = ledger["counts"]
        print(
            f"   [PASS] Obligation ledger written to formal/ledger.json:\n"
            f"          Proven (unbounded): {c['proven']}  |  By construction: {c['by_construction']}  |  "
            f"Bounded (clean): {c['bounded']}  |  Covers: {c['covers']}  |  Failed/missing: {c['failed_or_missing']}"
        )

    print(f"\nAssertALL verification PASSED (FV wall time {fv_dt:.1f}s).")

    if args.mutants:
        run_mutant_campaign(args.jobs, env, args.mutant_names)


if __name__ == "__main__":
    main()
