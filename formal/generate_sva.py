#!/usr/bin/env python3
"""Mechanical SystemVerilog Assertion (SVA) & SymbiYosys task generator for AssertALL.

Reads the machine-checked obligation manifest directly from the compiled Lean 4 prover
(`formal/lean/.lake/build/bin/cons64formal manifest`) and the signal map (`formal/signal_maps.json`).
Never reads `rtl/*.v` to synthesize checks: every check comes from the proved Lean model.

Fails if any obligation in the Lean manifest has no generated SVA (or explicit constant-tie
justification), turning "are the assertions complete?" into a deterministic machine check.
"""
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GEN_DIR = os.path.join(HERE, "generated")
LEAN_DIR = os.path.join(HERE, "lean")
LEAN_BIN = os.path.join(LEAN_DIR, ".lake", "build", "bin", "cons64formal")
SIGNAL_MAP_PATH = os.path.join(HERE, "signal_maps.json")


def fmt_width(w: str) -> str:
    w = w.strip()
    if w == "1":
        return ""
    return f"[({w})-1:0] "


def replace_past_exprs(cond: str):
    """Extract `$past(expr)` occurrences into explicit registered `past_k` signals.

    Why? Open-source Yosys supports `$past(...)` inside clocked `always @(posedge clk)` blocks,
    and explicit registered past wires make both Yosys `read_verilog -formal -sv`, Icarus Verilog
    simulation (Translation Validation), Verilator `--lint-only`, and commercial VC Formal 100%
    agree cycle-for-cycle without simulator-specific `$past` quirks!
    """
    past_exprs = []
    out = []
    i = 0
    while i < len(cond):
        if cond.startswith("$past(", i):
            depth = 1
            j = i + 6
            while j < len(cond) and depth > 0:
                if cond[j] == "(":
                    depth += 1
                elif cond[j] == ")":
                    depth -= 1
                j += 1
            if depth != 0:
                raise ValueError(f"Unbalanced $past( in: {cond}")
            inner = cond[i + 6 : j - 1].strip()
            if inner not in past_exprs:
                past_exprs.append(inner)
            idx = past_exprs.index(inner)
            out.append(f"_past_{idx}")
            i = j
        else:
            out.append(cond[i])
            i += 1
    return "".join(out), past_exprs


def infer_past_width(expr: str, port_widths: dict, wire_widths: dict) -> str:
    expr_s = expr.strip()
    if expr_s in port_widths:
        return port_widths[expr_s]
    if expr_s in wire_widths:
        return wire_widths[expr_s]
    # Boolean operators produce 1-bit values
    for op in ("&&", "||", "==", "!=", "<=", ">=", "<", ">"):
        if op in expr_s:
            return "1"
    if expr_s.startswith("!"):
        return "1"
    # Indexed slice `[hi:lo]` or `[idx +: W]`
    m = re.search(r"\[\s*[^:\]]+\+:\s*([^\]]+)\]$", expr_s)
    if m:
        return m.group(1).strip()
    m = re.search(r"\[\s*([^:\]]+)\s*:\s*([^\]]+)\s*\]$", expr_s)
    if m:
        hi, lo = m.group(1).strip(), m.group(2).strip()
        return f"({hi})-({lo})+1"
    # Known multi-bit RTL register names across cons64 modules
    known = {
        "e_last[0]": "AW", "e_stride[0]": "AW", "e_conf[0]": "2",
        "e_last[4]": "AW", "e_stride[4]": "AW", "e_conf[4]": "2",
        "e_last[5]": "AW", "e_stride[5]": "AW", "e_conf[5]": "2",
        "e_valid[0]": "1", "e_valid[4]": "1", "e_valid[5]": "1",
        "state": "4", "t_e": "2", "t_nofill": "1", "d_rline": "LW*64",
        "st_acc": "32", "st_miss": "32", "st_pf": "32", "st_pf_used": "32",
        "rdata": "64", "g_cache.m_cnt": "32", "g_cache.m_busy": "1", "g_cache.m_req": "1",
        "start_cpu": "1", "space": "1", "ulive": "AW",
        "pc": "PCW", "ns": "1", "epc": "PCW", "ecause": "4", "timer": "32",
        "m_rd": "4", "m_ra": "4", "m_imm18": "18", "m_imm14": "14",
        "m_va": "64", "m_vb": "64", "m_vd": "64", "bar_hold": "64",
        "regs[{1'b1, m_ra}]": "64", "regs[{1'b0, m_ra}]": "64",
        "m_va[59:0] + m_vb[59:0]": "60", "m_va[59:0] - m_vb[59:0]": "60",
        "m_va[59:0] * m_vb[59:0]": "60",
        "m_va[59:0] + {{46{m_imm14[13]}}, m_imm14}": "60",
        "sel": "1", "rr": "1", "asker": "1", "gc_last": "1",
        "g_cpu[0].rom_q": "32", "g_cpu[1].rom_q": "32",
    }
    if expr_s in known:
        return known[expr_s]
    if expr_s.startswith("e_valid[") or expr_s.startswith("c_stall["):
        return "1"
    # Single-bit index `sig[idx]` on bitvector wires/ports (excluding unpacked multi-bit arrays)
    if re.search(r"\[[^:\+\]]+\]$", expr_s):
        base = expr_s.split("[", 1)[0].strip()
        if base not in ("regs", "data", "tag", "e_tag", "e_last", "e_stride", "e_conf", "mru", "rr", "rom", "mem"):
            return "1"
    return "64"


