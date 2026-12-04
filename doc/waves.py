"""Waveform figures for the AV32 book, drawn from the real simulation VCD files."""
import re, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager

for f in ["/usr/share/fonts/truetype/lato/Lato-Regular.ttf", "/usr/share/fonts/truetype/lato/Lato-Bold.ttf"]:
    font_manager.fontManager.addfont(f)
plt.rcParams.update({"font.family": "Lato", "font.size": 8, "axes.linewidth": 0.6})
OUT = "/home/claude/av32/doc/fig/"
BLUE, RED, GRN, ORG, GRY, INK = "#2563EB", "#DC2626", "#047857", "#E07A1F", "#9CA3AF", "#1F2937"


def read_vcd(path):
    """Returns {signal: [(time_ns, value)]}."""
    ids, sig, t = {}, {}, 0
    scope, div = [], 1
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if line.startswith("$timescale") or line in ("1ps", "1ns", "1ps $end", "1ns $end"):
                if "ps" in line:
                    div = 1000
            if line.startswith("$scope"):
                scope.append(line.split()[2])
            elif line.startswith("$upscope"):
                scope.pop()
            elif line.startswith("$var"):
                p = line.split()
                name = p[4]
                ids.setdefault(p[3], []).append(name)
                sig[name] = []
            elif line.startswith("#"):
                t = int(line[1:]) // div
            elif line and line[0] in "01xzXZ" and not line.startswith("$"):
                for n in ids.get(line[1:], []):
                    sig[n].append((t, line[0]))
            elif line and line[0] in "bB":
                v, i = line[1:].split()
                for n in ids.get(i, []):
                    sig[n].append((t, v))
    return sig


def bit(trans, i, width=22):
    out, last = [], None
    for t, v in trans:
        v = v.rjust(width, v[0] if v[0] in "xz" else "0")
        b = v[width - 1 - i]
        if b != last:
            out.append((t, b))
            last = b
    return out


def value_at(trans, t):
    v = None
    for tt, vv in trans:
        if tt > t:
            break
        v = vv
    return v


def edges(trans, kind):
    r = []
    for (t0, a), (t1, b) in zip(trans, trans[1:]):
        if kind == "fall" and a in "1z" and b == "0":
            r.append(t1)
        if kind == "rise" and a == "0" and b in "1z":
            r.append(t1)
    return r


def draw_digital(ax, trans, t0, t1, y, color=BLUE, label=None, scale=1e-3):
    xs, ys = [], []
    lv = {"0": 0, "1": 1, "z": 0.5, "x": 0.5}
    cur = value_at(trans, t0) or "x"
    xs.append(t0 * scale)
    ys.append(y + 0.75 * lv.get(cur.lower(), 0.5))
    for t, v in trans:
        if t0 < t < t1:
            xs += [t * scale, t * scale]
            ys += [ys[-1], y + 0.75 * lv.get(v.lower(), 0.5)]
    xs.append(t1 * scale)
    ys.append(ys[-1])
    ax.plot(xs, ys, color=color, lw=1.1, solid_joinstyle="miter")
    if label:
        ax.text(t0 * scale - (t1 - t0) * scale * 0.012, y + 0.35, label, ha="right", va="center",
                fontsize=8, fontweight="bold", color=INK)


def draw_bus(ax, segs, y, label, scale=1e-3, color=BLUE):
    """segs: [(t_start, t_end, text_or_None)]"""
    for a, b, txt in segs:
        a, b = a * scale, b * scale
        e = min((b - a) * 0.15, 0.02)
        if txt is None:
            ax.plot([a, b], [y + 0.375, y + 0.375], color=GRY, lw=0.8)
            continue
        ax.fill([a, a + e, b - e, b, b - e, a + e], [y + 0.375, y + 0.75, y + 0.75, y + 0.375, y, y],
                facecolor="#EFF6FF", edgecolor=color, lw=0.8)
        ax.text((a + b) / 2, y + 0.37, txt, ha="center", va="center", fontsize=6.3, color=INK)
    ax.text(segs[0][0] * scale - (segs[-1][1] - segs[0][0]) * scale * 0.012, y + 0.35, label,
            ha="right", va="center", fontsize=8, fontweight="bold", color=INK)


