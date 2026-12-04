"""Shared PDF machinery for the AV32 book: fonts, styles, Verilog highlighting, code blocks,
module symbols (from real port lists) and Graphviz diagrams."""
import html, os, re, subprocess, tempfile
from reportlab.lib import colors
from reportlab.lib.enums import TA_CENTER, TA_LEFT
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfbase.pdfmetrics import registerFontFamily
from reportlab.platypus import (Flowable, KeepTogether, Paragraph, Spacer, Table, TableStyle,
                                XPreformatted)
from reportlab.graphics.shapes import Drawing, Line, Polygon, Rect, String

# ------------------------------------------------------------------ fonts
F = "/usr/share/fonts/truetype"
pdfmetrics.registerFont(TTFont("Lato", f"{F}/lato/Lato-Regular.ttf"))
pdfmetrics.registerFont(TTFont("Lato-Bold", f"{F}/lato/Lato-Bold.ttf"))
pdfmetrics.registerFont(TTFont("Lato-Italic", f"{F}/lato/Lato-Italic.ttf"))
pdfmetrics.registerFont(TTFont("Lato-BoldItalic", f"{F}/lato/Lato-BoldItalic.ttf"))
pdfmetrics.registerFont(TTFont("Lato-Black", f"{F}/lato/Lato-Black.ttf"))
pdfmetrics.registerFont(TTFont("Lato-Semibold", f"{F}/lato/Lato-Semibold.ttf"))
pdfmetrics.registerFont(TTFont("Mono", f"{F}/dejavu/DejaVuSansMono.ttf"))
pdfmetrics.registerFont(TTFont("Mono-Bold", f"{F}/dejavu/DejaVuSansMono-Bold.ttf"))
pdfmetrics.registerFont(TTFont("Mono-Oblique", f"{F}/dejavu/DejaVuSansMono-Oblique.ttf"))
pdfmetrics.registerFont(TTFont("DejaVu", f"{F}/dejavu/DejaVuSans.ttf"))
registerFontFamily("Lato", normal="Lato", bold="Lato-Bold", italic="Lato-Italic",
                   boldItalic="Lato-BoldItalic")
registerFontFamily("Mono", normal="Mono", bold="Mono-Bold", italic="Mono-Oblique",
                   boldItalic="Mono-Bold")

# ------------------------------------------------------------------ palette
INK = colors.HexColor("#1F2937")
MUTED = colors.HexColor("#6B7280")
ACCENT = colors.HexColor("#0B5C7A")       # headings / rules
ACCENT2 = colors.HexColor("#E07A1F")      # highlights
CODE_BG = colors.HexColor("#F7F9FB")
CODE_BORDER = colors.HexColor("#D5DDE5")
EXPL_BG = colors.HexColor("#FFF8EE")
CAT = {  # (stroke, fill) per block category
    "cpu": ("#2563EB", "#DBEAFE"), "bus": ("#475569", "#E2E8F0"), "mem": ("#B45309", "#FEF3C7"),
    "per": ("#047857", "#D1FAE5"), "sys": ("#6D28D9", "#EDE9FE"), "io": ("#B91C1C", "#FEE2E2"),
    "neutral": ("#374151", "#F3F4F6"),
}

# ------------------------------------------------------------------ paragraph styles
def _ps(name, **kw):
    base = dict(fontName="Lato", fontSize=10, leading=14, textColor=INK)
    base.update(kw)
    return ParagraphStyle(name, **base)

S = {
    "body": _ps("body", spaceAfter=6, alignment=TA_LEFT),
    "bodysmall": _ps("bodysmall", fontSize=9, leading=12.5, spaceAfter=4),
    "bullet": _ps("bullet", leftIndent=14, bulletIndent=4, spaceAfter=3),
    "h1": _ps("h1", fontName="Lato-Black", fontSize=22, leading=27, textColor=ACCENT,
              spaceBefore=0, spaceAfter=10),
    "h2": _ps("h2", fontName="Lato-Bold", fontSize=14.5, leading=19, textColor=ACCENT,
              spaceBefore=12, spaceAfter=6, keepWithNext=1),
    "h3": _ps("h3", fontName="Lato-Bold", fontSize=11.5, leading=15, textColor=INK,
              spaceBefore=9, spaceAfter=4, keepWithNext=1),
    "caption": _ps("caption", fontName="Lato-Italic", fontSize=8.8, leading=11.5,
                   textColor=MUTED, alignment=TA_CENTER, spaceBefore=3, spaceAfter=10),
    "expl": _ps("expl", fontSize=8.9, leading=12.3, textColor=INK),
    "explhead": _ps("explhead", fontName="Lato-Bold", fontSize=7.6, leading=10,
                    textColor=ACCENT2),
    "cell": _ps("cell", fontSize=8.4, leading=10.8),
    "cellb": _ps("cellb", fontName="Lato-Bold", fontSize=8.4, leading=10.8, textColor=colors.white),
    "cellmono": _ps("cellmono", fontName="Mono", fontSize=7.6, leading=10),
    "code": _ps("code", fontName="Mono", fontSize=7.25, leading=9.15, textColor=INK),
    "toc1": _ps("toc1", fontName="Lato-Bold", fontSize=10.5, leading=15),
    "toc2": _ps("toc2", fontSize=9.5, leading=13, leftIndent=16),
    "note": _ps("note", fontSize=9, leading=12.5, textColor=INK, backColor=colors.HexColor("#EEF6FA"),
                borderColor=colors.HexColor("#B9D7E5"), borderWidth=0.6, borderPadding=6,
                spaceBefore=6, spaceAfter=10),
}

