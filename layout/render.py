"""Pictures of the laid-out chip, drawn by KLayout without its window.

    klayout -zz -r render.py -rd run=FOLDER -rd pdk=FOLDER -rd out=FOLDER

run   a finished LibreLane run (it has final/gds and final/def in it)
pdk   the SKY130 kit (the folder that has libs.ref in it)
out   where the pictures go: out/images for the documentation, and
      out/viewer/img with one picture for each layer of each view, which
      viewer/index.html stacks so that layers can be switched on and off

Three kinds of picture:
  - the whole chip as a map of where the cells were placed, coloured by
    what kind of cell each is, and its flip-flops by what they hold;
  - parts of the chip, and single cells of the library, layer by layer;
  - the power grid.
Each layer and each kind has one colour everywhere, listed below.
"""
import json
import os
import re

import pya

# Mask layers: name, GDS layer/datatype, colour, hatching in the composite
# pictures (0 is solid), what it is. Later ones are drawn on top.
LAYERS = [
    ("nwell", "64/20", 0xd9d9d9, 5, "n-well: where the p-type transistors sit"),
    ("diff",  "65/20", 0x7fc97f, 0, "diffusion: source and drain of transistors"),
    ("tap",   "65/44", 0x4d9f4d, 0, "taps: tie the wells to power and ground"),
    ("poly",  "66/20", 0xd62728, 0, "polysilicon: a gate wherever it crosses diffusion"),
    ("li1",   "67/20", 0xf2b56b, 0, "local interconnect: wiring inside a cell"),
    ("licon", "66/44", 0x404040, 0, "contacts from diffusion and poly up to li1"),
    ("mcon",  "67/44", 0x101090, 0, "contacts from li1 up to metal 1"),
    ("met1",  "68/20", 0x1f77b4, 9, "metal 1: power rails of each row, short wires"),
    ("via",   "68/44", 0x0b3c5d, 0, "vias from metal 1 to metal 2"),
    ("met2",  "69/20", 0xc23fb4, 4, "metal 2: vertical wires"),
    ("via2",  "69/44", 0x5c1657, 0, "vias from metal 2 to metal 3"),
    ("met3",  "70/20", 0x17a398, 8, "metal 3: horizontal wires"),
    ("via3",  "70/44", 0x0b4f4a, 0, "vias from metal 3 to metal 4"),
    ("met4",  "71/20", 0xe8a400, 11, "metal 4: vertical wires and power straps"),
    ("via4",  "71/44", 0x6e4e00, 0, "vias from metal 4 to metal 5"),
    ("met5",  "72/20", 0x7f7f7f, 12, "metal 5: horizontal power straps"),
]
DEVICE = ["nwell", "diff", "tap", "poly", "li1", "licon", "mcon"]
SETS = {
    "cells":   DEVICE,
    "signals": ["li1", "mcon", "met1", "via", "met2", "via2", "met3"],
    "power":   ["met4", "via4", "met5"],
}

# Cells by kind: name, colour, the cell names it takes (after the
# sky130_fd_sc_hd__ prefix, before the drive strength), what it is.
KINDS = [
    ("flip-flops",   0x0072b2, r"df", "one bit of state each"),
    ("multiplexers", 0xe69f00, r"mux", "choose one word out of several: reading a register or a heap word"),
    ("xor and xnor", 0xd55e00, r"xn?or", "adders, comparators and the multiplier"),
    ("other gates",  0x009e73, None, "and, or, nand, nor and their combinations"),
    ("delay cells",  0xcc79a7, r"dly", "added after placement so that no signal arrives too early"),
    ("buffers",      0x56b4e9, r"(clk)?(buf|inv)|bufinv", "repeat a signal along a long wire, and the clock tree"),
    ("antenna diodes", 0x000000, r"diode", "protect a gate from charge collected by a long wire during manufacture"),
]
NOT_DRAWN = r"decap|fill|tap"

# Flip-flops by what they hold: name, colour, how the wire they drive is
# named in the source, what it is.
PARTS = [
    ("heap",          0x0072b2, r"^u_top\.memsys\.mem\[", "64 words of 64 bits: the cells the program allocates"),
    ("register file", 0xe69f00, r"\.core\.regs\[", "32 registers of 64 bits: 16 for each world"),
    ("processor",     0x009e73, r"\.core\.|^u_top\.cur_pc", "program counter, decoded instruction, kernel state, timer"),
    ("collector",     0xd55e00, r"^u_top\.(gc\.|bar_res)", "the garbage collector's state and the word it is working on"),
    ("rest",          0x999999, None, "the map of secure cells, port arbitration, flip-flops synthesis renamed"),
]
ALONE = [("inv_2", "inverter"), ("nand2_2", "2-input NAND"), ("nor2_2", "2-input NOR"),
         ("xor2_2", "2-input XOR"), ("mux2_1", "2-to-1 multiplexer"),
         ("dfxtp_2", "flip-flop")]
PREFIX = "sky130_fd_sc_hd__"