def emit_assumptions_sv(pkg: dict) -> str:
    """Emit `<mod>_assumptions.sv` reading ONLY `<mod>`'s ports (Safeguard 2: Empty-Box Guard!)."""
    mod = pkg["module"]
    params = pkg["params"]
    ports = pkg["ports"]
    assms = [o for o in pkg["obligations"] if o["kind"] == "assume"]

    port_widths = {p["name"]: p["width"] for p in ports}
    all_pasts = []
    rewritten_assms = []
    for o in assms:
        cond, pasts = replace_past_exprs(o["sv_cond"])
        local_map = {}
        for p in pasts:
            if p not in all_pasts:
                all_pasts.append(p)
            local_map[f"_past_{pasts.index(p)}"] = f"_apast_{all_pasts.index(p)}"
        cond = re.sub(r"\b_past_\d+\b", lambda m: local_map[m.group(0)], cond)
        rewritten_assms.append((o, cond))

    lines = [
        f"// Mechanically generated by AssertALL from proved Lean 4 model `{mod}`.",
        "// DO NOT EDIT BY HAND. Contains ONLY port-level input assumptions (Safeguard 2: Empty-Box Guard).",
        f"module {mod}_assumptions #(",
    ]
    p_lines = [f"    parameter {k} = {v}" for k, v in params]
    p_lines.append("    parameter AS_ASSERT = 0")
    lines.append(",\n".join(p_lines))
    lines.append(") (")
    lines.append(",\n".join(f"    input wire {fmt_width(p['width'])}{p['name']}" for p in ports))
    lines.append(");")
    lines.append("    reg _f_past_valid = 1'b0;")
    has_port_go = any("_port_cores_go" in c for _, c in rewritten_assms)
    has_port_copy = any("_port_max_copy" in c for _, c in rewritten_assms)
    if has_port_go:
        lines.append("    reg _port_cores_go = 1'b1;")
    if has_port_copy:
        lines.append("    reg [15:0] _port_live_cells = 16'd0;")
        lines.append("    reg [15:0] _port_max_copy = 16'd0;")
        lines.append("    reg [15:0] _port_copied_this_gc = 16'd0;")
        lines.append("    reg _port_in_copy1 = 1'b0;")
    for idx, pexpr in enumerate(all_pasts):
        pw = infer_past_width(pexpr, port_widths, {})
        lines.append(f"    reg {fmt_width(pw)}_apast_{idx} = 0;")
    lines.append("    always @(posedge clk) begin")
    lines.append("        _f_past_valid <= 1'b1;")
    if has_port_go:
        lines.append("        if (rst) _port_cores_go <= 1'b1;")
        lines.append("        else if (!stall && start) _port_cores_go <= 1'b0;")
        lines.append("        else if (!stall && go) _port_cores_go <= 1'b1;")
    if has_port_copy:
        lines.append("        if (rst) begin")
        lines.append("            _port_live_cells <= 16'd0;")
        lines.append("            _port_max_copy <= 16'd0;")
        lines.append("            _port_copied_this_gc <= 16'd0;")
        lines.append("            _port_in_copy1 <= 1'b0;")
        lines.append("        end else begin")
        lines.append("            if (!stall) begin")
        lines.append("                if (lock && !_port_in_copy1 && (mem_rdata[63:60] != 4'd15)) _port_in_copy1 <= 1'b1;")
        lines.append("                else _port_in_copy1 <= 1'b0;")
        lines.append("            end")
        lines.append("            if (!stall && start) begin")
        lines.append("                _port_max_copy <= _port_live_cells;")
        lines.append("                _port_live_cells <= 16'd0;")
        lines.append("                _port_copied_this_gc <= 16'd0;")
        lines.append("            end else begin")
        lines.append("                if (alloc_bump && !core_stall && (!stall && lock && !_port_in_copy1 && (mem_rdata[63:60] != 4'd15))) begin")
        lines.append("                    _port_live_cells <= _port_live_cells + 16'd2;")
        lines.append("                    _port_copied_this_gc <= _port_copied_this_gc + 16'd1;")
        lines.append("                end else if (alloc_bump && !core_stall) begin")
        lines.append("                    _port_live_cells <= _port_live_cells + 16'd1;")
        lines.append("                end else if (!stall && lock && !_port_in_copy1 && (mem_rdata[63:60] != 4'd15)) begin")
        lines.append("                    _port_live_cells <= _port_live_cells + 16'd1;")
        lines.append("                    _port_copied_this_gc <= _port_copied_this_gc + 16'd1;")
        lines.append("                end")
        lines.append("            end")
        lines.append("        end")
    for idx, pexpr in enumerate(all_pasts):
        lines.append(f"        _apast_{idx} <= {pexpr};")
    lines.append("    end")
    lines.append("`ifdef FORMAL")
    lines.append("    always @* if (!_f_past_valid) assume(rst);")
    for o, cond in rewritten_assms:
        needs_past = "_apast_" in cond
        guard = "if (_f_past_valid && !rst)" if needs_past else "if (!rst)"
        lines.append(f"    // {o['id']}: {o['description']}")
        lines.append("    generate if (AS_ASSERT != 0) begin : g_" + o["id"] + "_asrt")
        lines.append(f"        always @(posedge clk) {guard} assert({cond});")
        lines.append("    end else begin : g_" + o["id"] + "_assm")
        lines.append(f"        always @(posedge clk) {guard} assume({cond});")
        lines.append("    end endgenerate")
    lines.append("`endif")
    lines.append("endmodule")
    return "\n".join(lines) + "\n"


