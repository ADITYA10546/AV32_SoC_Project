# AV32: an ESP32-C3-class RISC-V microcontroller SoC in Verilog

AV32 is a complete, synthesizable microcontroller SoC: a 5-stage pipelined RV32IM RISC-V core,
AMBA AHB-Lite instruction/data buses, an AHB-to-APB bridge, a 16 KB boot ROM and 64 KB SRAM, an
ESP32-style GPIO matrix, 2x UART, SPI, I2C, a 6-channel LED PWM controller, a timer group with
watchdog, a CLINT-style system timer, a PLIC-style interrupt controller, and a reset/system
controller. The full line-by-line explanation is in `AV32_SoC_RTL_Reference.pdf`.

## Folder layout

| Folder | Contents |
|---|---|
| `rtl/` | the 25 synthesizable Verilog-2001 files (line numbers match the PDF) |
| `src/` | the same files with embedded `//@` explanations (the PDF is generated from these) |
| `tb/` | chip testbench: UART monitor/driver, I2C EEPROM model, PWM meter, retire trace |
| `fw/` | bare-metal C firmware: start-up, trap entry, register header, system test, benchmark |
| `prebuilt/` | ready-made ROM images, so you can simulate without a RISC-V compiler |
| `isa/` | AV32 environment for the official riscv-tests |
| `tools/` | golden-model ISS, random co-simulation, test runners, hex conversion |
| `syn/` | Yosys scripts (Lattice ECP5, technology-independent gate count) |
| `doc/` | the generator for the PDF (optional) |

## Quick start: simulate the whole chip (Icarus Verilog)

Install Icarus Verilog: on Windows use the installer from bleyer.org/icarus; on macOS run
`brew install icarus-verilog`; on Ubuntu run `sudo apt install iverilog`. Then, in this folder:

    iverilog -g2012 -o tb.vvp -s tb_av32 tb/tb_av32.v rtl/*.v
    vvp -n tb.vvp +rom=prebuilt/fw_rom.hex

Expected ending (about 20 s): the console prints every test group, `checks 82, fails 0`, a
software reset, a watchdog reset, then `[TB] *** PASS ***`.

Useful plusargs: `+vcd=run.vcd` dumps every signal (open it in GTKWave),
`+wave=pads.vcd` dumps only the 22 pins, `+trace=retire.txt` writes one line per retired
instruction, and `+max_cycles=N` sets the timeout.

## Vivado XSim (Windows)

1. Create an RTL project and add all files in `rtl/` as design sources.
2. Add `tb/tb_av32.v` as a simulation source and set its file type to **SystemVerilog**
   (it uses `fork ... join_none`). Set `tb_av32` as the simulation top.
3. Under Simulation Settings > xsim.simulate.xsim.more_options, add
   `-testplusarg rom=C:/full/path/to/prebuilt/fw_rom.hex`
4. Run Behavioral Simulation, then `run all` in the Tcl console.

## Rebuilding the firmware

With clang/LLVM (which includes the RISC-V target) run `sh tools/build_fw.sh`. With the GNU
toolchain, use `riscv64-unknown-elf-gcc -march=rv32im -mabi=ilp32 -O2 -nostdlib -ffreestanding
-T fw/av32.ld fw/crt0.S fw/main.c fw/libc_min.c -o fw.elf`, then `objcopy -O binary`, then
`python3 tools/bin2hex.py fw.bin fw_rom.hex 16384`.

## Verification suites

    git clone https://github.com/riscv-software-src/riscv-tests ../riscv-tests
    python3 tools/run_isa.py            # 50/50 rv32ui + rv32um tests
    cd tools && python3 rand_cosim.py 50 2000   # random programs vs. the golden ISS
    verilator --lint-only -Wall -Wno-UNUSEDSIGNAL -Wno-DECLFILENAME --top-module av32_chip rtl/*.v

Both test runners expect the testbench compiled as `build/tb.vvp`:

    mkdir -p build && iverilog -g2012 -o build/tb.vvp -s tb_av32 tb/tb_av32.v rtl/*.v

## Results

- Official riscv-tests: 50/50 pass (`ma_data` excluded by design: misaligned accesses trap)
- Random co-simulation: 150/150 programs, 359,902 instructions, 0 mismatches
- System test: 82/82 checks, plus software-reset and watchdog-reset reboots
- Lattice ECP5-85F: about 12k LUT4, 3.5k flip-flops, 72 block RAMs, 4 DSPs; 51.8 MHz at speed grade -6, 68.3 MHz at -8
- CPI on compiled C: 1.10 (CRC32), 1.33 (matrix multiply), 1.70 (bubble sort)

## Memory map

| Address | Region |
|---|---|
| 0x3FC8_0000 | SRAM 64 KB |
| 0x4000_0000 | Boot ROM 16 KB (reset vector) |
| 0x6000_0000 + n x 0x1000 | UART0, UART1, SPI2, I2C0, GPIO, LEDC, TIMG0, SYSTIMER, INTC, SYSCON |

## License

Released under the MIT License. See [LICENSE](LICENSE).
