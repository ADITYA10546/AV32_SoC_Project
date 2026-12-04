"""Hand-placed vector diagrams for the AV32 book (reportlab graphics)."""
from reportlab.graphics.shapes import Drawing, Line, PolyLine, Polygon, Rect, String
from reportlab.lib import colors
from pdfkit import CAT, INK, MUTED, ACCENT, ACCENT2

def _c(h):
    return h if isinstance(h, colors.Color) else colors.HexColor(h)

class Fig:
    def __init__(self, w, h):
        self.d = Drawing(w, h)

    def box(self, x, y, w, h, title, sub=None, cat="neutral", fs=8.5, sfs=6.4, r=5, bold=True):
        st, fl = CAT[cat]
        self.d.add(Rect(x, y, w, h, rx=r, ry=r, strokeColor=_c(st), fillColor=_c(fl), strokeWidth=1))
        lines = title.split("\n")
        n = len(lines) + (len(sub.split("\n")) if sub else 0)
        ty = y + h / 2 + (n - 1) * 4.6 - 2.8
        for t in lines:
            self.d.add(String(x + w / 2, ty, t, fontName="Lato-Bold" if bold else "Lato", fontSize=fs,
                              textAnchor="middle", fillColor=_c(st)))
            ty -= fs + 1.2
        if sub:
            for t in sub.split("\n"):
                self.d.add(String(x + w / 2, ty + 1, t, fontName="Lato", fontSize=sfs,
                                  textAnchor="middle", fillColor=INK))
                ty -= sfs + 1.6

    def text(self, x, y, t, fs=6.5, color=MUTED, anchor="start", font="Lato"):
        self.d.add(String(x, y, t, fontName=font, fontSize=fs, textAnchor=anchor, fillColor=color))

    def arrow(self, pts, color=INK, w=0.9, head=True, both=False, dash=None):
        col = color if not isinstance(color, str) else _c(color)
        self.d.add(PolyLine(pts, strokeColor=col, strokeWidth=w, strokeDashArray=dash))
        if head:
            self._head(pts[-4], pts[-3], pts[-2], pts[-1], col)
        if both:
            self._head(pts[2], pts[3], pts[0], pts[1], col)

    def _head(self, x1, y1, x2, y2, col, s=4.2):
        import math
        a = math.atan2(y2 - y1, x2 - x1)
        p1 = (x2 - s * math.cos(a - 0.42), y2 - s * math.sin(a - 0.42))
        p2 = (x2 - s * math.cos(a + 0.42), y2 - s * math.sin(a + 0.42))
        self.d.add(Polygon([x2, y2, p1[0], p1[1], p2[0], p2[1]], fillColor=col, strokeColor=col,
                           strokeWidth=0.2))


