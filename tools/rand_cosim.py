#!/usr/bin/env python3
"""Constrained-random co-simulation: random RV32IM programs run on the RTL and on the
Python ISS; every retired instruction (PC and register write) and the final data memory
must match exactly."""
import pathlib, random, subprocess, sys
from iss import ISS

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "cosim"
OUT.mkdir(parents=True, exist_ok=True)
SRAM, DATA = 0x3FC80000, 0x3FC88000        # code at SRAM base, 2 KB data window at +32 KB


def R(f7, rs2, rs1, f3, rd, op): return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op
def I(imm, rs1, f3, rd, op): return ((imm & 0xFFF) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op
def S(imm, rs2, rs1, f3): return (((imm >> 5) & 0x7F) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((imm & 31) << 7) | 0x23
def B(imm, rs2, rs1, f3):
    return (((imm >> 12) & 1) << 31) | (((imm >> 5) & 0x3F) << 25) | (rs2 << 20) | (rs1 << 15) | \
           (f3 << 12) | (((imm >> 1) & 0xF) << 8) | (((imm >> 11) & 1) << 7) | 0x63
def U(imm, rd, op): return (imm & 0xFFFFF000) | (rd << 7) | op
def J(imm, rd):
    return (((imm >> 20) & 1) << 31) | (((imm >> 1) & 0x3FF) << 21) | (((imm >> 11) & 1) << 20) | \
           (((imm >> 12) & 0xFF) << 12) | (rd << 7) | 0x6F


def li(rd, v):
    lo = v & 0xFFF
    hi = (v + 0x800) & 0xFFFFF000
    return [U(hi, rd, 0x37), I(lo, rd, 0, rd, 0x13)]


def gen(seed, n):
    """Random program as a list of units; branch/jump targets are always unit boundaries,
    so control flow can never land inside a multi-instruction group (auipc + jalr)."""
    rnd = random.Random(seed)
    reg = lambda: rnd.randint(1, 7) if rnd.random() < 0.7 else rnd.randint(1, 30)   # dense deps
    units = []
    for r in range(1, 31):
        units.append(li(r, rnd.choice([0, 1, 0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, rnd.getrandbits(32)])))
    units.append(li(31, DATA))                                  # x31 = data base (never written)
    count = sum(len(u) for u in units)
    while count < n:
        k = rnd.random()
        if k < 0.30:                                           # register-register ALU / M
            f7, f3 = rnd.choice([(0, f) for f in range(8)] + [(0x20, 0), (0x20, 5)] + [(1, f) for f in range(8)] * 2)
            u = [R(f7, reg(), reg(), f3, reg(), 0x33)]
        elif k < 0.48:                                         # register-immediate ALU
            f3 = rnd.randrange(8)
            imm = rnd.getrandbits(12)
            if f3 == 1: imm &= 31
            if f3 == 5: imm = (imm & 31) | (0x400 if rnd.random() < 0.5 else 0)
            u = [I(imm, reg(), f3, reg(), 0x13)]
        elif k < 0.53:
            u = [U(rnd.getrandbits(32), reg(), rnd.choice([0x37, 0x17]))]
        elif k < 0.68:                                         # loads (aligned)
            f3 = rnd.choice([0, 1, 2, 4, 5])
            size = {0: 1, 1: 2, 2: 4, 4: 1, 5: 2}[f3]
            u = [I(rnd.randrange(0, 2048 // size) * size - 1024 // size * size, 31, f3, reg(), 0x03)]
        elif k < 0.80:                                         # stores (aligned)
            f3 = rnd.choice([0, 1, 2])
            size = 1 << f3
            u = [S(rnd.randrange(0, 2048 // size) * size - 1024 // size * size, reg(), 31, f3)]
        elif k < 0.90:                                         # forward branch over 1-4 units
            u = ("B", rnd.choice([0, 1, 4, 5, 6, 7]), reg(), reg(), rnd.randint(1, 4))
        elif k < 0.94:                                         # forward jal over 1-4 units
            u = ("J", reg(), rnd.randint(1, 4))
        elif k < 0.97:                                         # auipc + jalr over one nop
            t = rnd.randint(1, 30)
            u = [U(0, t, 0x17), I(12, t, 0, reg(), 0x67), I(0, 0, 0, 0, 0x13)]
        else:                                                  # CSR read-modify-write on mscratch
            f3 = rnd.choice([1, 2, 3, 5, 6, 7])
            u = [I(0x340, reg() if f3 < 4 else rnd.randint(0, 31), f3, reg(), 0x73)]
        units.append(u)
        count += 1 if isinstance(u, tuple) else len(u)
    units.append(li(5, 0x60009000) + li(6, 0x600D0001) + [S(0x1C, 6, 5, 2), J(0, 0)])
    starts, pos = [], 0
    for u in units:
        starts.append(pos)
        pos += 1 if isinstance(u, tuple) else len(u)
    prog = []
    for i, u in enumerate(units):
        if isinstance(u, tuple):
            tgt = starts[min(i + 1 + u[-1], len(units) - 1)]
            off = 4 * (tgt - starts[i])
            prog.append(B(off, u[3], u[2], u[1]) if u[0] == "B" else J(off, u[1]))
        else:
            prog += u
    data = [rnd.getrandbits(32) for _ in range(512)]
    return prog, data


def main():
    nprog = int(sys.argv[1]) if len(sys.argv) > 1 else 20
    ninst = int(sys.argv[2]) if len(sys.argv) > 2 else 1500
    rom = [0x3FC802B7, 0x00028067]
    total, bad = 0, 0
    for seed in range(nprog):
        prog, data = gen(seed, ninst)
        sram = [0] * 16384
        sram[:len(prog)] = prog
        sram[0x2000 - 256:0x2000 + 256] = data                # +/-1 KB around DATA
        hexf = OUT / f"rand{seed}.hex"
        hexf.write_text("".join(f"{w:08x}\n" for w in sram))
        trf, dmp = OUT / f"rand{seed}.trace", OUT / f"rand{seed}.dump"
        r = subprocess.run(["vvp", "-n", str(ROOT / "build/tb.vvp"), f"+rom={ROOT/'isa/boot_stub.hex'}",
                            f"+sram={hexf}", f"+trace={trf}", f"+dump={dmp}", "+max_cycles=400000"],
                           capture_output=True, text=True)
        iss = ISS(rom, sram)
        exp = iss.run()
        rtl = [t.strip() for t in trf.read_text().splitlines()]
        mism = next((j for j, e in enumerate(exp) if j >= len(rtl) or rtl[j] != e), None)
        memok = True
        words = [int(w, 16) if "x" not in w.lower() else -1
                 for l in dmp.read_text().splitlines() if l.strip() and not l.startswith("//")
                 for w in l.split()]
        for a in range(DATA - 1024, DATA + 1024, 4):
            if words[(a - SRAM) // 4] != iss.mem.get(a, 0):
                memok = False
                break
        ok = mism is None and memok and "*** PASS ***" in r.stdout and iss.done == 0x600D0001
        total += len(exp)
        bad += not ok
        cyc = [l for l in r.stdout.splitlines() if "cycles=" in l]
        print(f"seed {seed:3d}: {'OK ' if ok else 'BAD'} {len(exp):5d} retired  "
              f"{cyc[0].split('] ')[1] if cyc else ''}" +
              ("" if mism is None else f"  first mismatch #{mism}: iss='{exp[mism]}' rtl='{rtl[mism] if mism < len(rtl) else None}'") +
              ("" if memok else "  MEMORY MISMATCH"))
    print(f"co-simulation: {nprog - bad}/{nprog} programs matched, {total} instructions compared")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
