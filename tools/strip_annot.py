#!/usr/bin/env python3
"""Generate clean RTL from annotated sources.

Annotated sources (src/**.v) carry documentation lines that start with '//@'.
Each run of '//@' lines explains the code lines that follow it, up to the next run.
This tool removes those lines so rtl/ contains the clean, industrial-style source that is
simulated, synthesized and delivered. The PDF generator reads the same annotations to build
the line-by-line walkthrough, using the clean line numbers.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC, OUT = ROOT / "src", ROOT / "rtl"


def is_annot(line: str) -> bool:
    return line.lstrip().startswith("//@")


def parse(path: pathlib.Path):
    """Return list of blocks: (explanation_text, [(clean_lineno, code_line), ...])."""
    blocks, text, code, n = [], [], [], 0
    for raw in path.read_text().splitlines():
        if is_annot(raw):
            if code or not text:
                if text or code:
                    blocks.append((" ".join(text), code))
                text, code = [], []
            text.append(raw.lstrip()[3:].strip())
        else:
            n += 1
            code.append((n, raw))
    if text or code:
        blocks.append((" ".join(text), code))
    return blocks


def main() -> int:
    OUT.mkdir(exist_ok=True)
    bad = 0
    for f in sorted(SRC.rglob("*.v")):
        lines = [l for l in f.read_text().splitlines() if not is_annot(l)]
        (OUT / f.name).write_text("\n".join(lines) + "\n")
        for i, l in enumerate(lines, 1):
            if len(l) > 100:
                print(f"LINE>100    {f.name}:{i} ({len(l)})")
        for text, code in parse(f):
            real = [c for c in code if c[1].strip()]
            if real and not text:
                print(f"UNEXPLAINED {f.name}:{real[0][0]}")
                bad += 1
            if len(real) > 40:
                print(f"LONG BLOCK  {f.name}:{real[0][0]} ({len(real)} lines)")
    print(f"strip_annot: {len(list(SRC.rglob('*.v')))} files -> rtl/, problems={bad}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