def P(text, style="body"):
    return Paragraph(text, S[style] if isinstance(style, str) else style)

def esc(t):
    return html.escape(t, quote=False)

# ------------------------------------------------------------------ Verilog highlighting
KW = set("""module endmodule input output inout wire reg integer genvar parameter localparam assign
always initial begin end if else case casez endcase default for generate endgenerate posedge
negedge or and not signed function endfunction task endtask""".split())
TOKEN = re.compile(r"""(?P<cmt>//.*$)|(?P<str>"[^"]*")|(?P<dir>`[a-z_]+)|(?P<sys>\$[a-z_0-9]+)|
(?P<num>\d*'[sS]?[bBdDhHoO][0-9a-fA-F_xXzZ]+|\b\d+\b)|(?P<id>[A-Za-z_][A-Za-z0-9_]*)|(?P<attr>\(\*.*?\*\))""",
                   re.X)
C_KW, C_CMT, C_NUM, C_STR, C_DIR, C_SYS = "#1D4ED8", "#6B7280", "#9333EA", "#B45309", "#BE185D", "#0F766E"

def hl_line(line):
    out, pos = [], 0
    for m in TOKEN.finditer(line):
        out.append(esc(line[pos:m.start()]))
        t, k = m.group(0), m.lastgroup
        if k == "cmt":
            out.append(f'<font color="{C_CMT}"><i>{esc(t)}</i></font>')
        elif k == "str":
            out.append(f'<font color="{C_STR}">{esc(t)}</font>')
        elif k == "dir":
            out.append(f'<font color="{C_DIR}">{esc(t)}</font>')
        elif k == "sys":
            out.append(f'<font color="{C_SYS}">{esc(t)}</font>')
        elif k == "num":
            out.append(f'<font color="{C_NUM}">{esc(t)}</font>')
        elif k == "attr":
            out.append(f'<font color="{C_DIR}">{esc(t)}</font>')
        elif t in KW:
            out.append(f'<font color="{C_KW}"><b>{t}</b></font>')
        else:
            out.append(esc(t))
        pos = m.end()
    out.append(esc(line[pos:]))
    return "".join(out)

def code_block(lines, width):
    """lines: [(lineno, text)] -> boxed, highlighted, line-numbered listing."""
    body = "\n".join(f'<font color="#9CA3AF">{n:4d}</font>  {hl_line(t)}' for n, t in lines)
    xp = XPreformatted(body, S["code"])
    t = Table([[xp]], colWidths=[width])
    t.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), CODE_BG),
                           ("BOX", (0, 0), (-1, -1), 0.6, CODE_BORDER),
                           ("LEFTPADDING", (0, 0), (-1, -1), 5), ("RIGHTPADDING", (0, 0), (-1, -1), 4),
                           ("TOPPADDING", (0, 0), (-1, -1), 3.5), ("BOTTOMPADDING", (0, 0), (-1, -1), 3.5)]))
    return t

def expl_block(first, last, text, width):
    head = f"LINE {first}" if first == last else f"LINES {first}–{last}"
    cell = [P(head, "explhead"), P(inline_code(text), "expl")]
    t = Table([[cell]], colWidths=[width])
    t.setStyle(TableStyle([("BACKGROUND", (0, 0), (-1, -1), EXPL_BG),
                           ("LINEBEFORE", (0, 0), (0, -1), 2.2, ACCENT2),
                           ("LEFTPADDING", (0, 0), (-1, -1), 7), ("RIGHTPADDING", (0, 0), (-1, -1), 6),
                           ("TOPPADDING", (0, 0), (-1, -1), 3), ("BOTTOMPADDING", (0, 0), (-1, -1), 4.5)]))
    return t