def finish(fig, ax, path, xlabel="time (µs)"):
    ax.set_yticks([])
    for s in ("left", "right", "top"):
        ax.spines[s].set_visible(False)
    ax.set_xlabel(xlabel)
    fig.tight_layout()
    fig.savefig(path, dpi=220)
    plt.close(fig)


def pads():
    sig = read_vcd("/home/claude/av32/build/pads.vcd")
    g = sig["gpio"]
    # ---------------- UART0 TX: the 'A' of "AV32 boot"
    tx = bit(g, 21)
    bitns = 640
    falls = edges(tx, "fall")
    chosen = None
    for f0 in falls:
        bits = [value_at(tx, f0 + bitns // 2 + bitns * (k + 1)) for k in range(8)]
        val = sum((1 << k) for k, b in enumerate(bits) if b == "1")
        if val == ord("A"):
            chosen = f0
            break
    t0, t1 = chosen - 500, chosen + 10.5 * bitns
    fig, ax = plt.subplots(figsize=(7.2, 1.55))
    draw_digital(ax, tx, t0, t1, 0, BLUE, "U0TXD\n(GPIO21)")
    names = ["start"] + [f"D{k}" for k in range(8)] + ["stop"]
    for k, n in enumerate(names):
        a = (chosen + k * bitns) / 1e3
        ax.axvline(a, color=GRY, lw=0.4, ls=":")
        v = value_at(tx, chosen + k * bitns + bitns // 2)
        ax.text(a + bitns / 2e3, 0.95, f"{n}\n{v}", ha="center", va="bottom", fontsize=6.4,
                color=ORG if n in ("start", "stop") else INK)
    ax.set_ylim(-0.2, 1.35)
    ax.set_title("UART0 transmitting 'A' (0x41, LSB first) at 1.5625 Mbaud, 8N1", fontsize=8.5)
    finish(fig, ax, OUT + "wave_uart.png")
    # ---------------- SPI mode 0 (first transfer)
    sck, mosi, cs = bit(g, 5), bit(g, 6), bit(g, 7)
    c0 = edges(cs, "fall")[0]
    t0, t1 = c0 - 150, c0 + 2 * 1280 + 300
    fig, ax = plt.subplots(figsize=(7.2, 2.1))
    draw_digital(ax, cs, t0, t1, 2.2, RED, "CS (GPIO7)")
    draw_digital(ax, sck, t0, t1, 1.1, BLUE, "SCK (GPIO5)")
    draw_digital(ax, mosi, t0, t1, 0, GRN, "MOSI = MISO\n(GPIO6)")
    for k, by in enumerate([0xA5, 0x3C]):
        ax.text((c0 + 80 + k * 1280 + 640) / 1e3, -0.35, f"byte {k}: 0x{by:02X}", ha="center",
                fontsize=7, color=GRN)
    ax.set_ylim(-0.55, 3.1)
    ax.set_title("SPI2, mode 0, SCK = clk/8: two back-to-back bytes, MOSI looped back to MISO "
                 "through one pad", fontsize=8.5)
    finish(fig, ax, OUT + "wave_spi.png")
    # ---------------- I2C: START + address 0x50/W + ACK + stretch
    scl, sda = bit(g, 9), bit(g, 8)
    st = None
    for (ta, a), (tb, b) in zip(sda, sda[1:]):
        if a in "1z" and b == "0" and value_at(scl, tb) in ("1", "z"):
            st = tb
            break
    t0, t1 = st - 600, st + 7800
    fig, ax = plt.subplots(figsize=(7.2, 1.85))
    draw_digital(ax, scl, t0, t1, 1.1, BLUE, "SCL (GPIO9)")
    draw_digital(ax, sda, t0, t1, 0, GRN, "SDA (GPIO8)")
    ax.annotate("START", (st / 1e3, 0.75), (st / 1e3 - 0.35, 1.95), fontsize=6.8, color=ORG,
                arrowprops=dict(arrowstyle="->", color=ORG, lw=0.7))
    rises = [r for r in edges(scl, "rise") if r > st][:9]
    lab = ["A6", "A5", "A4", "A3", "A2", "A1", "A0", "R/W", "ACK"]
    for r, l in zip(rises, lab):
        ax.text(r / 1e3 + 0.12, -0.33, l, ha="center", fontsize=6.3, color=ORG if l == "ACK" else INK)
    if len(rises) == 9:
        fl = [f for f in edges(scl, "fall") if f > rises[8]][0]
        nxt = [r for r in edges(scl, "rise") if r > fl][0]
        ax.annotate("slave stretches SCL", ((fl + nxt) / 2e3, 1.1), ((fl + nxt) / 2e3 - 0.6, 2.05),
                    fontsize=6.8, color=RED, arrowprops=dict(arrowstyle="->", color=RED, lw=0.7))
    ax.set_ylim(-0.55, 2.35)
    ax.set_title("I2C master: START, address 0x50 + write, ACK from the EEPROM model, "
                 "then clock stretching", fontsize=8.5)
    finish(fig, ax, OUT + "wave_i2c.png")
    # ---------------- PWM
    pw = bit(g, 4)
    r = edges(pw, "rise")
    r = [x for x in r if x > r[0] + 20000]
    t0, t1 = r[0] - 1500, r[0] + 3 * 5120 + 500
    fig, ax = plt.subplots(figsize=(7.2, 1.25))
    draw_digital(ax, pw, t0, t1, 0, GRN, "LEDC CH0\n(GPIO4)")
    for k in range(3):
        ax.annotate("", ((r[0] + k * 5120) / 1e3, 0.9), ((r[0] + k * 5120 + 1280) / 1e3, 0.9),
                    arrowprops=dict(arrowstyle="<->", color=ORG, lw=0.6))
        ax.text((r[0] + k * 5120 + 640) / 1e3, 0.97, "1.28 µs", ha="center", fontsize=6.2,
                color=ORG)
    ax.set_ylim(-0.2, 1.3)
    ax.set_title("LEDC: 8-bit PWM, duty 64/256 = 25 %, hpoint 16, period 256 clocks = 5.12 µs",
                 fontsize=8.5)
    finish(fig, ax, OUT + "wave_pwm.png")


def pipeline():
    sig = read_vcd("/home/claude/av32/build/core.vcd")
    clk = sig["clk"]
    pos = [t for t, v in clk if v == "1"]
    red = sig["ex_redirect"]
    # first window: taken jumps in the .bss clearing loop
    jt = [t for t, v in red if v == "1"]
    stl = [t for t, v in sig["stall_all"] if v == "1"]
    hz = [t for t, v in sig["hz_use"] if v == "1"]
    def window(t_start, ncyc, title, path):
        i0 = max(k for k, t in enumerate(pos) if t <= t_start)
        cyc = pos[i0:i0 + ncyc + 1]
        t0, t1 = cyc[0], cyc[-1]
        fig, ax = plt.subplots(figsize=(7.2, 3.05))
        y = 7.7
        rows = [("IF/ID", "f_valid", "f_pc"), ("EX", "ex_valid", "ex_pc"),
                ("MEM", "mem_valid", "mem_pc"), ("WB", "wb_valid", "wb_pc")]
        for lab, vn, pn in rows:
            segs = []
            for a, b in zip(cyc, cyc[1:]):
                v = value_at(sig[vn], a + 1)
                p = value_at(sig[pn], a + 1)
                txt = None if v != "1" or p is None or "x" in p else "%03x" % (int(p, 2) & 0xFFF)
                segs.append((a, b, txt))
            draw_bus(ax, segs, y, lab, color=BLUE)
            y -= 1.15
        for lab, n, col in [("hazard stall", "hz_use", ORG), ("branch redirect", "ex_redirect", RED),
                            ("bus wait (stall_all)", "stall_all", GRN)]:
            draw_digital(ax, sig[n], t0, t1, y, col, lab)
            y -= 1.0
        for a in cyc:
            ax.axvline(a / 1e3, color="#E5E7EB", lw=0.4, zorder=0)
        ax.set_ylim(y + 0.6, 8.75)
        ax.set_title(title, fontsize=8.5)
        finish(fig, ax, path)
    window(jt[0] - 3 * 20 - 1, 24, "Pipeline view (PC[11:0] per stage): taken jumps in the "
           ".bss clearing loop flush IF/ID, leaving 2 bubbles", OUT + "wave_pipe_branch.png")
    window(hz[0] - 8 * 20 - 1, 24, "Pipeline view: APB peripheral accesses (bridge wait states freeze "
           "the back end) and a load-use hazard stalling ID", OUT + "wave_pipe_stall.png")


if __name__ == "__main__":
    pads()
    pipeline()
    print("waves done")
