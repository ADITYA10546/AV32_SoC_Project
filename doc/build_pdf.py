#!/usr/bin/env python3
"""Builds AV32_SoC_RTL_Reference.pdf: chapters + per-module diagrams + line-by-line walkthrough."""
import datetime, pathlib, re, subprocess, sys
ROOT = pathlib.Path("/home/claude/av32")
sys.path.insert(0, str(ROOT / "doc"))
sys.path.insert(0, str(ROOT / "tools"))
from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.lib.units import mm
from reportlab.platypus import (BaseDocTemplate, CondPageBreak, Frame, KeepTogether, NextPageTemplate,
                                PageBreak, PageTemplate, Paragraph, Spacer)
from reportlab.platypus.tableofcontents import TableOfContents
from pdfkit import (ACCENT, ACCENT2, INK, MUTED, P, S, esc, table, walkthrough, symbol, parse_ports,
                    parse_params, dot_drawing, width_label, CAT)
from figures import soc_diagram, pipeline_diagram
from content_modules import PARTS, M, R
import chapters as CH
from strip_annot import parse

W = 174 * mm
OUT = ROOT / "doc" / "AV32_SoC_RTL_Reference.pdf"


# ------------------------------------------------------------------ data from the real runs
def gather():
    d = {}
    files = sorted((ROOT / "src").rglob("*.v"))
    d["files"] = len(files)
    d["blocks"] = sum(len(parse(f)) for f in files)
    d["lines"] = sum(len((ROOT / "rtl" / f.name).read_text().splitlines()) for f in files)
    isa = subprocess.run(["python3", str(ROOT / "tools/run_isa.py")], capture_output=True, text=True).stdout
    names = [l.split()[1] for l in isa.splitlines() if l.startswith("PASS ")]
    tot = len([l for l in isa.splitlines() if l.startswith(("PASS ", "FAIL "))])
    d["isa"] = (tot, len(names), "Passing tests: " + ", ".join(n.replace("rv32", "") for n in names) + ".")
    m = re.search(r"(\d+)/(\d+) programs matched, (\d+) instructions", (ROOT / "build/cosim_big.log").read_text())
    d["cosim"] = f"{m.group(1)}/{m.group(2)} programs, {int(m.group(3)):,} instructions, 0 mismatches"
    log = (ROOT / "build/soc_test.log").read_text(errors="replace").splitlines()
    keep = [l for l in log if l.startswith("[UART0]") or l.startswith("[TB]")]
    d["soclog"] = [l for l in keep if l.strip() not in ("[UART0]",)][:40]
    bench = []
    for l in (ROOT / "build/bench.log").read_text().splitlines():
        mm_ = re.search(r"BENCH (.+?) cycles=(\d+) instret=(\d+) CPI_x1000=(\d+)", l)
        if mm_:
            bench.append([mm_.group(1), mm_.group(2), mm_.group(3), "%.2f" % (int(mm_.group(4)) / 1000)])
    d["bench"] = bench
    st = (ROOT / "build/syn_ecp5_stat.txt").read_text()
    st = st[st.index("=== av32_soc ==="):]
    def cnt(k):
        x = re.search(r"\s%s\s+(\d+)" % k, st)
        return int(x.group(1)) if x else 0
    d["util"] = [["LUT4 (logic)", f"{cnt('LUT4'):,}", "of 83,640 in an LFE5U-85F"],
                 ["Flip-flops (TRELLIS_FF)", f"{cnt('TRELLIS_FF'):,}", "pipeline, peripherals, CSRs, FIFO pointers"],
                 ["Block RAM (DP16KD, 18 Kb)", f"{cnt('DP16KD')}", "64 KB SRAM + 16 KB ROM, both true dual-port (208 available)"],
                 ["LUT-RAM (TRELLIS_DPR16X4)", f"{cnt('TRELLIS_DPR16X4')}", "register file and FIFO storage"],
                 ["DSP multipliers (MULT18X18D)", f"{cnt('MULT18X18D')}", "the 33 x 33 RV32M multiplier"],
                 ["Carry cells (CCU2C)", f"{cnt('CCU2C'):,}", "adders, comparators, counters"]]
    g = (ROOT / "build/syn_core_generic_stat.txt").read_text()
    g = g[g.index("=== av32_core ==="):]
    cells = int(re.search(r"Number of cells:\s+(\d+)", g).group(1))
    ffs = sum(int(x) for x in re.findall(r"\$_S?DFFC?E?_\w+_\s+(\d+)", g))
    d["gates"] = (f"With <font name='Mono'>yosys synth</font> plus <font name='Mono'>abc</font> mapping to simple 2-input gates, "
                  f"the CPU core alone is <b>{cells:,} cells</b>, of which <b>{ffs:,} are flip-flops</b>. That count "
                  f"includes the 992 bits of the register file, which an ASIC would implement as a register-file macro. The "
                  f"rest are AND/NAND/OR/NOR/XOR/XNOR/MUX gates. Expressed as 2-input NAND equivalents, the core is in the "
                  f"same class as other small 5-stage RV32IM cores.")
    return d


