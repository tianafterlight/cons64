# Compositional formal verification (AssertALL)

`formal/` applies the AssertALL flow ([Zeng and Swanson, arXiv:2612.32439v1](https://arxiv.org/abs/2612.32439v1))
to all six modules in `rtl/`. Each block has a pure functional specification
and a clocked design-faithful model in Lean 4, a machine-checked proof that
the model refines the specification, and mechanical SystemVerilog assertions
(SVAs) generated from the proved Lean model rather than from the RTL.
SymbiYosys and Bitwuzla check each local per-clock obligation on the
unmodified Verilog in `rtl/`. A design-independent bridge theorem proved in
Lean composes those local checks into a block-level port guarantee.

## Setting up

Lean 4 (via `elan`), Yosys, SymbiYosys (`sby`), Bitwuzla, Icarus Verilog,
and Verilator:

```bash
brew install elan-init yosys sby bitwuzla icarus-verilog verilator
elan default stable
```

## Running

```bash
make formal
```

This compiles `formal/lean` with `lake build`, audits the Lean sources for
`sorry`, exports the obligation manifest from the compiled Lean binary,
generates the SystemVerilog checkers and SymbiYosys tasks under
`formal/generated/`, proves or bounded-checks every module on `rtl/*.v`,
runs all five link safeguards, and writes `formal/ledger.json`.

To run the generated formal suite against all 44 broken hardware copies in
`verif/mutants.py` (43 functional mutants plus `predictor-never-fires`):

```bash
make formal-mutants
```

`formal/run_formal.py` takes options for partial runs:

| Option | Purpose |
|---|---|
| `--module NAME ...` | check only the named RTL modules |
| `--jobs N` | parallel SymbiYosys workers |
| `--skip-tv` | skip the 6,000-vector translation validation pass |
| `--mutants` | run formal fault detection across `verif/mutants.py` |
| `--mutant-names NAME ...` | test only specific mutants with `--mutants` |

## What Lean proves

All Lean files live in `formal/lean/Cons64Formal/` and build with zero
`sorry`s using only Lean's standard axioms (`AxiomAudit.lean`).

| File | Contents and key theorems |
|---|---|
| `Bridge.lean` | `FunctionalSpec` (with "no promise" on illegal inputs), `DesignModel`, `Refines`, `InputAssumptions`, `SignalMap`, per-clock `SvaReset` / `SvaUpdate` / `SvaOutput` obligations, `compose_subunit`, `bridge_theorem`, `bounded_bridge_theorem`, and `no_hang_theorem` |
| `Defs.lean` | 64-bit tagged `Word` (`ofBitVec_toBitVec`, `toBitVec_ofBitVec`), tags, opcodes, special registers, trap causes |
| `Stride.lean` | 21-stream stride predictor: disjoint PC/write/GC stream slots (`stream_partition_disjoint`), semispace confinement (`stride_fire_same_semispace`, `strideInv_step`), `stride_refines_spec`, `stride_bridge` |
| `Cache.lean` | Set-associative write-back cache level: inductive per-set tag uniqueness and refill victim isolation (`cacheCoherenceInv_step`), active transaction work countdown (`cache_active_progress_decreases`), `cache_refines_spec`, `cache_bridge` |
| `Memsys.lean` | Ideal one-cycle heap (`ideal_read_after_write`, `memsys_ideal_refines_spec`), backing-RAM countdown (`ram_busy_countdown`), and a proof that L1's one-hot write mask is never all-ones for `LINE_WORDS >= 2` (`l1_one_hot_not_all_ones`, discharging the single waived bin in `verif/waivers.py`) |
| `Gc.lean` | Cheney and Baker collector: disjoint bottom-copy and top-allocation regions across concurrent and post-concurrent phases (`gcSafetyInv_step`, `gc_regions_never_collide`), even cell alignment, Baker pacing inequality (`gc_pacing_bound_after_alloc`), mutator write-watch (`gc_dirty_suppresses_writeback`), copy/scan work decrease, `gc_refines_spec`, `gc_bridge` |
| `Core.lean` | Dual-world tagged core: permanent `NIL` in both worlds' `r0` (`r0NilInv_step`), pointer unforgeability across ALU/immediate/code ops (`core_alu_imm_never_forges_pointer`), documented interrupt and fault priority (`core_fault_priority_hierarchy`), Baker read barrier (`core_read_barrier_blocks_old_space`), `XCHG` lock (`core_xchg_holds_mem_lock`), `core_refines_spec`, `core_bridge` |
| `Top.lean` | Multiprocessor top-level rules: single-port mutual exclusion and GC priority (`top_single_port_mutex`), two-write cell creation atomicity (`top_two_write_cell_atomic`), inductive `XCHG` lock exclusivity across cores (`top_xchg_atomic_lock`, `top_xchg_lock_exclusivity_inductive`), GC stop-the-world park barrier (`top_gc_starts_only_when_all_parked`), `gc_wish` precaution analysis (`top_wish_implies_not_all_parked`), `sec_map` memory protection (`top_sec_map_blocks_normal_world`), global stop (`top_global_stop_holds_all`), `top_refines_spec`, `top_bridge` |

## Model-checking status on `rtl/`

The generator (`formal/generate_sva.py`) reads the obligation manifest from
`lake exe cons64formal manifest` and fails if any obligation has no generated
check or constant-tie entry. Across the six modules there are 70 correctness
obligations, 7 port-only input assumptions, and 17 non-vacuity covers:

| Module | Mode | Correctness obligations | Port assumptions | Covers reached | Status |
|---|---|---|---|---|---|
| `cons64_stride` | unbounded k-induction (depth 14) | 9 | 0 | 3 / 3 | Proven |
| `cons64_cache` | BMC (depth 14) | 13 | 2 | 3 / 3 | Clean to depth 14 |
| `cons64_memsys` | BMC (depth 14) | 9 | 1 | 2 / 2 | Clean to depth 14 |
| `cons64_gc` | BMC (depth 36, cover 60) | 11 + 1 by construction | 3 | 3 / 3 | Clean to depth 36 |
| `cons64_core` | BMC (depth 12) | 16 | 1 | 3 / 3 | Clean to depth 12 |
| `cons64_top` | BMC (depth 14, `NCPU=2`) | 11 | 0 | 3 / 3 | Clean to depth 14 |
| Total | | 69 SVAs + 1 constant tie | 7 | 17 / 17 | 0 failed / missing |

The one obligation true by construction is `gc_const_core_stall_tied_zero`:
`cons64_top.v` ties `cons64_gc`'s `core_stall` input to `1'b0` because
`bump_any` already masks out `~c_stall`.

## Safeguards on the link between Lean and Verilog

`formal/safeguards.py` implements the five checks from Table I of the
AssertALL paper:

| Safeguard | What it checks in `cons64` |
|---|---|
| Obligation ledger | Reads every task verdict from SymbiYosys and writes `formal/ledger.json` with SHA-256 hashes of `rtl/*.v`, `rtl/cons64_defs.vh`, and `formal/generated/*`. Bounded obligations are recorded with their reached depth for `bounded_bridge_theorem`. |
| Empty-box guard | Compiles each `<mod>_assumptions.sv` against an empty stand-in module containing only `<mod>`'s ports under both `iverilog -g2012` and `verilator --lint-only -DFORMAL --assert`, so no assumption can read an internal RTL net. |
| Port inventory | Parses the port headers of `rtl/cons64_*.v` and checks exact agreement with the Lean signal maps and output coverage. |
| Over-constraint check | Verifies that only the port-only assumption modules constrain inputs and that all 17 traffic and operation covers are reached. |
| Translation validation | Runs `cons64formal eval-tv 6000` in Lean and compares Lean's own `DesignModel` outputs and the generated SVA monitor against Icarus Verilog across 6,000 pseudo-random clock vectors (6,000 / 6,000 matched, 0 SVA failures). |

Every `<mod>_assumptions.sv` also has an `AS_ASSERT` parameter, and
`formal/generated/<mod>_bind.sv` binds it in `assert` form for cluster and
system simulation. Within formal verification itself, `cons64_memsys` asserts
the downstream `d_ack -> d_req` assumptions of L1, L2, and L3, and
`cons64_top` asserts `cons64_gc`'s `start -> idle` rule and `cons64_core`'s
stalled `rom_q` stability rule.

## Mutation detection

`make formal-mutants` runs the generated formal checks against all 43
functional mutants in `verif/mutants.py` plus `predictor-never-fires`:

| Suite | Mutants detected | Notes |
|---|---|---|
| Random cocotb model comparison (`verif/mutants.py`) | 42 of 43 functional (plus 2 via coverage loss) | Misses `xchg-without-lock` on value comparison because random programs do not collide on one shared lock cell |
| AssertALL generated SVAs (`make formal-mutants`) | 44 of 44 (100%) | Catches all 43 functional mutants, including `xchg-without-lock` on `cons64_top` and `memory-opens-secure-cells` under `SEC_CHECK=2`, plus `predictor-never-fires` on `cons64_stride` |

## Findings from writing the Lean specifications

Writing the machine-checked specifications and proofs turned up four concrete
points about the design and its documentation:

1. **Post-concurrent heap layout in `cons64_gc.v`.** When a background
   collection ends (`G_DONE -> G_IDLE`), `amode` clears to `0` while
   `atop_off` keeps the downward pointer left by concurrent allocations. New
   cells then grow upward from `free_off` toward `atop_off`, and `atop_off`
   returns to `HALFA` only at the next flip. Lean rejected an initial draft
   invariant (`amode = false -> atop_off = HALFA`) at `G_DONE`, forcing the
   true regional invariant (`scan_off <= free_off <= atop_off <= HALFA`, with
   `used = free_off + (HALFA - atop_off) <= HALFA` at the next flip).
2. **The `gc_wish` precaution in `cons64_top.v`.** `docs/ARCHITECTURE.md`
   notes that two attempts to write a test depending on `wish_any` did not
   produce one. `Top.lean` (`top_wish_implies_not_all_parked`) proves why
   `!wish_any` inside `start_now` (`cons64_top.v` line 225) is logically
   redundant: any core with `gc_wish = 1` (`state == S_GCIDLE`) already has
   `parked = 0` and `gc_start = 0`, so `all_parked` is already `0`. The place
   where `!wish_any` is active is line 235 (`C_IDLE` latching `cinit` into
   `C_STOP`), where it prevents another core from asserting `hold` on the
   exact clock `gc_idle` rises and trapping the `S_GCIDLE` core in `S_EXEC`
   before it can re-issue `gc_start`.
3. **Why one `cons` waited 20,341 cycles under `GC_EAGER` (Roadmap #10).**
   Even with `gc_last` round-robin turn-taking and `wish_any`, finishing a
   collection does not reserve a cell for the core that waited in `S_GCIDLE`.
   Under `GC_EAGER=1`, `gc_want` re-asserts on the first idle cycle after
   `G_DONE` whenever at least one cell was freed, parking non-winning cores
   again; once roots finish (`gc_go`), whichever core wins `rr` at the shared
   memory port can consume the freed space before the core that originally
   waited gets its first `mem_alloc` write accepted. Bounding allocation wait
   requires reserving one cell per waiting core across flips (or serving
   `S_GCIDLE` retries ahead of fresh allocations).
4. **Special-register fault cause in `docs/ARCHITECTURE.md`.** The special
   register table marks `cause`, `ulive`, `cpu`, and `ncpu` read-only and
   `boot`, `kick`, and `wait` write-only without naming the fault cause when
   secure code violates direction. `Core.lean` records the exact RTL rule:
   `MFS` on `9..11` and `MTS` on `1, 6, 7, 8` raise `CAUSE_ILLEGAL` (cause 3),
   checked before operand tag checks.

## Limits and trusted parts

- **Bounded checks.** `cons64_stride` is proved for unbounded time by
  k-induction. The remaining five modules are checked by bounded model
  checking at reduced address and cache sizes (`AW=5, PCW=6, NCPU=1..2`, depths
  12 to 36), and their bridge guarantee holds up to those depths via
  `bounded_bridge_theorem`.
- **Trusted base.** As in Section VI of the AssertALL paper, the end-to-end
  guarantee trusts the top-level functional specifications in Lean,
  `formal/signal_maps.json`, the Python generator (mitigated by 6,000-vector
  translation validation), and Yosys / SymbiYosys / Bitwuzla.
- **Reset.** Formal checks apply synchronous `rst` at cycle 0 and check all
  reachable transitions thereafter.
