#!/usr/bin/env python3
"""Convert a flat binary into a $readmemh image (one 32-bit little-endian word per line)."""
import sys
data = open(sys.argv[1], "rb").read()
data += b"\0" * (-len(data) % 4)
if len(sys.argv) > 3:
    data += b"\0" * (int(sys.argv[3]) - len(data))
with open(sys.argv[2], "w") as f:
    for i in range(0, len(data), 4):
        f.write("%08x\n" % int.from_bytes(data[i:i + 4], "little"))