# ------------------------------------------------------------------ automatic notes for boilerplate lines
def auto_notes(text, code):
    lines = [l for _, l in code]
    joined = "\n".join(lines)
    add = []
    tl = text.lower()
    if "`timescale" in joined and "timescale" not in tl:
        add.append("\u00a7`timescale 1ns / 1ps\u00a7 sets the simulation time unit and precision (no effect on hardware).")
    if "`default_nettype none" in joined and "default_nettype" not in tl:
        add.append("\u00a7`default_nettype none\u00a7 makes any undeclared signal name a compile error.")
    mod = re.search(r"^module\s+(\w+)", joined, re.M)
    if mod and "module" not in tl:
        add.append(f"\u00a7module {mod.group(1)}\u00a7 begins the module definition (parameters, then ports).")
    if re.search(r"input\s+wire\s+clk,", joined) and "clk" not in tl and "clock" not in tl:
        add.append("clk is the system clock and rst_n the active-low asynchronous reset shared by all AV32 logic.")
    if "endmodule" in joined and "endmodule" not in tl:
        add.append("\u00a7endmodule\u00a7 closes the module.")
    if "`default_nettype wire" in joined and "restor" not in tl:
        add.append("\u00a7`default_nettype wire\u00a7 restores the compiler default for any file compiled after this one.")
    return (text + " " + " ".join(add)).strip() if add else text


def move_trailing_comments(blocks):
    """Section-separator comments at the end of a block belong to the next block."""
    out = []
    carry = []
    for text, code in blocks:
        code = carry + code
        carry = []
        while code and code[-1][1].strip() == "":
            code = code[:-1]
        k = len(code)
        while k > 0 and code[k - 1][1].strip().startswith("// ---"):
            k -= 1
        carry, code = code[k:], code[:k]
        out.append((text, code))
    if carry and out:
        out[-1] = (out[-1][0], out[-1][1] + carry)
    return out


# ------------------------------------------------------------------ module chapter
def ports_table(ports):
    rows = [(n, d, width_label(w) or "1") for d, w, n in ports]
    half = (len(rows) + 1) // 2
    left, right = rows[:half], rows[half:]
    data = [["Port", "Dir", "Width", "Port", "Dir", "Width"]]
    for i in range(half):
        a = left[i]
        b = right[i] if i < len(right) else ("", "", "")
        data.append([a[0], a[1], a[2], b[0], b[1], b[2]])
    return table(data, [40 * mm, 15 * mm, 32 * mm, 40 * mm, 15 * mm, 32 * mm], mono_cols=(0, 3))