def new_view():
    lv = pya.LayoutView()
    lv.set_config("background-color", "#ffffff")
    lv.set_config("grid-visible", "false")
    lv.set_config("text-visible", "false")
    lv.set_config("drawing-workers", "4")
    return lv


def show(lv, entries, hatched):
    """entries: (source, colour, pattern). Without `hatched` all are solid."""
    lv.clear_layers()
    for source, colour, pattern in entries:
        p = pya.LayerProperties()
        p.source = source
        p.fill_color = p.frame_color = colour
        p.dither_pattern = pattern if hatched else 0
        # See through hatching, and through local interconnect, which
        # otherwise hides the transistors it connects.
        p.transparent = hatched and (pattern != 0 or source == "67/20")
        p.width = 1
        lv.insert_layer(lv.end_layers(), p)


def shot(lv, path, box, width):
    lv.zoom_box(box)
    height = max(120, int(round(width * box.height() / box.width())))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    lv.save_image(path, width, height)
    return width, height


class Pictures:
    def __init__(self, out):
        self.out = out
        self.views = []

    def view(self, lv, ident, title, note, box, entries, width, on, composite=None,
             strength=0.6):
        """One view for the viewer: a picture for each entry alone.
        entries: (name, source, colour, pattern, what it is)."""
        layers = []
        for name, source, colour, pattern, what in entries:
            fname = "img/%s/%s.png" % (ident, name.replace(" ", "_"))
            show(lv, [(source, colour, 0)], False)
            w, h = shot(lv, os.path.join(self.out, "viewer", fname), box, width)
            layers.append({"name": name, "colour": "#%06x" % colour, "file": fname,
                           "what": what, "on": name in on})
        self.views.append({"id": ident, "title": title, "note": note,
                           "width_um": round(box.width(), 2), "pixels": [w, h],
                           # how strongly the viewer inks each layer to begin with
                           "strength": strength,
                           "layers": layers})
        if composite:
            self.image(lv, composite, box, [e for e in entries if e[0] in on], width)
        print("view %-12s %d layers, %.1f x %.1f um" % (ident, len(layers), box.width(),
                                                        box.height()))

    def image(self, lv, name, box, entries, width, hatched=True):
        show(lv, [(s, c, p) for _, s, c, p, _ in entries], hatched)
        shot(lv, os.path.join(self.out, "images", name), box, width)


def read_lef_sizes(paths):
    sizes = {}
    for path in paths:
        with open(path) as f:
            text = f.read()
        for name, w, h in re.findall(r"MACRO\s+(\S+).*?SIZE\s+([\d.]+)\s+BY\s+([\d.]+)", text, re.S):
            sizes[name] = (float(w), float(h))
    return sizes


def read_def(path):
    """Returns (die box in um, [(instance, cell, x, y)], {instance: the wire
    its Q pin drives})."""
    with open(path) as f:
        text = f.read()
    dbu = float(re.search(r"UNITS DISTANCE MICRONS (\d+)", text).group(1))
    d = [int(v) / dbu for v in re.search(
        r"DIEAREA \( (-?\d+) (-?\d+) \) \( (-?\d+) (-?\d+) \)", text).groups()]
    comps = text[text.index("\nCOMPONENTS "):text.index("\nEND COMPONENTS")]
    placed = [(n, c, int(x) / dbu, int(y) / dbu) for n, c, x, y in re.findall(
        r"-\s+(\S+)\s+(\S+)[^;]*?\+\s+(?:PLACED|FIXED)\s+\(\s*(-?\d+)\s+(-?\d+)\s*\)", comps)]
    nets = text[text.index("\nNETS "):text.index("\nEND NETS")]
    drives = {}
    for statement in nets.split(";"):
        m = re.match(r"\s*-\s+(\S+)", statement)
        if m:
            for inst in re.findall(r"\(\s*(\S+)\s+Q\s*\)", statement):
                drives[inst] = m.group(1).replace("\\", "")
    return pya.DBox(*d), placed, drives


