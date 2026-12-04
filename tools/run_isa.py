#!/usr/bin/env python3
"""Build and run the official riscv-tests (rv32ui + rv32um) on the AV32 SoC testbench."""
import os, pathlib, subprocess, sys, concurrent.futures as cf
ROOT = pathlib.Path(__file__).resolve().parent.parent
# clone https://github.com/riscv-software-src/riscv-tests next to this project, or set RISCV_TESTS
RT = pathlib.Path(os.environ.get("RISCV_TESTS", str(ROOT.parent / "riscv-tests"))) / "isa"
OUT = ROOT / "build" / "isa"
OUT.mkdir(parents=True, exist_ok=True)
CC = ["clang", "--target=riscv32-unknown-elf", "-march=rv32im", "-mabi=ilp32", "-nostdlib",
      "-mno-relax", "-fuse-ld=lld", f"-I{ROOT/'isa'}", f"-I{RT/'macros/scalar'}",
      "-T", str(ROOT / "isa/isa.ld")]
SKIP = {"ma_data"}            # needs misaligned-access support; AV32 traps instead (by design)

def run(src):
    name = f"{src.parent.name}-{src.stem}"
    elf, binf, hexf = OUT / f"{name}.elf", OUT / f"{name}.bin", OUT / f"{name}.hex"
    subprocess.run(CC + [str(src), "-o", str(elf)], check=True)
    subprocess.run(["llvm-objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    subprocess.run(["python3", str(ROOT / "tools/bin2hex.py"), str(binf), str(hexf), "65536"], check=True)
    r = subprocess.run(["vvp", "-n", str(ROOT / "build/tb.vvp"), f"+rom={ROOT/'isa/boot_stub.hex'}",
                        f"+sram={hexf}", "+max_cycles=200000"], capture_output=True, text=True)
    ok = "*** PASS ***" in r.stdout
    cyc = [l for l in r.stdout.splitlines() if "cycles=" in l]
    return name, ok, (cyc[0].split("] ")[1] if cyc else r.stdout[-200:])

srcs = [s for d in ("rv32ui", "rv32um") for s in sorted((RT / d).glob("*.S")) if s.stem not in SKIP]
with cf.ThreadPoolExecutor(4) as ex:
    res = list(ex.map(run, srcs))
npass = sum(ok for _, ok, _ in res)
for name, ok, info in res:
    print(f"{'PASS' if ok else 'FAIL'}  {name:18s} {info}")
print(f"riscv-tests: {npass}/{len(res)} passed (skipped: {', '.join(sorted(SKIP))})")
sys.exit(0 if npass == len(res) else 1)