def module_chapter(part, idx, name):
    meta = M[name]
    src = next((ROOT / "src").rglob(name + ".v"))
    rtl = ROOT / "rtl" / (name + ".v")
    blocks = move_trailing_comments(parse(src))
    blocks = [(auto_notes(t, c), c) for t, c in blocks]
    nlines = len(rtl.read_text().splitlines())
    s = [PageBreak(), P(f"{part}.{idx}  {name}", "h2")]
    s.append(P(f"<font size='12' color='#6B7280'>{esc(meta['title'])}</font>", "body"))
    s.append(P(f"<font name='Mono' size='8'>rtl/{name}.v</font> &nbsp;&middot;&nbsp; {nlines} lines &nbsp;&middot;&nbsp; "
               f"{len(blocks)} explained blocks", "bodysmall"))
    s.append(P("<b>What it does.</b> " + esc(meta["purpose"])))
    s.append(P("<b>What it contributes to the chip.</b> " + esc(meta["role"])))
    s += [Paragraph(esc(p), S["bullet"], bulletText="•") for p in meta["points"]]
    ports = parse_ports(rtl)
    params = parse_params(rtl)
    s.append(CondPageBreak(60 * mm))
    s.append(CH.figure(symbol(name, ports, params, meta["cat"]),
                       f"Figure {part}.{idx}-a. {name} interface (drawn from the RTL port list; slash numbers are bus widths)."))
    if name == "av32_core":
        s.append(CH.figure(pipeline_diagram(), f"Figure {part}.{idx}-b. Internal structure: the 5-stage pipeline."))
    elif name == "av32_soc":
        s.append(CH.figure(soc_diagram(), f"Figure {part}.{idx}-b. Internal structure: the complete SoC."))
    elif meta.get("dot"):
        rd = meta.get("rankdir", "LR")
        s.append(CH.figure(dot_drawing(meta["dot"], rankdir=rd),
                           f"Figure {part}.{idx}-b. {name} internal block diagram."))
    s.append(P("Ports", "h3"))
    s.append(ports_table(ports))
    if name in R:
        s.append(P("Register map", "h3"))
        s.append(table([["Offset", "Register", "Access", "Reset", "Description"]] + [list(r) for r in R[name]],
                       [20 * mm, 30 * mm, 14 * mm, 20 * mm, 90 * mm], mono_cols=(0, 1)))
        s.append(P("Access: RW read/write, RO read-only, WO write-only; * = only while the watchdog is unlocked.",
                   "caption"))
    s += walkthrough(blocks, W, lead=P("Line-by-line walkthrough", "h3"))
    return s


# ------------------------------------------------------------------ document template
class Book(BaseDocTemplate):
    def __init__(self, path):
        super().__init__(str(path), pagesize=A4, leftMargin=18 * mm, rightMargin=18 * mm,
                         topMargin=20 * mm, bottomMargin=17 * mm, title="AV32 SoC - RTL Reference",
                         author="AV32 project", subject="ESP32-C3-class RISC-V SoC in Verilog",
                         creator="AV32 doc generator")
        fr = Frame(self.leftMargin, self.bottomMargin, self.width, self.height, id="f", leftPadding=0,
                   rightPadding=0, topPadding=0, bottomPadding=0)
        self.addPageTemplates([PageTemplate("title", [fr], onPage=self.title_page),
                               PageTemplate("body", [fr], onPageEnd=self.decorate)])
        self.chapter = ""
        self.nkey = 0

    def beforeDocument(self):
        self.chapter = ""
        self.nkey = 0

    def afterFlowable(self, f):
        if isinstance(f, Paragraph) and f.style.name in ("h1", "h2"):
            txt = re.sub("<[^>]+>", "", f.getPlainText())
            lvl = 0 if f.style.name == "h1" else 1
            if lvl == 0:
                self.chapter = txt
            key = f"k{self.nkey}"
            self.nkey += 1
            self.canv.bookmarkPage(key)
            self.canv.addOutlineEntry(txt, key, level=lvl, closed=(lvl == 0))
            self.notify("TOCEntry", (lvl, txt, self.page, key))

    def decorate(self, c, doc):
        c.saveState()
        c.setStrokeColor(colors.HexColor("#CBD5E1"))
        c.setLineWidth(0.5)
        top = A4[1] - 13 * mm
        c.line(18 * mm, top - 2, A4[0] - 18 * mm, top - 2)
        c.setFont("Lato-Bold", 7.5)
        c.setFillColor(ACCENT)
        c.drawString(18 * mm, top + 1.5, "AV32  ·  ESP32-C3-class RISC-V SoC  ·  RTL reference")
        c.setFont("Lato", 7.5)
        c.setFillColor(MUTED)
        c.drawRightString(A4[0] - 18 * mm, top + 1.5, self.chapter[:70])
        c.setFont("Lato", 8)
        c.drawCentredString(A4[0] / 2, 9 * mm, str(doc.page))
        c.restoreState()

    def title_page(self, c, doc):
        w, h = A4
        c.saveState()
        c.setFillColor(colors.HexColor("#0B3B4F"))
        c.rect(0, h * 0.42, w, h * 0.58, stroke=0, fill=1)
        c.setFillColor(colors.HexColor("#E07A1F"))
        c.rect(0, h * 0.42 - 4, w, 4, stroke=0, fill=1)
        # subtle die pattern
        c.setStrokeColor(colors.HexColor("#1C5670"))
        c.setLineWidth(0.6)
        for i in range(9):
            for j in range(5):
                c.rect(w - 205 + i * 21, h - 170 + j * 21 - 60, 17, 17, stroke=1, fill=0)
        c.setFillColor(colors.white)
        c.setFont("Lato-Black", 60)
        c.drawString(22 * mm, h - 95 * mm, "AV32")
        c.setFont("Lato-Bold", 19)
        c.drawString(22 * mm, h - 110 * mm, "An ESP32-C3-class RISC-V microcontroller SoC")
        c.setFont("Lato", 13.5)
        c.setFillColor(colors.HexColor("#CDE7F2"))
        c.drawString(22 * mm, h - 121 * mm, "Complete Verilog RTL with line-by-line explanation,")
        c.drawString(22 * mm, h - 128.5 * mm, "module diagrams, verification and FPGA timing closure")
        c.setFillColor(INK)
        y = h * 0.42 - 26 * mm
        c.setFont("Lato-Bold", 11)
        c.drawString(22 * mm, y, "Inside")
        c.setFont("Lato", 10)
        items = ["RV32IM 5-stage pipelined core, machine mode, precise traps, interrupts, WFI",
                 "AMBA AHB-Lite instruction and data buses, AHB-to-APB bridge, 16 KB ROM, 64 KB SRAM",
                 "GPIO matrix, 2x UART, SPI, I2C, 6-channel LEDC PWM, timer group + watchdog,",
                 "system timer, PLIC-style interrupt controller, reset and system controller",
                 "Verified: 50/50 riscv-tests, 359,902 random instructions vs. golden model, full system test",
                 "Lattice ECP5: 51.8 MHz (-6) / 68.3 MHz (-8), Verilator lint-clean"]
        for i, t in enumerate(items):
            c.drawString(26 * mm, y - (i + 1) * 6.2 * mm, "•  " + t)
        c.setFont("Lato", 10)
        c.setFillColor(MUTED)
        c.drawString(22 * mm, 30 * mm, "Prepared for Aditya Vardhan  ·  ECE, IIIT Manipur")
        c.drawString(22 * mm, 24 * mm, "Version 1.0  ·  " + datetime.date.today().strftime("%B %Y"))
        c.restoreState()


