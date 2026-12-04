#!/bin/sh
# Build the AV32 system-test firmware: fw/*.c + crt0.S -> build/fw_rom.hex (16 KB ROM image)
set -e
cd "$(dirname "$0")/.."
CC="clang --target=riscv32-unknown-elf -march=rv32im -mabi=ilp32 -O2 -ffreestanding -fno-builtin -nostdlib -mno-relax -fuse-ld=lld -Wall"
$CC -T fw/av32.ld fw/crt0.S fw/main.c fw/libc_min.c -o build/fw.elf
llvm-objcopy -O binary build/fw.elf build/fw.bin
python3 tools/bin2hex.py build/fw.bin build/fw_rom.hex 16384