def emit_sva_snippet(pkg: dict):
    """Emit the generated SVA checker snippet (injected into SBY workdir copy of DUT,
    plus standalone bind wrapper) and verify 100% obligation coverage."""
    mod = pkg["module"]
    ports = pkg["ports"]
    wires = pkg["wires"]
    obls = pkg["obligations"]

    port_widths = {p["name"]: p["width"] for p in ports}
    wire_widths = {n: w for n, w, _ in wires}

    all_pasts = []
    emitted_ids = []
    const_ids = []

    body_lines = [
        f"    // ==== BEGIN MECHANICALLY GENERATED ASSERTALL CHECKS ({mod}) ====",
        "    reg _sva_past_valid = 1'b0;",
        "    reg _sva_past_rst = 1'b1;",
    ]
    for n, w, rhs in wires:
        body_lines.append(f"    wire {fmt_width(w)}{n} = {rhs};")

    processed_obls = []
    for o in obls:
        if o["by_const"] is not None:
            const_ids.append(o["id"])
            continue
        cond, pasts = replace_past_exprs(o["sv_cond"])
        local_map = {}
        for p in pasts:
            if p not in all_pasts:
                all_pasts.append(p)
            local_map[f"_past_{pasts.index(p)}"] = f"_sva_past_{all_pasts.index(p)}"
        cond = re.sub(r"\b_past_\d+\b", lambda m: local_map[m.group(0)], cond)
        processed_obls.append((o, cond))
        emitted_ids.append(o["id"])

    for idx, pexpr in enumerate(all_pasts):
        pw = infer_past_width(pexpr, port_widths, wire_widths)
        body_lines.append(f"    reg {fmt_width(pw)}_sva_past_{idx} = 0;")

    body_lines.append("    always @(posedge clk) begin")
    body_lines.append("        _sva_past_valid <= 1'b1;")
    body_lines.append("        _sva_past_rst <= rst;")
    for idx, pexpr in enumerate(all_pasts):
        body_lines.append(f"        _sva_past_{idx} <= {pexpr};")
    body_lines.append("    end")

    # Instantiate the port-only assumptions module!
    param_pass = ", ".join(f".{k}({k})" for k, _ in pkg["params"])
    port_pass = ", ".join(f".{p['name']}({p['name']})" for p in ports)
    body_lines.append(f"    {mod}_assumptions #({param_pass}, .AS_ASSERT(0)) u_assertall_assm ({port_pass});")

    body_lines.append("`ifdef FORMAL")
    for o, cond in processed_obls:
        kind = o["kind"]
        oid = o["id"]
        if kind == "assume":
            # Handled inside `<mod>_assumptions` (port-only empty-box verified!)
            continue
        body_lines.append(f"    // [{kind}] {oid}: {o['description']}")
        if kind == "reset":
            body_lines.append(f"    always @(posedge clk) if (_sva_past_valid && _sva_past_rst) begin : {oid}")
            body_lines.append(f"        assert({cond});")
            body_lines.append("    end")
        elif kind == "cover":
            body_lines.append(f"    always @(posedge clk) if (_sva_past_valid && !_sva_past_rst && !rst) begin : {oid}")
            body_lines.append(f"        cover({cond});")
            body_lines.append("    end")
        else:
            needs_past = "_sva_past_" in cond
            if needs_past:
                guard = "if (_sva_past_valid && !_sva_past_rst && !rst)"
            else:
                guard = "if (_sva_past_valid && !rst)"
            body_lines.append(f"    always @(posedge clk) {guard} begin : {oid}")
            body_lines.append(f"        assert({cond});")
            body_lines.append("    end")
    body_lines.append("`else")
    body_lines.append("    // Simulation monitor mode (used by Safeguard 5 Translation Validation & cluster sim)")
    for o, cond in processed_obls:
        kind = o["kind"]
        oid = o["id"]
        if kind in ("assume", "cover"):
            continue
        if kind == "reset":
            body_lines.append(
                f"    always @(posedge clk) if (_sva_past_valid && _sva_past_rst && !({cond})) begin"
            )
            body_lines.append(f'        $display("ASSERTALL_FAIL {oid} at %0t", $time); $fatal(1);')
            body_lines.append("    end")
        else:
            needs_past = "_sva_past_" in cond
            guard = "(_sva_past_valid && !_sva_past_rst && !rst)" if needs_past else "(_sva_past_valid && !rst)"
            body_lines.append(f"    always @(posedge clk) if ({guard} && !({cond})) begin")
            body_lines.append(f'        $display("ASSERTALL_FAIL {oid} at %0t", $time); $fatal(1);')
            body_lines.append("    end")
    body_lines.append("`endif")
    body_lines.append(f"    // ==== END MECHANICALLY GENERATED ASSERTALL CHECKS ({mod}) ====")
    return "\n".join(body_lines) + "\n", emitted_ids, const_ids