def build():
    d = gather()
    story = [NextPageTemplate("body"), PageBreak()]
    story += CH.about(d)
    toc = TableOfContents()
    toc.levelStyles = [S["toc1"], S["toc2"]]
    toc.dotsMinLevel = 0
    from reportlab.lib.styles import ParagraphStyle
    story += [Paragraph("Contents", ParagraphStyle("h1x", parent=S["h1"])), toc, PageBreak()]
    story += CH.ch_intro()
    story += CH.ch_arch()
    story += CH.ch_cpu(d["bench"])
    story += CH.ch_verif(d["isa"], d["cosim"], d["soclog"])
    story += CH.ch_impl(d["util"], d["gates"])
    story += CH.ch_guide()
    for letter, title, mods in PARTS:
        story.append(P(f"Part {letter}  —  {title}", "h1"))
        story.append(P(esc(PART_INTRO[letter])))
        story.append(table([["Module", "Role"]] + [[m, M[m]["title"]] for m in mods],
                           [50 * mm, 124 * mm], mono_cols=(0,)))
        for i, m in enumerate(mods, 1):
            story += module_chapter(letter, i, m)
        story.append(PageBreak())
    story += CH.references()
    doc = Book(OUT)
    doc.multiBuild(story)
    print("PDF:", OUT, "pages:", doc.page)


PART_INTRO = {
    "A": "Small, reusable building blocks that every larger module relies on: safe synchronization of pins, a FIFO "
         "queue, and the reset generator that brings the whole chip up cleanly.",
    "B": "The on-chip interconnect. Two AHB-Lite interconnects form the CPU's instruction and data buses. The ROM and "
         "SRAM are dual-port AHB-Lite slaves. A bridge and a slot decoder connect the slower APB peripheral bus.",
    "C": "The processor, bottom-up: register file, ALU, multiply/divide unit, decoder, CSR/trap unit and fetch unit, "
         "and finally av32_core, which connects them into the 5-stage pipeline.",
    "D": "The ESP32-style peripheral set. Every peripheral is an APB slave with a 4 KB register window, and every external "
         "signal goes through the GPIO matrix.",
    "E": "The top levels: av32_soc wires every block together according to the memory map, and av32_chip adds the "
         "bidirectional pads.",
}

if __name__ == "__main__":
    build()