def inline_code(text):
    """Escape explanation text; render \u00a7code\u00a7 spans in mono (backticks stay literal:
    they are part of Verilog directives such as `timescale)."""
    t = esc(text)
    return re.sub("\u00a7([^\u00a7]+)\u00a7", r'<font name="Mono" size="8">\1</font>', t)

def walkthrough(blocks, width, lead=None):
    """blocks: [(text, [(n, line)])] -> list of flowables, one KeepTogether per block.
    lead: optional heading kept on the same page as the first block."""
    out = []
    for text, code in blocks:
        while code and not code[0][1].strip():
            code = code[1:]
        while code and not code[-1][1].strip():
            code = code[:-1]
        if not code:
            continue
        head = [lead] if (lead is not None and not out) else []
        out.append(KeepTogether(head + [code_block(code, width), Spacer(1, 2),
                                        expl_block(code[0][0], code[-1][0], text, width), Spacer(1, 7)]))
    return out

# ------------------------------------------------------------------ table helper
def table(rows, widths, header=True, mono_cols=(), zebra=True, fs=None):
    data = []
    for r, row in enumerate(rows):
        cells = []
        for c, v in enumerate(row):
            if isinstance(v, Flowable):
                cells.append(v)
            elif header and r == 0:
                cells.append(P(esc(str(v)), "cellb"))
            elif c in mono_cols:
                cells.append(P(esc(str(v)), "cellmono"))
            else:
                cells.append(P(inline_code(str(v)), "cell"))
        data.append(cells)
    t = Table(data, colWidths=widths, repeatRows=1 if header else 0)
    st = [("VALIGN", (0, 0), (-1, -1), "TOP"), ("GRID", (0, 0), (-1, -1), 0.35, CODE_BORDER),
          ("LEFTPADDING", (0, 0), (-1, -1), 4), ("RIGHTPADDING", (0, 0), (-1, -1), 4),
          ("TOPPADDING", (0, 0), (-1, -1), 2.5), ("BOTTOMPADDING", (0, 0), (-1, -1), 3)]
    if header:
        st.append(("BACKGROUND", (0, 0), (-1, 0), ACCENT))
    if zebra:
        for r in range(1 if header else 0, len(rows)):
            if r % 2 == 0:
                st.append(("BACKGROUND", (0, r), (-1, r), colors.HexColor("#F3F6F9")))
    t.setStyle(TableStyle(st))
    return t

# ------------------------------------------------------------------ port parsing
PORT = re.compile(r"^\s*(input|output|inout)\s+(?:wire|reg)?\s*(?:signed\s+)?(\[[^\]]+\])?\s*([A-Za-z_][A-Za-z0-9_]*)")

def parse_ports(path):
    """Ports of the (single) module in a clean RTL file: [(dir, width, name)]."""
    ports, inside = [], False
    for line in open(path):
        if line.lstrip().startswith("module "):
            inside = True
        if inside:
            m = PORT.match(line)
            if m:
                w = m.group(2) or ""
                ports.append((m.group(1), w[1:-1] if w else "1", m.group(3)))
            if line.strip() == ");":
                break
    return ports

def parse_params(path):
    out, inside = [], False
    for line in open(path):
        if line.lstrip().startswith("module "):
            inside = True
        if inside:
            m = re.match(r"^\s*parameter\s+(\[[^\]]+\]\s*)?([A-Za-z_]+)\s*=\s*([^,]+),?\s*$", line)
            if m:
                out.append((m.group(2), m.group(3).strip()))
            if line.strip().startswith(") (") or line.strip() == ");":
                break
    return out

def width_label(w):
    if w == "1":
        return ""
    m = re.match(r"^(\d+):0$", w)
    if m:
        return str(int(m.group(1)) + 1)
    m = re.match(r"^(.+)-1:0$", w)
    if m:
        return m.group(1)
    return "[" + w + "]"