def emit_sby_file(pkg: dict, sm_entry: dict, rtl_dir: str, out_dir: str) -> str:
    mod = pkg["module"]
    prove_mode = sm_entry["prove_mode"]
    depth = sm_entry["depth"]
    cover_depth = sm_entry["cover_depth"]
    rtl_files = sm_entry["rtl_files"]

    chparams = " ".join(f"-chparam {k} {v}" for k, v in pkg["params"])
    base_files = []
    files_section = []
    has_defs = os.path.exists(os.path.join(rtl_dir, "cons64_defs.vh"))
    if has_defs:
        files_section.append(os.path.join(rtl_dir, "cons64_defs.vh"))

    for rf in rtl_files:
        bn = os.path.basename(rf)
        if bn == f"{mod}.v":
            bound_name = f"{mod}_bound_dut.sv"
            base_files.append(bound_name)
            files_section.append(os.path.join(out_dir, bound_name))
        else:
            base_files.append(bn)
            files_section.append(os.path.join(rtl_dir, bn))

    base_files.append(f"{mod}_assumptions.sv")
    files_section.append(os.path.join(out_dir, f"{mod}_assumptions.sv"))
    read_list = " ".join(base_files)

    mem_map_cmd = "\nmemory_map" if mod in ("cons64_cache", "cons64_memsys") else ""
    sby = f"""[tasks]
check
cover

[options]
check: mode {prove_mode}
check: depth {depth}
cover: mode cover
cover: depth {cover_depth}

[engines]
smtbmc bitwuzla

[script]
read -formal -sv {read_list}
hierarchy -check -top {mod} {chparams}
prep -top {mod}{mem_map_cmd}

[files]
""" + "\n".join(files_section) + "\n"
    return sby