def placement(pics, run, pdk):
    lef = os.path.join(pdk, "libs.ref", "sky130_fd_sc_hd", "lef")
    sizes = read_lef_sizes([os.path.join(lef, f) for f in sorted(os.listdir(lef))
                            if f.endswith(".lef")])
    die, placed, drives = read_def(os.path.join(run, "final", "def", "cons64_chip.def"))

    layout = pya.Layout()
    layout.dbu = 0.001
    top = layout.create_cell("placement")
    outline = layout.layer(99, 0)
    top.shapes(outline).insert(pya.DPath([die.p1, pya.DPoint(die.right, die.bottom), die.p2,
                                          pya.DPoint(die.left, die.top), die.p1], 1.5))
    kind_layer = [layout.layer(100 + i, 0) for i in range(len(KINDS))]
    part_layer = [layout.layer(200 + i, 0) for i in range(len(PARTS))]
    counts = {"kinds": [0] * len(KINDS), "parts": [0] * len(PARTS), "not drawn": 0}
    centre = {}
    for inst, cell, x, y in placed:
        short = cell.split("__", 1)[-1]
        if re.match(NOT_DRAWN, short):
            counts["not drawn"] += 1
            continue
        w, h = sizes[cell]
        box = pya.DBox(x, y, x + w, y + h)
        k = next((i for i, (_, _, pat, _) in enumerate(KINDS) if pat and re.match(pat, short)),
                 3)
        top.shapes(kind_layer[k]).insert(box)
        counts["kinds"][k] += 1
        if k == 0:
            wire = drives.get(inst, "")
            p = next((i for i, (_, _, pat, _) in enumerate(PARTS)
                      if pat and re.search(pat, wire)), len(PARTS) - 1)
            top.shapes(part_layer[p]).insert(box)
            counts["parts"][p] += 1
            centre.setdefault(p, []).append((x, y))

    lv = new_view()
    lv.show_layout(layout, False)
    lv.max_hier()
    frame = die.enlarged(12, 12)
    edge = ("outline", "99/0", 0x333333, 0, "the edge of the chip")
    kinds = [("%s" % n, "%d/0" % (100 + i), c, 0, "%s; %d cells" % (what, counts["kinds"][i]))
             for i, (n, c, _, what) in enumerate(KINDS)]
    parts = [("%s" % n, "%d/0" % (200 + i), c, 0, "%s; %d flip-flops" % (what, counts["parts"][i]))
             for i, (n, c, _, what) in enumerate(PARTS)]
    pics.view(lv, "kinds", "Whole chip: cells by kind",
              "Where every cell was placed. The %d fill, decoupling and tap cells that pad "
              "the rows are left out." % counts["not drawn"], frame, [edge] + kinds, 1800,
              [e[0] for e in [edge] + kinds], "placement_kinds.png", strength=1.0)
    pics.view(lv, "parts", "Whole chip: flip-flops by what they hold",
              "The same placement, flip-flops only, grouped by the name the wire each one "
              "drives has in the Verilog source.", frame, [edge] + parts, 1800,
              [e[0] for e in [edge] + parts], "placement_parts.png", strength=1.0)

    def middle(points):
        xs, ys = sorted(p[0] for p in points), sorted(p[1] for p in points)
        return xs[len(xs) // 2], ys[len(ys) // 2]
    return die, {PARTS[p][0]: middle(pts) for p, pts in centre.items()}, counts


def chip(pics, run, die, spots):
    lv = new_view()
    lv.load_layout(os.path.join(run, "final", "gds", "cons64_chip.gds"), False)
    lv.max_hier()
    entries = [(n, s, c, p, what) for n, s, c, p, what in LAYERS]
    by_name = {e[0]: e for e in entries}
    pics.image(lv, "chip_power.png", die.enlarged(12, 12),
               [by_name[n] for n in SETS["power"]], 1800)
    x, y = spots["register file"]
    for ident, title, w, note in (
            ("block", "Part of the register file, 110 um across", 110.0,
             "About forty rows of cells with their wiring."),
            ("rows", "A few rows of cells, 45 um across", 45.0,
             "Close enough to see single transistors. The wide red blocks are decoupling "
             "capacitors, which fill the space no logic cell needed.")):
        box = pya.DBox(x - w / 2, y - w * 0.3, x + w / 2, y + w * 0.3)
        pics.view(lv, ident, title, note, box, entries, 1600, DEVICE + ["met1"])
        for kind in ("cells", "signals"):
            pics.image(lv, "%s_%s.png" % (ident, kind), box,
                       [by_name[n] for n in SETS[kind]], 1600)


def library(pics, pdk):
    lv = new_view()
    lv.load_layout(os.path.join(pdk, "libs.ref", "sky130_fd_sc_hd", "gds",
                                "sky130_fd_sc_hd.gds"), False)
    layout = lv.active_cellview().layout()
    entries = [e for e in LAYERS if e[0] in DEVICE + ["met1"]]
    for short, what in ALONE:
        cell = layout.cell(PREFIX + short)
        lv.active_cellview().cell = cell
        lv.max_hier()
        box = cell.dbbox().enlarged(0.3, 0.3)
        width = max(500, int(box.width() * 220))
        pics.view(lv, "cell_" + short, "One cell: %s (%s)" % (what, short),
                  "From the SKY130 high-density library, %.2f x %.2f um. Every row of the "
                  "chip is made of cells like this one, side by side, sharing the power "
                  "rails at top and bottom." % (cell.dbbox().width(), cell.dbbox().height()),
                  box, entries, width, [e[0] for e in entries], "cell_%s.png" % short)


def main():
    run, pdk, out = globals()["run"], globals()["pdk"], globals().get("out", ".")
    pics = Pictures(out)
    die, spots, counts = placement(pics, run, pdk)
    chip(pics, run, die, spots)
    library(pics, pdk)
    with open(os.path.join(out, "viewer", "views.js"), "w") as f:
        f.write("// Written by layout/render.py.\nwindow.VIEWS = ")
        json.dump(pics.views, f, indent=1)
        f.write(";\n")
    print("kinds:", dict(zip([k[0] for k in KINDS], counts["kinds"])))
    print("parts:", dict(zip([p[0] for p in PARTS], counts["parts"])))
    print("not drawn:", counts["not drawn"])


main()
