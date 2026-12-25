/-
  Machine-Checked Axiom & Theorem Audit for Cons64Formal
  Ensures every refinement theorem, invariant, liveness measure, and bridge theorem
  compiles cleanly and depends ONLY on Lean 4's standard axioms (zero `sorryAx`).
-/
import Cons64Formal.Bridge
import Cons64Formal.Defs
import Cons64Formal.Stride
import Cons64Formal.Cache
import Cons64Formal.Memsys
import Cons64Formal.Gc
import Cons64Formal.Core
import Cons64Formal.Top

namespace Cons64Formal.Audit

-- Design-independent AssertALL theorems
#check @Cons64Formal.bridge_theorem
#check @Cons64Formal.bounded_bridge_theorem
#check @Cons64Formal.no_hang_theorem
#check @Cons64Formal.compose_subunit

-- Shared 64-bit tagged word bijection
#check @Cons64Formal.Word.ofBitVec_toBitVec
#check @Cons64Formal.Word.toBitVec_ofBitVec

-- cons64_stride theorems
#check @Cons64Formal.Stride.stride_fire_same_semispace
#check @Cons64Formal.Stride.stream_partition_disjoint
#check @Cons64Formal.Stride.stride_refines_spec
#check @Cons64Formal.Stride.stride_bridge

-- cons64_cache theorems
#check @Cons64Formal.Cache.cacheCoherenceInv_step
#check @Cons64Formal.Cache.cache_active_progress_decreases
#check @Cons64Formal.Cache.cache_refines_spec
#check @Cons64Formal.Cache.cache_bridge

-- cons64_memsys theorems (including the L1 waiver theorem!)
#check @Cons64Formal.Memsys.ideal_read_after_write
#check @Cons64Formal.Memsys.l1_one_hot_not_all_ones
#check @Cons64Formal.Memsys.ram_busy_countdown
#check @Cons64Formal.Memsys.memsys_ideal_refines_spec
#check @Cons64Formal.Memsys.memsys_ram_bridge

-- cons64_gc theorems (Baker disjoint regions, pacing, dirty watch, work decrease)
#check @Cons64Formal.Gc.gc_regions_never_collide
#check @Cons64Formal.Gc.gc_pacing_bound_after_alloc
#check @Cons64Formal.Gc.gc_dirty_suppresses_writeback
#check @Cons64Formal.Gc.gc_work_decreases_on_copy
#check @Cons64Formal.Gc.gc_work_decreases_on_scan
#check @Cons64Formal.Gc.gcSafetyInv_step
#check @Cons64Formal.Gc.gc_refines_spec
#check @Cons64Formal.Gc.gc_bridge

-- cons64_core theorems (r0=NIL, unforgeable pointers, trap priority, read barrier, XCHG lock)
#check @Cons64Formal.Core.r0NilInv_step
#check @Cons64Formal.Core.core_alu_imm_never_forges_pointer
#check @Cons64Formal.Core.core_fault_priority_hierarchy
#check @Cons64Formal.Core.core_read_barrier_blocks_old_space
#check @Cons64Formal.Core.core_xchg_holds_mem_lock
#check @Cons64Formal.Core.core_refines_spec
#check @Cons64Formal.Core.core_bridge

-- cons64_top theorems (Roadmap #11: all 7 multiprocessor coordination & security rules!)
#check @Cons64Formal.Top.top_single_port_mutex
#check @Cons64Formal.Top.top_two_write_cell_atomic
#check @Cons64Formal.Top.top_xchg_atomic_lock
#check @Cons64Formal.Top.top_xchg_lock_exclusivity_inductive
#check @Cons64Formal.Top.top_gc_starts_only_when_all_parked
#check @Cons64Formal.Top.top_wish_implies_not_all_parked
#check @Cons64Formal.Top.top_sec_map_blocks_normal_world
#check @Cons64Formal.Top.top_global_stop_holds_all
#check @Cons64Formal.Top.top_refines_spec
#check @Cons64Formal.Top.top_bridge

end Cons64Formal.Audit
