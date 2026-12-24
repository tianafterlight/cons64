# Related work

This page compares each part of cons64 with what has been published, to
answer one question: is any of it new?

**No single mechanism in cons64 is new.** Each one has a published ancestor,
most of them from 1978 to 2010. Three *combinations* of mechanisms turned up
no prior paper in the search described [below](#how-the-search-was-done).
That is not proof that they are new, and none of the three has been
evaluated well enough here to claim as a result. They are listed under
[Combinations with no paper found](#combinations-with-no-paper-found).

The search was run on 23 December 2026 by an AI model through public
indexes. A paper marked † had its abstract read during the search. For
every other paper only the title, authors, year and DOI were confirmed, and
the sentence describing it comes from the model's memory of the paper. No
full text was read. Check a description against the paper before relying on
it.

## Part by part

| What cons64 does | Closest prior work | New? |
|---|---|---|
| Tagged words; pointers that cannot be forged | SCHEME-79 (1981), Symbolics 3600 (1985), SPUR (1986), CHERI (2014) | No |
| Copying collector built as hardware | Cheney (1970), Meyer (2005), Bacon et al. (2012) | No |
| Background collection with a read barrier in the load path | Baker (1978), Click et al. (2005), Meyer (2006) | No |
| Several processors sharing one collector | Preußer et al. (2010), Horvath and Meyer (2010), Bacon et al. (2014) | No |
| cdr-chasing, so a list ends up at consecutive addresses | Moon (1984), Courts (1988), Wilson et al. (1991), Chilimbi and Larus (1998) | No |
| A predictor that fetches ahead of a list walk | Roth et al. (1998), Roth and Sohi (1999), Ebrahimi et al. (2009) | No |
| A secure world enforced by a tag on each cell | Dhawan et al. (2015), Song et al. (2016), Weiser et al. (2019) | No |
| Lockstep reference model, coverage plan, mutants | Fine and Ziv (2003), Bailey (2009), Kabylkas et al. (2021) | Standard practice |
| Placed and routed with open tools in SKY130 | Hesham et al. (2021) and many others | Routine |

## Tagged words and Lisp processors

- Steele and Sussman, *Design of a LISP-based microprocessor*, Communications
  of the ACM, 1980. [doi:10.1145/359024.359031](https://doi.org/10.1145/359024.359031).
  Typed pointers interpreted directly by hardware.
- Sussman, Holloway, Steele and Bell, *Scheme-79 — Lisp on a Chip*, Computer,
  1981. [doi:10.1109/c-m.1981.220524](https://doi.org/10.1109/c-m.1981.220524).
  A single chip with tagged words and a garbage collector in microcode.
- Moon, *Architecture of the Symbolics 3600*, ISCA 1985.
  [doi:10.1145/327070.327133](https://doi.org/10.1145/327070.327133); and
  Moon, *Symbolics Architecture*, Computer, 1987.
  [doi:10.1109/mc.1987.1663356](https://doi.org/10.1109/mc.1987.1663356).
  Tag checks in parallel with the operation, and hardware help for the
  collector.
- *Design Decisions in SPUR*, Computer, 1986.
  [doi:10.1109/mc.1986.1663096](https://doi.org/10.1109/mc.1986.1663096).
  A RISC processor with tag bits for Lisp, built for a multiprocessor
  workstation. This is the nearest ancestor of "register machine with tags,
  several processors".
- Woodruff et al., *The CHERI capability model: Revisiting RISC in an age of
  risk*, ISCA 2014.
  [doi:10.1109/isca.2014.6853201](https://doi.org/10.1109/isca.2014.6853201).
  A tag bit per word marks pointers that only privileged operations can
  create. cons64's "only `CONS` makes a pointer" is the same idea in a much
  simpler form, with no bounds or permissions.
- Kim et al., *Typed Architectures*, ASPLOS 2017.
  [doi:10.1145/3037697.3037726](https://doi.org/10.1145/3037697.3037726); and
  Anderson et al., *Checked Load: Architectural support for JavaScript
  type-checking on mobile processors*, HPCA 2011.
  [doi:10.1109/hpca.2011.5749748](https://doi.org/10.1109/hpca.2011.5749748).
  Type tags checked by the processor for scripting languages on modern
  cores.
- Jero et al., *TAG: Tagged Architecture Guide*, ACM Computing Surveys, 2022.
  [doi:10.1145/3533704](https://doi.org/10.1145/3533704). A survey of tagged
  architectures; the place to start for anything this page missed.

## Collectors in hardware

- Cheney, *A nonrecursive list compacting algorithm*, Communications of the
  ACM, 1970. [doi:10.1145/362790.362798](https://doi.org/10.1145/362790.362798).
  The copying algorithm cons64's collector implements.
- Nilsen and Schmidt, *Cost-effective object space management for
  hardware-assisted real-time garbage collection*, ACM LOPLAS, 1992.
  [doi:10.1145/161494.161508](https://doi.org/10.1145/161494.161508); and
  Schmidt and Nilsen, *Performance of a hardware-assisted real-time garbage
  collector*, ASPLOS 1994. †
  [doi:10.1145/195473.195504](https://doi.org/10.1145/195473.195504).
  A collector placed in the memory system, with bounded times for
  allocating and for reading an object. Putting the collector behind the
  memory port, as cons64 does, goes back at least this far.
- Meyer, *A novel processor architecture with exact tag-free pointers*, IEEE
  Micro, 2004. [doi:10.1109/mm.2004.2](https://doi.org/10.1109/mm.2004.2);
  and Meyer, *An On-Chip Garbage Collection Coprocessor for Embedded
  Real-Time Systems*, RTCSA 2005. †
  [doi:10.1109/rtcsa.2005.25](https://doi.org/10.1109/rtcsa.2005.25).
  A collector coprocessor beside a pipelined RISC processor on one FPGA,
  with pauses under 500 clock cycles.
- Stanchina and Meyer, *Exploiting the efficiency of generational algorithms
  for hardware-supported real-time garbage collection*, SAC 2007.
  [doi:10.1145/1244002.1244161](https://doi.org/10.1145/1244002.1244161).
  Generations on the same system. cons64 has no generations.
- Wright, Seidl and Wolczko, *An object-aware memory architecture*, Science
  of Computer Programming, 2006.
  [doi:10.1016/j.scico.2006.02.007](https://doi.org/10.1016/j.scico.2006.02.007);
  and Joao, Mutlu and Patt, *Flexible reference-counting-based hardware
  acceleration for garbage collection*, ISCA 2009.
  [doi:10.1145/1555754.1555806](https://doi.org/10.1145/1555754.1555806).
  Hardware that helps a software collector instead of replacing it.
- Bacon, Cheng and Shukla, *And then there were none: a stall-free real-time
  garbage collector for reconfigurable hardware*, PLDI 2012. †
  [doi:10.1145/2254064.2254068](https://doi.org/10.1145/2254064.2254068).
  Presented as the first complete collector in hardware. It is concurrent
  and never stalls the program for a cycle. cons64's collector does stall
  the program, briefly, at the start of a collection and at each barrier
  hit, so on this measure it is behind work from 2012.
- Maas, Asanović and Kubiatowicz, *A Hardware Accelerator for Tracing Garbage
  Collection*, ISCA 2018. †
  [doi:10.1109/isca.2018.00022](https://doi.org/10.1109/isca.2018.00022).
  A collector unit beside a RISC-V core, in RTL, running Java benchmarks
  under Linux on FPGAs. It reports 4.2 times the marking speed of an
  in-order core at 18.5% of its area. This is the standard of evaluation a
  paper on cons64 would be held to.
- Jang et al., *Charon: Specialized Near-Memory Processing Architecture for
  Clearing Dead Objects in Memory*, MICRO 2019.
  [doi:10.1145/3352460.3358297](https://doi.org/10.1145/3352460.3358297).
  Collection moved next to the memory.
- Naylor and Runciman, *The Reduceron reconfigured and re-evaluated*, Journal
  of Functional Programming, 2012.
  [doi:10.1017/s0956796812000214](https://doi.org/10.1017/s0956796812000214);
  Ramsay and Stewart, *Heron: Modern Hardware Graph Reduction*, IFL 2023.
  [doi:10.1145/3652561.3652564](https://doi.org/10.1145/3652561.3652564); and
  Ramsay and Stewart, *Cloaca: A Concurrent Hardware Garbage Collector for
  Non-strict Functional Languages*, Haskell Symposium 2024. †
  [doi:10.1145/3677999.3678277](https://doi.org/10.1145/3677999.3678277).
  Processors built for a functional language, on FPGA. Cloaca adds a
  concurrent hardware collector to Heron and checks three of its invariants
  with property-based testing. This is the closest recent project to cons64
  as a whole: a language-specific processor with its own concurrent
  hardware collector.
- Cai, *Garbage Collection Across the Stack: From Software to Near-Memory
  Acceleration*, thesis, Australian National University, 2026.
  [doi:10.25911/x52k-9w47](https://doi.org/10.25911/x52k-9w47). Found late
  in the search and not read; listed because it is recent and on the topic.

## Collecting while the program runs

- Baker, *List processing in real time on a serial computer*, Communications
  of the ACM, 1978.
  [doi:10.1145/359460.359470](https://doi.org/10.1145/359460.359470). The
  read barrier, the rule that the program only ever sees the new space, and
  tying the collector's progress to allocation. cons64's background
  collector is this algorithm in hardware.
- Click, Tene and Wolf, *The pauseless GC algorithm*, VEE 2005. †
  [doi:10.1145/1064979.1064988](https://doi.org/10.1145/1064979.1064988).
  A custom processor with a read barrier instruction, for a concurrent
  compacting collector.
- Meyer, *A true hardware read barrier*, ISMM 2006. †
  [doi:10.1145/1133956.1133959](https://doi.org/10.1145/1133956.1133959).
  Read barrier checking and fault handling built into a processor pipeline,
  about 20 clock cycles per fault on average. This is the same mechanism as
  cons64's check on every word `car` and `cdr` load, published twenty years
  earlier and evaluated for real-time bounds.

## Several processors on one collector

- Preußer, Reichel and Spallek, *An Embedded GC Module with Support for
  Multiple Mutators and Weak References*, ARCS 2010.
  [doi:10.1007/978-3-642-11950-7_4](https://doi.org/10.1007/978-3-642-11950-7_4).
  A hardware collector serving more than one running program.
- Horvath and Meyer, *Fine-Grained Parallel Compacting Garbage Collection
  through Hardware-Supported Synchronization*, ICPP Workshops 2010. †
  [doi:10.1109/icppw.2010.28](https://doi.org/10.1109/icppw.2010.28).
  A Cheney-based collector whose coprocessor itself has several cores.
  cons64 has one collector; it does not collect in parallel.
- Schoeberl and Puffitsch, *Non-blocking object copy for real-time garbage
  collection*, JTRES 2008.
  [doi:10.1145/1434790.1434802](https://doi.org/10.1145/1434790.1434802); and
  Puffitsch, *Hard real-time garbage collection for a Java chip
  multi-processor*, JTRES 2011.
  [doi:10.1145/2043910.2043921](https://doi.org/10.1145/2043910.2043921).
  Collection on a multiprocessor built for Java, with hardware help for
  copying.
- Bacon, Cheng and Shukla, *Parallel real-time garbage collection of
  multiple heaps in reconfigurable hardware*, ISMM 2014. †
  [doi:10.1145/2602988.2602996](https://doi.org/10.1145/2602988.2602996).
  Several connected heaps collected in hardware without stalling.

## Copy order and locality

- Moon, *Garbage collection in a large LISP system*, LFP 1984.
  [doi:10.1145/800055.802040](https://doi.org/10.1145/800055.802040). Copy
  order that follows list structure. cons64's cdr-chasing comes from here.
- Courts, *Improving locality of reference in a garbage-collecting memory
  management system*, Communications of the ACM, 1988.
  [doi:10.1145/48529.48536](https://doi.org/10.1145/48529.48536).
- Wilson, Lam and Moher, *Effective "static-graph" reorganization to improve
  locality in garbage-collected systems*, PLDI 1991.
  [doi:10.1145/113445.113461](https://doi.org/10.1145/113445.113461); and
  *Caching considerations for generational garbage collection*, LFP 1992.
  [doi:10.1145/141471.141500](https://doi.org/10.1145/141471.141500).
- Chilimbi and Larus, *Using generational garbage collection to implement
  cache-conscious data placement*, ISMM 1998.
  [doi:10.1145/286860.286865](https://doi.org/10.1145/286860.286865).
- Huang et al., *The garbage collection advantage: improving program
  locality*, OOPSLA 2004.
  [doi:10.1145/1028976.1028983](https://doi.org/10.1145/1028976.1028983).

All of these let the collector choose where objects go so that the program
misses the cache less often.

## Fetching ahead of a list walk

- Roth, Moshovos and Sohi, *Dependence based prefetching for linked data
  structures*, ASPLOS 1998.
  [doi:10.1145/291069.291034](https://doi.org/10.1145/291069.291034).
- Roth and Sohi, *Effective jump-pointer prefetching for linked data
  structures*, ISCA 1999.
  [doi:10.1109/isca.1999.765944](https://doi.org/10.1109/isca.1999.765944).
- Ebrahimi, Mutlu and Patt, *Techniques for bandwidth-efficient prefetching
  of linked data structures in hybrid prefetching systems*, HPCA 2009.
  [doi:10.1109/hpca.2009.4798232](https://doi.org/10.1109/hpca.2009.4798232).
- Cher, Hosking and Vijaykumar, *Software prefetching for mark-sweep garbage
  collection: hardware analysis and software redesign*, ASPLOS 2004.
  [doi:10.1145/1024393.1024417](https://doi.org/10.1145/1024393.1024417).

The first three fetch ahead by following pointers, which works on a list
wherever its cells are. cons64's predictor is simpler: it only learns a
constant step, so it depends on the collector having put the cells in
order. Predicting a constant step for each instruction is standard; the
papers that introduced it were not looked up in this search.

## A secure world enforced by tags

- Dhawan et al., *Architectural Support for Software-Defined Metadata
  Processing*, ASPLOS 2015.
  [doi:10.1145/2694344.2694383](https://doi.org/10.1145/2694344.2694383).
- Song et al., *HDFI: Hardware-Assisted Data-Flow Isolation*, IEEE S&P 2016.
  [doi:10.1109/sp.2016.9](https://doi.org/10.1109/sp.2016.9).
- Weiser et al., *TIMBER-V: Tag-Isolated Memory Bringing Fine-grained
  Enclaves to RISC-V*, NDSS 2019. †
  [doi:10.14722/ndss.2019.23068](https://doi.org/10.14722/ndss.2019.23068).
  Isolated execution environments enforced by tags on memory words. This
  is the direct ancestor of cons64's secure cells, and it has what cons64
  lacks: a stated threat model and an evaluation.
- Xia et al., *CHERIvoke: Characterising Pointer Revocation using CHERI
  Capabilities for Temporal Memory Safety*, MICRO 2019.
  [doi:10.1145/3352460.3358288](https://doi.org/10.1145/3352460.3358288);
  Filardo et al., *Cornucopia: Temporal Safety for CHERI Heaps*, IEEE S&P
  2020. [doi:10.1109/sp40000.2020.00098](https://doi.org/10.1109/sp40000.2020.00098);
  and Filardo et al., *Cornucopia Reloaded: Load Barriers for CHERI Heap
  Temporal Safety*, ASPLOS 2024.
  [doi:10.1145/3620665.3640416](https://doi.org/10.1145/3620665.3640416).
  Sweeps over tagged memory that run alongside the program, the last with
  a barrier on pointer loads. These do not move objects.

## Verification

- Fine and Ziv, *Coverage directed test generation for functional
  verification using Bayesian networks*, DAC 2003.
  [doi:10.1145/775832.775907](https://doi.org/10.1145/775832.775907).
- Bailey, *Can Mutation Analysis Help Fix Our Broken Coverage Metrics?*,
  in *Hardware and Software: Verification and Testing* (LNCS), 2009.
  [doi:10.1007/978-3-642-01702-5_5](https://doi.org/10.1007/978-3-642-01702-5_5).
- Kabylkas et al., *Effective Processor Verification with Logic Fuzzer
  Enhanced Co-simulation*, MICRO 2021.
  [doi:10.1145/3466752.3480092](https://doi.org/10.1145/3466752.3480092).
- Xu et al., *Toward Developing High-Performance RISC-V Processors Using
  Agile Methodology*, IEEE Micro, 2023.
  [doi:10.1109/mm.2023.3273562](https://doi.org/10.1109/mm.2023.3273562).
- Liang et al., *Python Based Testbench for Coverage Driven Functional
  Verification*, ICICM 2022.
  [doi:10.1109/icicm56102.2022.10011364](https://doi.org/10.1109/icicm56102.2022.10011364).

Comparing a design with a reference model after every instruction, closing
a coverage plan with random programs, and breaking the design on purpose to
see whether the testbench notices are all established practice. What
[verif/](../verif/README.md) does is apply them to a processor with a
concurrent hardware collector. That could be written up as an experience
report; it is not a new method.

## Layout with open tools

- Hesham et al., *Digital ASIC Implementation of RISC-V: OpenLane and
  Commercial Approaches in Comparison*, MWSCAS 2021.
  [doi:10.1109/mwscas47672.2021.9531753](https://doi.org/10.1109/mwscas47672.2021.9531753).

Taking a small processor through an open flow to SKY130 is routine.

## Combinations with no paper found

1. **Copy order designed together with the predictor.** The collector lays
   each list out at consecutive addresses, and that is what lets a
   constant-step predictor follow a list walk. The locality papers above
   reorder objects for the cache; the prefetching papers chase pointers. No
   paper was found that pairs a collector's copy order with a plain stride
   predictor. The [README](../README.md#measured-in-simulation) measures it
   on one synthetic walk: 52.4 clock cycles per cell before collection, 8.4
   after. A claim would need real programs and a comparison with a
   pointer-chasing prefetcher. It may also be too obvious to have been
   written down.
2. **A collector that moves cells across the secure boundary.** The
   hardware collector relocates secure cells, keeps their tag, and is the
   only thing outside the secure world that touches them. No paper was
   found on a moving hardware collector that works across a tag-isolation
   boundary; the CHERI sweeps are the nearest, and they do not move
   objects. cons64 has no threat model and no attack evaluation, and
   [the architecture notes](ARCHITECTURE.md#what-this-does-not-do-1) list
   what the secure world does not protect.
3. **An open Lisp processor with a hardware collector, taken to layout.**
   A Lisp processor in silicon is not new: SCHEME-79 was fabricated, and
   Symbolics made its own chips. What was not found is one whose source
   and layout are both public. That is an artifact, not a research result,
   and the [layout](../layout/README.md) here is the 64-word configuration
   with flip-flop memory.

## What a paper would need

- A comparison against Meyer's system, Bacon et al., Maas et al. and Cloaca,
  which are the nearest designs.
- A baseline: the same programs on a conventional processor with a software
  collector.
- Real workloads. The programs here are tests written to exercise features.
- Numbers from an FPGA or from a layout with real memories.
- One claim, from the first two combinations above, measured properly.

Without those, the honest description of cons64 is an open implementation
that brings known techniques together, with a thorough test bench.

## How the search was done

- **Indexes:** Crossref (`query.bibliographic`, 53 queries), OpenAlex
  (`search`, 7 queries that answered; 4 more were refused by its rate
  limit), and arXiv (3 queries in `cs.AR`). About 150 requests in all,
  counting the lookups of single records.
- **Reading:** eleven abstracts were fetched from OpenAlex; ten had one.
  Those ten papers are marked †.
- **Checking:** every DOI on this page was looked up again in Crossref on
  24 December 2026 and its title, authors and year compared with what is
  written here. The one exception is the thesis by Cai, whose DOI is
  registered with DataCite and was checked there.
- **arXiv:** `"tagged architecture"` and `lisp` with `processor`, `FPGA` or
  `hardware` returned nothing in `cs.AR`. `"garbage collection"` returned
  papers, and the twelve newest were all about flash storage.

### Limits

- No full text was read, and Semantic Scholar, Google Scholar and patents
  were not searched.
- Reports from the 1970s and 1980s (MIT AI memos, and work at Xerox, Texas
  Instruments and LMI) are poorly covered by these indexes.
- A search by keywords finds papers that use the words searched for. Work
  that describes the same idea in other terms will have been missed.
- "No paper found" for a combination rests on one or two queries each.
