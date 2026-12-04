#!/usr/bin/env python3
"""AV32 golden model: a small RV32IM instruction-set simulator used for co-simulation.

It executes a ROM + SRAM image exactly like the RTL and produces the same retire trace
("pc" or "pc xN=value" per retired instruction). Execution stops at the store to
SYSCON SW_STATUS (0x6000901C), which is how test programs end.
"""
M32 = 0xFFFFFFFF


def sx(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


class ISS:
    def __init__(self, rom_words, sram_words):
        self.mem = {}
        for i, w in enumerate(rom_words):
            self.mem[0x40000000 + 4 * i] = w
        for i, w in enumerate(sram_words):
            self.mem[0x3FC80000 + 4 * i] = w
        self.x = [0] * 32
        self.pc = 0x40000000
        self.csr = {0x340: 0}
        self.trace = []
        self.done = None

    # ---------------------------------------------------------------- memory
    def ld(self, a, size, signed):
        w = self.mem.get(a & ~3, 0)
        v = (w >> (8 * (a & 3))) & ((1 << (8 * size)) - 1)
        return sx(v, 8 * size) & M32 if signed else v

    def st(self, a, size, v):
        if a == 0x6000901C:
            self.done = v
            return
        base, sh = a & ~3, 8 * (a & 3)
        mask = ((1 << (8 * size)) - 1) << sh
        w = self.mem.get(base, 0)
        self.mem[base] = (w & ~mask & M32) | ((v << sh) & mask)

    # ---------------------------------------------------------------- execute one instruction
    def step(self):
        pc, i = self.pc, self.mem.get(self.pc, 0)
        op, rd, f3 = i & 0x7F, (i >> 7) & 31, (i >> 12) & 7
        rs1, rs2, f7 = self.x[(i >> 15) & 31], self.x[(i >> 20) & 31], i >> 25
        imm_i = sx(i >> 20, 12)
        npc, val = (pc + 4) & M32, None
        if op == 0x37:
            val = i & 0xFFFFF000
        elif op == 0x17:
            val = (pc + (i & 0xFFFFF000)) & M32
        elif op == 0x6F:
            imm = sx(((i >> 31) << 20) | (((i >> 12) & 0xFF) << 12) | (((i >> 20) & 1) << 11)
                     | (((i >> 21) & 0x3FF) << 1), 21)
            val, npc = npc, (pc + imm) & M32
        elif op == 0x67:
            val, npc = npc, (rs1 + imm_i) & M32 & ~1
        elif op == 0x63:
            imm = sx(((i >> 31) << 12) | (((i >> 7) & 1) << 11) | (((i >> 25) & 0x3F) << 5)
                     | (((i >> 8) & 0xF) << 1), 13)
            s1, s2 = sx(rs1, 32), sx(rs2, 32)
            take = {0: rs1 == rs2, 1: rs1 != rs2, 4: s1 < s2, 5: s1 >= s2,
                    6: rs1 < rs2, 7: rs1 >= rs2}[f3]
            if take:
                npc = (pc + imm) & M32
        elif op == 0x03:
            a = (rs1 + imm_i) & M32
            val = self.ld(a, {0: 1, 1: 2, 2: 4, 4: 1, 5: 2}[f3], f3 < 4)
        elif op == 0x23:
            a = (rs1 + sx(((i >> 25) << 5) | ((i >> 7) & 31), 12)) & M32
            self.st(a, {0: 1, 1: 2, 2: 4}[f3], rs2)
        elif op == 0x13 or op == 0x33:
            b = rs2 if op == 0x33 else imm_i & M32
            if op == 0x33 and f7 == 1:
                val = self.muldiv(f3, rs1, rs2)
            else:
                alt = (f7 == 0x20) and (op == 0x33 or f3 == 5)
                sh = b & 31
                val = {0: (rs1 - b) if alt else (rs1 + b), 1: rs1 << sh,
                       2: int(sx(rs1, 32) < sx(b, 32)), 3: int(rs1 < (b & M32)),
                       4: rs1 ^ b, 5: (sx(rs1, 32) >> sh) if alt else (rs1 >> sh),
                       6: rs1 | b, 7: rs1 & b}[f3] & M32
        elif op == 0x0F:
            pass
        elif op == 0x73 and f3 in (1, 2, 3, 5, 6, 7):
            c = i >> 20
            old = self.csr.get(c, 0)
            src = ((i >> 15) & 31) if f3 & 4 else rs1
            new = {1: src, 2: old | src, 3: old & ~src}[f3 & 3]
            if (f3 & 3) == 1 or ((i >> 15) & 31):
                self.csr[c] = new & M32
            val = old
        else:
            raise RuntimeError(f"ISS: unsupported instruction {i:08x} at {pc:08x}")
        if val is not None and rd:
            self.x[rd] = val & M32
            self.trace.append(f"{pc:08x} x{rd}={val & M32:08x}")
        else:
            self.trace.append(f"{pc:08x}")
        self.pc = npc

    @staticmethod
    def muldiv(f3, a, b):
        sa, sb = sx(a, 32), sx(b, 32)
        if f3 == 0: return (a * b) & M32
        if f3 == 1: return ((sa * sb) >> 32) & M32
        if f3 == 2: return ((sa * b) >> 32) & M32
        if f3 == 3: return ((a * b) >> 32) & M32
        if b == 0:
            return M32 if f3 in (4, 5) else a
        if f3 == 4:
            if sa == -2**31 and sb == -1: return a
            q = abs(sa) // abs(sb)
            return (-q if (sa < 0) != (sb < 0) else q) & M32
        if f3 == 5: return a // b
        if f3 == 6:
            if sa == -2**31 and sb == -1: return 0
            r = abs(sa) % abs(sb)
            return (-r if sa < 0 else r) & M32
        return a % b

    def run(self, limit=200000):
        while self.done is None and len(self.trace) < limit:
            self.step()
        return self.trace
