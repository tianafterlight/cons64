# cons64 as a layout

The smallest whole cons64, synthesized to standard cells, placed and routed
in the open SKY130 process (130 nm) with
[LibreLane](https://librelane.readthedocs.io). This is for looking at: what
the machine becomes when it is made of transistors and wire. It has not
been fabricated, and the list under [What is not done](#what-is-not-done)
says what stands between this and a chip.

## What was laid out

`cons64_chip.v` fixes the parameters of `rtl/cons64_top.v`: one processor,
the collector, and a heap of 64 words (two semispaces of 16 cells) held in
flip-flops, with no caches. The ROM holds `demo.s`, which keeps a list of
ten alive while allocating 200 cells of garbage, sums the list and writes
55 to the console pins; a ROM that never changes is synthesized to plain
logic. The pins are the clock, reset, the console, and a few that show what
the processor and the collector are doing.

The caches are left out because of their size: at their default
dimensions they hold about 86,000 bits of data, more than twelve times
the flip-flops of this whole design. A chip would use memory macros for them and
for the heap.

## The result

| | |
|---|---|
| Size | 1.103 mm x 1.114 mm, 1.23 mm² |
| Cells from synthesis | 32,624, of which 6,824 flip-flops |
| Cells after placement and routing | 46,258: the flow added 6,529 delay cells, about 5,800 buffers (904 of them the clock tree) and 1,304 antenna diodes |
| Filling the rows | 16,926 well taps and 78,845 fill and decoupling cells |
| Area the cells take | 0.52 mm², 44% of the core |
| Wire | 2.30 m in all, 351,095 vias |
| Clock | 50 ns (20 MHz) asked for and met in all nine corners; 13.5 ns to spare in the slowest (1.60 V, 100 °C), 26.8 ns at 1.80 V and 25 °C |
| Power | 17 mW at 20 MHz, as the tool estimates it without a simulation's activity |
| Design rules | none broken, checked by Magic and by KLayout |
| Layout against netlist | the same circuit (Netgen) |

The flip-flops, by what they hold: 4,096 the heap, 2,048 the register
file, 292 the processor, 328 the collector, 60 the rest.

The run took 32 minutes on ten cores: LibreLane 2.4.13, the `sky130A` kit
at version `0fe599b`, the `sky130_fd_sc_hd` cell library.

**Does the netlist still work?** `make layout-check` runs `demo.s` on the
Verilog source and then on the routed netlist, with the foundry's models
of the cells. Both write 55, halt after 10,742 cycles and 899
instructions, and collect 56 times. The flip-flops of the netlist start
out unknown, so this also shows that reset is enough to start the machine:
the heap and the map of secure cells need no initial value.

## The pictures

Where the flip-flops are. Blue is the heap, orange the register file,
green the processor's own state, red the collector's, grey the rest:

![Flip-flops by what they hold](images/placement_parts.png)

The same placement with every cell, by kind. The patch at the top right
has no flip-flops in it and most of the chip's xor gates: by its size and
what it is made of, the 60-bit multiplier.

![Cells by kind](images/placement_kinds.png)

| Colour | Kind | Cells |
|---|---|---|
| dark blue | flip-flops | 6,824 |
| orange | multiplexers | 6,043 |
| red | xor and xnor: adders, comparators, the multiplier | 3,086 |
| green | other gates | 16,409 |
| pink | delay cells, added so that no signal arrives too early | 6,529 |
| light blue | buffers and the clock tree | 6,063 |
| black | antenna diodes | 1,304 |

A few rows of the register file, 45 µm across, up to local interconnect.
Polysilicon is red, diffusion green: a transistor is wherever red crosses
green. The wide red blocks are decoupling capacitors, which fill the space
no logic cell needed:

![Rows of cells](images/rows_cells.png)

The same rows with their wiring, local interconnect to metal 3:

![Wiring over the same rows](images/rows_signals.png)

One cell of the library, a two-input NAND, and the flip-flop:

![NAND](images/cell_nand2_2.png)

![Flip-flop](images/cell_dfxtp_2.png)

Metal 4 and 5 over the whole chip: the regular grid is power and ground,
the rest are the long signal wires that were routed up there:

![Power grid](images/chip_power.png)

`images/` also has the inverter, NOR, XOR and multiplexer, and a 110 µm
block of the register file.

## Looking for yourself

**In a browser.** Open `viewer/index.html`. It has the two maps of the
chip, the 110 µm block, the 45 µm rows and six single cells, each as one
picture per layer that can be switched on and off, with zoom and a scale
bar. Nothing needs installing; it shows only those views.

**In KLayout**, for the whole layout at any zoom. The GDS is
`runs/full/final/gds/cons64_chip.gds` after a run (120 MB, not in the
repository). With [KLayout](https://www.klayout.de) installed:

```bash
klayout layout/runs/full/final/gds/cons64_chip.gds -l ~/.ciel/sky130A/libs.tech/klayout/tech/sky130A.lyp
```

**In the OpenROAD viewer**, for following a named wire or the slowest
path: `runs/full/final/odb/cons64_chip.odb` is its database. LibreLane
opens it with `librelane --last-run --flow OpenInOpenROAD config.json`,
which needs a LibreLane that can open windows, that is, one installed
with Nix and not the container used here.

Neither of the last two was tried here: the pictures on this page were all
drawn by KLayout without its window (`render.py`).

## Running it again

Docker, and the kit, once (about 5 GB for the image and 2 GB for the kit):

```bash
docker run --rm -v "$HOME/.ciel:/pdk" ghcr.io/librelane/librelane:2.4.13 ciel enable --pdk-root /pdk --pdk-family sky130 0fe599b2afb6708d281543108caf8310912f54af
```

Then, from the top of the repository:

| | |
|---|---|
| `make layout` | synthesis to GDS, about half an hour; everything goes to `layout/runs/full` |
| `make layout-check` | `demo.s` on the source and on the routed netlist |
| `make layout-pictures` | `images/` and the viewer's layers from the run |

`demo.hex` is `demo.s` assembled: `python3 tools/asm.py layout/demo.s layout/demo.hex`.

## What is not done

- **Antenna rules.** 182 wires are long enough to collect charge during
  manufacture that could damage the gates they drive, after the flow had
  already added 1,304 diodes. They need more diodes or re-routing.
- **Slow edges.** Up to 941 pins in the worst corner see a signal that
  rises or falls more slowly than the library allows, and 75 wires carry
  more load than their driver is rated for. Timing is met all the same,
  but these would be repaired before a tape-out.
- **Memories.** The heap is 4,096 flip-flops. A real heap, and the caches,
  need SRAM macros, and the memory system's timing would be designed
  around them.
- **Pads.** The pins are stubs of metal at the edge of the block. There
  is no pad ring, no protection against static, and no way to load a
  program: the ROM is fixed when the chip is made.
- **Speed.** 50 ns was chosen to be safe, not found to be the limit. The
  timing reports are in `runs/full/*-openroad-stapostpnr`.
- **Test.** No scan chain.