def soc_diagram():
    f = Fig(492, 470)
    ibus, dbus, irqc, rstc = "#2563EB", "#111827", "#DC2626", "#7C3AED"
    # core and reset
    f.box(160, 400, 175, 55, "AV32 RISC-V core", "RV32IM_Zicsr_Zifencei, 5-stage pipeline\nmachine mode, precise traps, WFI",
          "cpu", fs=10)
    f.box(8, 400, 120, 55, "Reset generator", "POR synchronizer, reset cause\nrequests: WDT (TIMG0), SW (SYSCON)\nstretched, glitch-free reset", "sys")
    f.text(64, 395, "sys_rst_n → every block", 6.2, _c(rstc), "middle")
    f.arrow([64, 453, 64, 462], _c(rstc))
    f.text(64, 465, "por_n pin", 6.2, _c(rstc), "middle")
    # buses
    f.box(30, 318, 130, 40, "I-bus interconnect", "AHB-Lite, 2 slaves + default slave", "bus")
    f.box(330, 318, 130, 40, "D-bus interconnect", "AHB-Lite, 3 slaves + default slave", "bus")
    f.arrow([190, 400, 190, 375, 95, 375, 95, 358], _c(ibus), 1.3)
    f.text(140, 379, "instruction fetch (AHB-Lite master)", 6.2, _c(ibus), "middle")
    f.arrow([305, 400, 305, 375, 395, 375, 395, 358], _c(dbus), 1.3, both=True)
    f.text(352, 379, "loads / stores (AHB-Lite master)", 6.2, _c(dbus), "middle")
    # memories
    f.box(125, 240, 105, 46, "Boot ROM 16 KB", "0x4000_0000 (reset vector)\ndual-port block RAM", "mem")
    f.box(245, 240, 105, 46, "SRAM 64 KB", "0x3FC8_0000\ndual-port, byte writes", "mem")
    f.arrow([70, 318, 70, 300, 150, 300, 150, 286], _c(ibus), 1.1)
    f.arrow([110, 318, 110, 306, 270, 306, 270, 286], _c(ibus), 1.1)
    f.text(152, 289, "A", 6, _c(ibus))
    f.text(272, 289, "A", 6, _c(ibus))
    f.arrow([350, 318, 350, 296, 205, 296, 205, 286], _c(dbus), 1.1, both=True)
    f.arrow([370, 318, 370, 292, 325, 292, 325, 286], _c(dbus), 1.1, both=True)
    f.text(207, 289, "B", 6, _c(dbus))
    f.text(327, 289, "B", 6, _c(dbus))
    f.box(372, 240, 108, 46, "AHB → APB bridge", "AHB-Lite slave, APB3 master\n1 wait state per access", "bus")
    f.arrow([435, 318, 435, 286], _c(dbus), 1.1, both=True)
    # APB bus
    f.d.add(Rect(15, 200, 455, 14, rx=3, ry=3, strokeColor=_c("#475569"), fillColor=_c("#CBD5E1"),
                 strokeWidth=0.8))
    f.text(247, 204, "APB bus + slot decoder  (0x6000_0000 + slot x 4 KB, unmapped slot = PSLVERR)",
           6.6, INK, "middle", "Lato-Bold")
    f.arrow([414, 240, 414, 214], _c(dbus), 1.1, both=True)
    # peripherals
    names = [("UART0", "0x6000_0000"), ("UART1", "0x6000_1000"), ("SPI2", "0x6000_2000"),
             ("I2C0", "0x6000_3000"), ("GPIO", "0x6000_4000"), ("LEDC", "0x6000_5000"),
             ("TIMG0", "0x6000_6000"), ("SYSTIMER", "0x6000_7000"), ("INTC", "0x6000_8000"),
             ("SYSCON", "0x6000_9000")]
    px = 15
    for i, (n, a) in enumerate(names):
        cat = "per" if i < 6 else "sys"
        f.box(px + i * 46.8, 140, 44, 40, n, a, cat, fs=7.4, sfs=5.4)
        f.arrow([px + i * 46.8 + 22, 200, px + i * 46.8 + 22, 180], _c("#475569"), 0.8, both=True)
    # GPIO matrix
    f.box(15, 70, 275, 40, "GPIO matrix + IO controller (av32_gpio)",
          "any peripheral signal → any pin, any pin → any input; W1TS/W1TC, open drain, pin IRQs",
          "io", fs=8.4)
    for i in range(4):
        x = px + i * 46.8 + 22
        f.arrow([x, 140, x, 110], _c("#047857"), 0.8, both=True)
    f.arrow([px + 5 * 46.8 + 22, 140, px + 5 * 46.8 + 22, 120, 280, 120, 280, 110], _c("#047857"), 0.8)
    f.arrow([px + 4 * 46.8 + 22, 140, px + 4 * 46.8 + 22, 110], _c("#B91C1C"), 0.8, both=True)
    f.box(15, 12, 275, 30, "22 GPIO pads (av32_chip: tri-state I/O cells)", None, "io", fs=8)
    f.arrow([152, 70, 152, 42], _c("#B91C1C"), 1.2, both=True)
    f.text(158, 54, "out / oe / in", 6.2, _c("#B91C1C"))
    # interrupts
    f.box(310, 70, 170, 40, "Interrupt wiring", "UART, SPI, I2C, GPIO, LEDC, TIMG → INTC\nINTC → MEIP;  SYSTIMER → MTIP / MSIP",
          "neutral", fs=8)
    f.arrow([px + 8 * 46.8 + 22, 140, px + 8 * 46.8 + 22, 128, 486, 128, 486, 430, 335, 430], _c(irqc), 1.1)
    f.text(340, 433, "MEIP (from INTC)", 6.2, _c(irqc))
    f.arrow([px + 7 * 46.8 + 22, 140, px + 7 * 46.8 + 22, 133, 476, 133, 476, 417, 335, 417], _c(irqc), 1.1,
            dash=[2, 1.5])
    f.text(340, 409, "MTIP / MSIP, mtime (from SYSTIMER)", 6.2, _c(irqc))
    return f.d