# ------------------------------------------------------------------ module symbol drawing
def symbol(name, ports, params, cat="neutral", maxw=480):
    ins = [p for p in ports if p[0] == "input"]
    outs = [p for p in ports if p[0] != "input"]
    rows = max(len(ins), len(outs), 3)
    pitch = 11.5
    box_h = rows * pitch + 34
    fs = 7.2
    tw = lambda s, f="Mono", z=fs: pdfmetrics.stringWidth(s, f, z)
    lw = max([tw(p[2]) + 8 for p in ins] + [30])
    rw = max([tw(p[2]) + 8 for p in outs] + [30])
    stub = 34
    box_w = max(lw + rw + 30, tw(name, "Lato-Bold", 10) + 30, 150)
    total_w = box_w + 2 * stub + 20
    pv = [f"{a} = {b}" for a, b in params]
    extra = 12 * len(pv)
    H = box_h + 26 + extra
    d = Drawing(total_w, H)
    x0, y0 = stub + 10, 10 + extra
    st, fl = CAT[cat]
    d.add(Rect(x0, y0, box_w, box_h, rx=6, ry=6, strokeColor=colors.HexColor(st),
               fillColor=colors.HexColor(fl), strokeWidth=1.2))
    d.add(String(x0 + box_w / 2, y0 + box_h - 16, name, fontName="Lato-Bold", fontSize=10,
                 textAnchor="middle", fillColor=colors.HexColor(st)))
    def pin(side, i, p):
        y = y0 + box_h - 30 - i * pitch
        wl = width_label(p[1])
        if side == "L":
            d.add(Line(x0 - stub, y + 2.5, x0, y + 2.5, strokeColor=INK, strokeWidth=0.7))
            d.add(Polygon([x0, y + 2.5, x0 - 4.5, y + 5, x0 - 4.5, y], fillColor=INK, strokeColor=INK,
                          strokeWidth=0.1))
            d.add(String(x0 + 5, y, p[2], fontName="Mono", fontSize=fs, fillColor=INK))
            if wl:
                d.add(Line(x0 - stub / 2 - 2, y - 0.5, x0 - stub / 2 + 2, y + 5.5, strokeColor=INK,
                           strokeWidth=0.6))
                d.add(String(x0 - stub / 2, y + 5, wl, fontName="Lato", fontSize=5.8,
                             textAnchor="end", fillColor=MUTED))
        else:
            xr = x0 + box_w
            d.add(Line(xr, y + 2.5, xr + stub, y + 2.5, strokeColor=INK, strokeWidth=0.7))
            d.add(Polygon([xr + stub, y + 2.5, xr + stub - 4.5, y + 5, xr + stub - 4.5, y],
                          fillColor=INK, strokeColor=INK, strokeWidth=0.1))
            if p[0] == "inout":
                d.add(Polygon([xr, y + 2.5, xr + 4.5, y + 5, xr + 4.5, y], fillColor=INK,
                              strokeColor=INK, strokeWidth=0.1))
            d.add(String(xr - 5, y, p[2], fontName="Mono", fontSize=fs, textAnchor="end",
                         fillColor=INK))
            if wl:
                d.add(Line(xr + stub / 2 - 2, y - 0.5, xr + stub / 2 + 2, y + 5.5, strokeColor=INK,
                           strokeWidth=0.6))
                d.add(String(xr + stub / 2 + 3, y + 5, wl, fontName="Lato", fontSize=5.8,
                             fillColor=MUTED))
    for i, p in enumerate(ins):
        pin("L", i, p)
    for i, p in enumerate(outs):
        pin("R", i, p)
    for i, t in enumerate(pv):
        d.add(String(x0, 10 + extra - 12 * (i + 1) + 2, "parameter " + t, fontName="Mono", fontSize=6.6,
                     fillColor=MUTED))
    return scale_to(d, maxw, 560)

def scale_to(d, maxw, maxh):
    s = min(1.0, maxw / d.width, maxh / d.height)
    if s < 1.0:
        d.scale(s, s)
        d.width, d.height = d.width * s, d.height * s
    return d

# ------------------------------------------------------------------ Graphviz diagrams
DOT_HEAD = """digraph G {
  graph [rankdir=%s, nodesep=0.28, ranksep=0.42, fontname="Lato", fontsize=10, bgcolor="transparent",
         pad=0.08, splines=%s, newrank=true];
  node  [shape=box, style="rounded,filled", fontname="Lato", fontsize=10, margin="0.12,0.06",
         color="#374151", fillcolor="#F3F4F6", penwidth=1.1, height=0.32];
  edge  [fontname="Lato", fontsize=8, color="#4B5563", fontcolor="#374151", arrowsize=0.6, penwidth=0.9];
"""

def dot_drawing(body, maxw=480, maxh=330, rankdir="LR", splines="spline"):
    from svglib.svglib import svg2rlg
    src = DOT_HEAD % (rankdir, splines) + body + "\n}\n"
    with tempfile.TemporaryDirectory() as td:
        dp, sp = os.path.join(td, "g.dot"), os.path.join(td, "g.svg")
        open(dp, "w").write(src)
        subprocess.run(["dot", "-Tsvg", dp, "-o", sp], check=True)
        d = svg2rlg(sp)
    return scale_to(d, maxw, maxh)

def c(cat):
    """Graphviz node colour attributes for a category."""
    st, fl = CAT[cat]
    return f'color="{st}", fillcolor="{fl}"'