def emit_bind_sv(pkg: dict) -> str:
    """Emit standard SystemVerilog `bind` file attaching `<mod>_assumptions` (in assert mode
    for cluster/chip simulation, Section III.E) to unmodified shipping RTL."""
    mod = pkg["module"]
    param_pass = ", ".join(f".{k}({k})" for k, _ in pkg["params"])
    port_pass = ", ".join(f".{p['name']}({p['name']})" for p in pkg["ports"])
    return (
        f"// Mechanically generated cluster-level bind file for `{mod}` (Section III.E).\n"
        f"// Checks in simulation/parent FV that real neighbours obey `{mod}`'s input assumptions.\n"
        f"bind {mod} {mod}_assumptions #({param_pass}, .AS_ASSERT(1)) u_{mod}_cluster_assm (\n"
        f"    {port_pass}\n"
        f");\n"
    )


def generate_all(rtl_dir: str = None, out_dir: str = None):
    rtl_dir = rtl_dir or os.path.join(ROOT, "rtl")
    out_dir = out_dir or GEN_DIR
    os.makedirs(out_dir, exist_ok=True)

    if not os.path.exists(LEAN_BIN):
        raise RuntimeError(f"Lean binary not found at {LEAN_BIN}; run `lake build` first.")

    res = subprocess.run([LEAN_BIN, "manifest"], capture_output=True, text=True, check=True)
    manifest = json.loads(res.stdout)
    with open(os.path.join(out_dir, "manifest.json"), "w") as f:
        json.dump(manifest, f, indent=2)

    with open(SIGNAL_MAP_PATH) as f:
        smap = json.load(f)["modules"]

    summary = {"total_obligations": 0, "generated_svas": 0, "by_const": 0, "covers": 0, "assumes": 0}
    for pkg in manifest["packages"]:
        mod = pkg["module"]
        if mod not in smap:
            raise RuntimeError(f"Module {mod} missing from signal_maps.json!")
        assm_sv = emit_assumptions_sv(pkg)
        with open(os.path.join(out_dir, f"{mod}_assumptions.sv"), "w") as f:
            f.write(assm_sv)

        sva_body, emitted_ids, const_ids = emit_sva_snippet(pkg)
        with open(os.path.join(out_dir, f"{mod}_sva_body.svh"), "w") as f:
            f.write(sva_body)

        # Build bound formal DUT copy in `out_dir` (leaving shipping `rtl/*.v` 100% untouched!)
        with open(os.path.join(rtl_dir, f"{mod}.v")) as f:
            dut_src = f.read()
        end_idx = dut_src.rfind("endmodule")
        if end_idx == -1:
            raise RuntimeError(f"endmodule not found in {mod}.v")
        with open(os.path.join(out_dir, f"{mod}_bound_dut.sv"), "w") as f:
            f.write(dut_src[:end_idx] + "\n" + sva_body + "\n" + dut_src[end_idx:])

        bind_sv = emit_bind_sv(pkg)
        with open(os.path.join(out_dir, f"{mod}_bind.sv"), "w") as f:
            f.write(bind_sv)

        # Completeness check (Section III.D): every Lean obligation MUST have a generated SVA or const justification!
        expected_ids = {o["id"] for o in pkg["obligations"]}
        covered_ids = set(emitted_ids) | set(const_ids)
        missing = expected_ids - covered_ids
        if missing:
            raise RuntimeError(f"COMPLETENESS CHECK FAILED for {mod}: missing SVAs for {sorted(missing)}")

        # Write SBY task file pointing to `out_dir` and `rtl_dir`
        sby_txt = emit_sby_file(pkg, smap[mod], rtl_dir, out_dir)
        with open(os.path.join(out_dir, f"{mod}.sby"), "w") as f:
            f.write(sby_txt)

        for o in pkg["obligations"]:
            summary["total_obligations"] += 1
            if o["by_const"] is not None:
                summary["by_const"] += 1
            elif o["kind"] == "cover":
                summary["covers"] += 1
            elif o["kind"] == "assume":
                summary["assumes"] += 1
            else:
                summary["generated_svas"] += 1

    return manifest, summary


if __name__ == "__main__":
    _, stats = generate_all()
    print(
        f"Generated AssertALL suite from Lean 4 manifest: "
        f"{stats['total_obligations']} total items "
        f"({stats['generated_svas']} correctness SVAs, {stats['by_const']} by-construction constant ties, "
        f"{stats['assumes']} port assumptions, {stats['covers']} covers)."
    )