def pipeline_diagram():
    f = Fig(490, 300)
    stages = [("IF", "Instruction fetch"), ("ID", "Decode / issue"), ("EX", "Execute"),
              ("MEM", "Memory address"), ("WB", "Write-back / commit")]
    xs = [10, 105, 200, 300, 395]
    w = 85
    for (s, d), x in zip(stages, xs):
        f.d.add(Rect(x, 30, w, 235, rx=6, ry=6, strokeColor=_c("#CBD5E1"), fillColor=_c("#F8FAFC"),
                     strokeWidth=0.8))
        f.text(x + w / 2, 272, s, 11, ACCENT, "middle", "Lato-Black")
        f.text(x + w / 2, 260, d, 6.6, MUTED, "middle")
    # pipeline registers
    for x, n in [(97, "queue"), (192, "ID/EX"), (292, "EX/MEM"), (387, "MEM/WB")]:
        f.d.add(Rect(x - 2, 40, 6, 210, strokeColor=_c("#64748B"), fillColor=_c("#94A3B8"), strokeWidth=0.5))
        f.text(x + 1, 33, n, 5.6, MUTED, "middle")
    f.box(15, 185, 75, 55, "Fetch unit", "AHB-Lite I-master\nPC, issue policy\n2-entry queue", "cpu", 8, 5.9)
    f.box(15, 110, 75, 45, "Redirect", "branch (EX)\ntrap/MRET (WB)\ninterrupt (ID)", "neutral", 7.6, 5.8)
    f.box(110, 200, 75, 40, "Decoder", "RV32IM + Zicsr\nillegal detection", "cpu", 8, 5.9)
    f.box(110, 145, 75, 45, "Register file", "x0..x31, 2R / 1W\nwrite-through bypass", "cpu", 8, 5.9)
    f.box(110, 85, 75, 50, "Hazard + issue", "load-use stall\nWFI, irq drain\nfwd select precompute", "neutral", 7.6, 5.8)
    f.box(205, 200, 75, 40, "Forward muxes", "MEM / WB bypass", "cpu", 8, 5.9)
    f.box(205, 145, 75, 45, "ALU + branch", "ADD..AND, compare\ntarget, misalign check", "cpu", 8, 5.9)
    f.box(205, 85, 75, 50, "MUL / DIV", "2-cycle multiply\n34-cycle divide", "cpu", 8, 5.9)
    f.box(305, 175, 75, 55, "AHB address\nphase", "HADDR, HTRANS\nHWRITE, HSIZE\ncancel on older trap", "bus", 7.8, 5.8)
    f.box(400, 200, 75, 40, "AHB data phase", "HWDATA / HRDATA\nload align, bus error", "bus", 7.4, 5.8)
    f.box(400, 145, 75, 45, "CSR file", "mstatus, mtvec, mepc\nmcause, counters", "sys", 8, 5.9)
    f.box(400, 85, 75, 50, "Commit / trap", "precise exceptions\nMRET, FENCE.I\nregister write", "sys", 7.8, 5.8)
    # forward paths
    f.arrow([342, 175, 342, 160, 286, 160, 286, 228, 280, 228], _c(ACCENT2), 1, dash=[2.5, 1.5])
    f.arrow([437, 240, 437, 247, 284, 247, 284, 234, 280, 234], _c(ACCENT2), 1, dash=[2.5, 1.5])
    f.text(342, 150, "forwarding of early results", 6, _c(ACCENT2), "middle")
    # RF write
    f.arrow([420, 85, 420, 75, 188, 75, 188, 167, 185, 167], _c("#047857"), 0.9)
    f.text(300, 78, "register write (+ bypass to ID)", 6, _c("#047857"), "middle")
    # redirect paths
    f.arrow([205, 160, 201, 160, 201, 60, 52, 60, 52, 110], _c("#DC2626"), 1)
    f.text(125, 63, "taken branch / jump (2-cycle penalty)", 6, _c("#DC2626"), "middle")
    f.arrow([437, 85, 437, 48, 40, 48, 40, 110], _c("#DC2626"), 1)
    f.text(240, 51, "trap / MRET / FENCE.I: flush IF..MEM", 6, _c("#DC2626"), "middle")
    f.arrow([52, 155, 52, 185], _c("#DC2626"), 1)
    # bus labels
    f.text(52, 248, "I-bus", 6.3, _c("#2563EB"), "middle", "Lato-Bold")
    f.text(342, 237, "D-bus", 6.3, _c("#111827"), "middle", "Lato-Bold")
    return f.d
