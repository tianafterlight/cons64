// Written by layout/render.py.
window.VIEWS = [
 {
  "id": "kinds",
  "title": "Whole chip: cells by kind",
  "note": "Where every cell was placed. The 95771 fill, decoupling and tap cells that pad the rows are left out.",
  "width_um": 1127.42,
  "pixels": [
   1800,
   1817
  ],
  "strength": 1.0,
  "layers": [
   {
    "name": "outline",
    "colour": "#333333",
    "file": "img/kinds/outline.png",
    "what": "the edge of the chip",
    "on": true
   },
   {
    "name": "flip-flops",
    "colour": "#0072b2",
    "file": "img/kinds/flip-flops.png",
    "what": "one bit of state each; 6824 cells",
    "on": true
   },
   {
    "name": "multiplexers",
    "colour": "#e69f00",
    "file": "img/kinds/multiplexers.png",
    "what": "choose one word out of several: reading a register or a heap word; 6043 cells",
    "on": true
   },
   {
    "name": "xor and xnor",
    "colour": "#d55e00",
    "file": "img/kinds/xor_and_xnor.png",
    "what": "adders, comparators and the multiplier; 3086 cells",
    "on": true
   },
   {
    "name": "other gates",
    "colour": "#009e73",
    "file": "img/kinds/other_gates.png",
    "what": "and, or, nand, nor and their combinations; 16409 cells",
    "on": true
   },
   {
    "name": "delay cells",
    "colour": "#cc79a7",
    "file": "img/kinds/delay_cells.png",
    "what": "added after placement so that no signal arrives too early; 6529 cells",
    "on": true
   },
   {
    "name": "buffers",
    "colour": "#56b4e9",
    "file": "img/kinds/buffers.png",
    "what": "repeat a signal along a long wire, and the clock tree; 6063 cells",
    "on": true
   },
   {
    "name": "antenna diodes",
    "colour": "#000000",
    "file": "img/kinds/antenna_diodes.png",
    "what": "protect a gate from charge collected by a long wire during manufacture; 1304 cells",
    "on": true
   }
  ]
 },
 {
  "id": "parts",
  "title": "Whole chip: flip-flops by what they hold",
  "note": "The same placement, flip-flops only, grouped by the name the wire each one drives has in the Verilog source.",
  "width_um": 1127.42,
  "pixels": [
   1800,
   1817
  ],
  "strength": 1.0,
  "layers": [
   {
    "name": "outline",
    "colour": "#333333",
    "file": "img/parts/outline.png",
    "what": "the edge of the chip",
    "on": true
   },
   {
    "name": "heap",
    "colour": "#0072b2",
    "file": "img/parts/heap.png",
    "what": "64 words of 64 bits: the cells the program allocates; 4096 flip-flops",
    "on": true
   },
   {
    "name": "register file",
    "colour": "#e69f00",
    "file": "img/parts/register_file.png",
    "what": "32 registers of 64 bits: 16 for each world; 2048 flip-flops",
    "on": true
   },
   {
    "name": "processor",
    "colour": "#009e73",
    "file": "img/parts/processor.png",
    "what": "program counter, decoded instruction, kernel state, timer; 292 flip-flops",
    "on": true
   },
   {
    "name": "collector",
    "colour": "#d55e00",
    "file": "img/parts/collector.png",
    "what": "the garbage collector's state and the word it is working on; 328 flip-flops",
    "on": true
   },
   {
    "name": "rest",
    "colour": "#999999",
    "file": "img/parts/rest.png",
    "what": "the map of secure cells, port arbitration, flip-flops synthesis renamed; 60 flip-flops",
    "on": true
   }
  ]
 },
 {
  "id": "block",
  "title": "Part of the register file, 110 um across",
  "note": "About forty rows of cells with their wiring.",
  "width_um": 110.0,
  "pixels": [
   1600,
   960
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/block/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/block/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/block/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/block/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/block/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/block/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/block/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/block/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   },
   {
    "name": "via",
    "colour": "#0b3c5d",
    "file": "img/block/via.png",
    "what": "vias from metal 1 to metal 2",
    "on": false
   },
   {
    "name": "met2",
    "colour": "#c23fb4",
    "file": "img/block/met2.png",
    "what": "metal 2: vertical wires",
    "on": false
   },
   {
    "name": "via2",
    "colour": "#5c1657",
    "file": "img/block/via2.png",
    "what": "vias from metal 2 to metal 3",
    "on": false
   },
   {
    "name": "met3",
    "colour": "#17a398",
    "file": "img/block/met3.png",
    "what": "metal 3: horizontal wires",
    "on": false
   },
   {
    "name": "via3",
    "colour": "#0b4f4a",
    "file": "img/block/via3.png",
    "what": "vias from metal 3 to metal 4",
    "on": false
   },
   {
    "name": "met4",
    "colour": "#e8a400",
    "file": "img/block/met4.png",
    "what": "metal 4: vertical wires and power straps",
    "on": false
   },
   {
    "name": "via4",
    "colour": "#6e4e00",
    "file": "img/block/via4.png",
    "what": "vias from metal 4 to metal 5",
    "on": false
   },
   {
    "name": "met5",
    "colour": "#7f7f7f",
    "file": "img/block/met5.png",
    "what": "metal 5: horizontal power straps",
    "on": false
   }
  ]
 },
 {
  "id": "rows",
  "title": "A few rows of cells, 45 um across",
  "note": "Close enough to see single transistors. The wide red blocks are decoupling capacitors, which fill the space no logic cell needed.",
  "width_um": 45.0,
  "pixels": [
   1600,
   960
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/rows/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/rows/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/rows/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/rows/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/rows/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/rows/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/rows/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/rows/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   },
   {
    "name": "via",
    "colour": "#0b3c5d",
    "file": "img/rows/via.png",
    "what": "vias from metal 1 to metal 2",
    "on": false
   },
   {
    "name": "met2",
    "colour": "#c23fb4",
    "file": "img/rows/met2.png",
    "what": "metal 2: vertical wires",
    "on": false
   },
   {
    "name": "via2",
    "colour": "#5c1657",
    "file": "img/rows/via2.png",
    "what": "vias from metal 2 to metal 3",
    "on": false
   },
   {
    "name": "met3",
    "colour": "#17a398",
    "file": "img/rows/met3.png",
    "what": "metal 3: horizontal wires",
    "on": false
   },
   {
    "name": "via3",
    "colour": "#0b4f4a",
    "file": "img/rows/via3.png",
    "what": "vias from metal 3 to metal 4",
    "on": false
   },
   {
    "name": "met4",
    "colour": "#e8a400",
    "file": "img/rows/met4.png",
    "what": "metal 4: vertical wires and power straps",
    "on": false
   },
   {
    "name": "via4",
    "colour": "#6e4e00",
    "file": "img/rows/via4.png",
    "what": "vias from metal 4 to metal 5",
    "on": false
   },
   {
    "name": "met5",
    "colour": "#7f7f7f",
    "file": "img/rows/met5.png",
    "what": "metal 5: horizontal power straps",
    "on": false
   }
  ]
 },
 {
  "id": "cell_inv_2",
  "title": "One cell: inverter (inv_2)",
  "note": "From the SKY130 high-density library, 1.76 x 3.20 um. Every row of the chip is made of cells like this one, side by side, sharing the power rails at top and bottom.",
  "width_um": 2.36,
  "pixels": [
   519,
   836
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/cell_inv_2/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/cell_inv_2/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/cell_inv_2/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/cell_inv_2/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/cell_inv_2/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/cell_inv_2/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/cell_inv_2/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/cell_inv_2/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   }
  ]
 },
 {
  "id": "cell_nand2_2",
  "title": "One cell: 2-input NAND (nand2_2)",
  "note": "From the SKY130 high-density library, 2.68 x 3.20 um. Every row of the chip is made of cells like this one, side by side, sharing the power rails at top and bottom.",
  "width_um": 3.28,
  "pixels": [
   721,
   835
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/cell_nand2_2/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/cell_nand2_2/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/cell_nand2_2/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/cell_nand2_2/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/cell_nand2_2/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/cell_nand2_2/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/cell_nand2_2/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/cell_nand2_2/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   }
  ]
 },
 {
  "id": "cell_nor2_2",
  "title": "One cell: 2-input NOR (nor2_2)",
  "note": "From the SKY130 high-density library, 2.68 x 3.20 um. Every row of the chip is made of cells like this one, side by side, sharing the power rails at top and bottom.",
  "width_um": 3.28,
  "pixels": [
   721,
   835
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/cell_nor2_2/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/cell_nor2_2/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/cell_nor2_2/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/cell_nor2_2/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/cell_nor2_2/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/cell_nor2_2/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/cell_nor2_2/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/cell_nor2_2/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   }
  ]
 },
 {
  "id": "cell_xor2_2",
  "title": "One cell: 2-input XOR (xor2_2)",
  "note": "From the SKY130 high-density library, 6.36 x 3.20 um. Every row of the chip is made of cells like this one, side by side, sharing the power rails at top and bottom.",
  "width_um": 6.96,
  "pixels": [
   1531,
   836
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/cell_xor2_2/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/cell_xor2_2/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/cell_xor2_2/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/cell_xor2_2/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/cell_xor2_2/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/cell_xor2_2/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/cell_xor2_2/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/cell_xor2_2/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   }
  ]
 },
 {
  "id": "cell_mux2_1",
  "title": "One cell: 2-to-1 multiplexer (mux2_1)",
  "note": "From the SKY130 high-density library, 4.52 x 3.20 um. Every row of the chip is made of cells like this one, side by side, sharing the power rails at top and bottom.",
  "width_um": 5.12,
  "pixels": [
   1126,
   836
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/cell_mux2_1/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/cell_mux2_1/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/cell_mux2_1/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/cell_mux2_1/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/cell_mux2_1/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/cell_mux2_1/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/cell_mux2_1/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/cell_mux2_1/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   }
  ]
 },
 {
  "id": "cell_dfxtp_2",
  "title": "One cell: flip-flop (dfxtp_2)",
  "note": "From the SKY130 high-density library, 8.20 x 3.20 um. Every row of the chip is made of cells like this one, side by side, sharing the power rails at top and bottom.",
  "width_um": 8.8,
  "pixels": [
   1936,
   836
  ],
  "strength": 0.6,
  "layers": [
   {
    "name": "nwell",
    "colour": "#d9d9d9",
    "file": "img/cell_dfxtp_2/nwell.png",
    "what": "n-well: where the p-type transistors sit",
    "on": true
   },
   {
    "name": "diff",
    "colour": "#7fc97f",
    "file": "img/cell_dfxtp_2/diff.png",
    "what": "diffusion: source and drain of transistors",
    "on": true
   },
   {
    "name": "tap",
    "colour": "#4d9f4d",
    "file": "img/cell_dfxtp_2/tap.png",
    "what": "taps: tie the wells to power and ground",
    "on": true
   },
   {
    "name": "poly",
    "colour": "#d62728",
    "file": "img/cell_dfxtp_2/poly.png",
    "what": "polysilicon: a gate wherever it crosses diffusion",
    "on": true
   },
   {
    "name": "li1",
    "colour": "#f2b56b",
    "file": "img/cell_dfxtp_2/li1.png",
    "what": "local interconnect: wiring inside a cell",
    "on": true
   },
   {
    "name": "licon",
    "colour": "#404040",
    "file": "img/cell_dfxtp_2/licon.png",
    "what": "contacts from diffusion and poly up to li1",
    "on": true
   },
   {
    "name": "mcon",
    "colour": "#101090",
    "file": "img/cell_dfxtp_2/mcon.png",
    "what": "contacts from li1 up to metal 1",
    "on": true
   },
   {
    "name": "met1",
    "colour": "#1f77b4",
    "file": "img/cell_dfxtp_2/met1.png",
    "what": "metal 1: power rails of each row, short wires",
    "on": true
   }
  ]
 }
];
