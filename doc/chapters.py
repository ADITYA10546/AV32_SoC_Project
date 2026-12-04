"""Front chapters of the AV32 book (architecture, CPU, verification, implementation, guide)."""
from reportlab.platypus import CondPageBreak, Image, KeepTogether, PageBreak, Spacer
from reportlab.lib.units import mm
from pdfkit import P, S, table, esc
from figures import soc_diagram, pipeline_diagram

W = 174 * mm
FIG = "/home/claude/av32/doc/fig/"


def bullets(items, style="bullet"):
    return [P(t, style) if style != "bullet" else
            __import__("reportlab.platypus", fromlist=["Paragraph"]).Paragraph(t, S["bullet"], bulletText="•")
            for t in items]


def img(path, width=W):
    from PIL import Image as PI
    w, h = PI.open(path).size
    return Image(path, width=width, height=width * h / w)


def figure(flow, caption):
    return KeepTogether([flow, P(caption, "caption")])


def note(t):
    return P(t, "note")


# ------------------------------------------------------------------ front matter
def about(stats):
    s = []
    s.append(P("About this book", "h1"))
    s.append(P(f"This book is the complete design reference for <b>AV32</b>, a 32-bit RISC-V microcontroller system-on-chip "
               f"written in synthesizable Verilog-2001 and modelled on the Espressif ESP32-C3. It contains every line "
               f"of the chip's RTL: {stats['files']} files and {stats['lines']} lines, organised into {stats['blocks']} "
               f"explained blocks. Each block of code is followed by an explanation of what those exact lines do and "
               f"why they are written that way."))
    s.append(P("How the book is organised", "h2"))
    s += bullets([
        "<b>Chapters 1-3</b> explain the chip: what it is, how the modules combine into a full SoC, and how the CPU pipeline works.",
        "<b>Chapter 4</b> shows how the design was verified (official RISC-V tests, constrained-random co-simulation against "
        "a golden model, and a firmware-driven system test), with real waveforms from simulation.",
        "<b>Chapter 5</b> covers implementation: lint, FPGA synthesis, the timing-closure process that took the design from "
        "23 MHz to 51.8 MHz, and exact commands to run everything yourself.",
        "<b>Chapter 6</b> is a reading guide to every Verilog construct used, so any line can be decoded on paper.",
        "<b>Parts A-E</b> are the module reference, bottom-up: common blocks, buses and memories, the CPU, the peripherals, "
        "then chip integration. Every module chapter has its role in the chip, a port symbol drawn from the real port list, "
        "an internal block diagram, a register map (for peripherals), and the line-by-line walkthrough."])
    s.append(P("Reading a walkthrough block", "h2"))
    s.append(P("Grey boxes contain the code exactly as it appears in the delivered <font name='Mono'>rtl/</font> files. The "
               "small numbers on the left are the real line numbers in those files, so you can follow along in an editor "
               "or on paper. The orange-edged box below each listing explains the lines named in its heading. Keywords are "
               "blue, numbers purple, comments grey and compiler directives pink."))
    s.append(P("Naming conventions", "h2"))
    s.append(table([["Pattern", "Meaning", "Example"],
                    ["_n suffix", "active-low signal", "rst_n, por_n, cs_n"],
                    ["H... (uppercase in text)", "AMBA AHB-Lite signal", "HADDR, HTRANS, HREADY, HRESP"],
                    ["P... (uppercase in text)", "AMBA APB signal", "PSEL, PENABLE, PREADY"],
                    ["dc_, ex_, mem_, wb_", "decoder output / pipeline-stage register", "ex_pc, mem_result, wb_rd"],
                    ["i_, d_", "instruction bus / data bus", "i_haddr, d_hwdata"],
                    ["R_xxx localparam", "register word index in a peripheral", "R_DATA, R_STATUS"],
                    ["_q, _act, _sh", "registered copy / active value / shadow value", "best_q, duty_act, duty_sh"]],
                   [44 * mm, 72 * mm, 58 * mm], mono_cols=(0, 2)))
    s.append(Spacer(1, 8))
    s.append(P("Diagram colours: <font color='#2563EB'><b>CPU</b></font>, <font color='#475569'><b>buses</b></font>, "
               "<font color='#B45309'><b>memory</b></font>, <font color='#047857'><b>peripherals</b></font>, "
               "<font color='#6D28D9'><b>system control</b></font>, <font color='#B91C1C'><b>I/O</b></font>."))
    s.append(PageBreak())
    return s


# ------------------------------------------------------------------ chapter 1
def ch_intro():
    s = [P("1  Introduction", "h1")]
    s.append(P("1.1  What AV32 is", "h2"))
    s.append(P("AV32 is a complete microcontroller chip described in Verilog: a pipelined 32-bit RISC-V processor, on-chip "
               "ROM and SRAM, two industry-standard AMBA buses, and the peripheral set you would expect on an ESP32-class "
               "device: an ESP32-style GPIO matrix, two UARTs, an SPI master, an I2C master, a six-channel LED PWM "
               "controller, a timer group with watchdog, a system timer, an interrupt controller and a system/reset "
               "controller. It boots from ROM, runs C programs compiled with a standard toolchain (clang/LLVM or GCC for "
               "RV32IM), and has been verified in simulation and synthesized for an FPGA."))
    s.append(P("1.2  Why RISC-V, like the ESP32-C3", "h2"))
    s.append(P("The original ESP32 uses Tensilica Xtensa LX6 cores. Xtensa is a proprietary, licensed instruction set, so "
               "an independent \"Xtensa ESP32\" cannot be designed openly or accurately. Espressif's newer ESP32-C series "
               "moved to the open RISC-V ISA. The ESP32-C3 uses a 32-bit single-core RISC-V CPU with a four-stage pipeline "
               "running at up to 160 MHz, with 400 KB of SRAM (16 KB of it for cache), 384 KB of ROM and 22 programmable "
               "GPIOs. AV32 follows exactly that path. It uses the same open ISA family, the ESP32-C3's style of address "
               "map (ROM at 0x4000_0000, data RAM at 0x3FC8_0000, UART0 at 0x6000_0000, GPIO at 0x6000_4000), and the "
               "same peripheral ideas: a GPIO matrix, W1TS/W1TC registers, a fractional UART divider, LEDC, TIMG with "
               "the 0x50D83AA1 watchdog key, and a system timer."))
    s.append(P("1.3  ESP32-C3 compared with AV32", "h2"))
    rows = [["Feature", "ESP32-C3 (Espressif)", "AV32 (this design)"],
            ["CPU", "32-bit RISC-V single core, 4-stage pipeline, up to 160 MHz", "RV32IM_Zicsr_Zifencei single core, 5-stage pipeline; 51.8 MHz (ECP5-6), 68.3 MHz (ECP5-8)"],
            ["ISA extensions", "RV32IMC", "RV32IM + Zicsr + Zifencei (no C)"],
            ["On-chip memory", "384 KB ROM, 400 KB SRAM, 8 KB RTC SRAM", "16 KB ROM + 64 KB SRAM (sizes are parameters)"],
            ["External flash", "SPI/QSPI flash through a cache", "not included (code runs from ROM or SRAM)"],
            ["GPIO", "22 GPIOs, GPIO matrix + IO MUX", "22 GPIOs, full GPIO matrix, per-pin interrupts, open drain"],
            ["Serial", "2 UART, SPI0/1 + GP-SPI2, I2C, I2S, TWAI, RMT, USB Serial/JTAG", "2 UART, 1 SPI master, 1 I2C master"],
            ["PWM", "LED PWM controller, 6 channels", "LEDC: 6 channels, phase, glitch-free duty update"],
            ["Timers", "2 timer groups (54-bit) + watchdogs, 52-bit system timer", "1 timer group (64-bit + 2-stage watchdog), 64-bit CLINT-style system timer"],
            ["Interrupts", "interrupt matrix + RISC-V CPU interrupt controller", "PLIC-style controller, 15 sources, 7 priority levels"],
            ["Wireless / analog", "Wi-Fi 802.11 b/g/n, Bluetooth 5 LE, 12-bit ADC, temperature sensor", "not included (RF and analog are outside digital RTL)"],
            ["Security / DMA", "AES, SHA, RSA, HMAC, digital signature, flash encryption, GDMA", "not included"]]
    s.append(table(rows, [26 * mm, 66 * mm, 82 * mm]))
    s.append(P("ESP32-C3 figures from the Espressif ESP32-C3 Series Datasheet (see References).", "caption"))
    s.append(P("1.4  What is deliberately not included", "h2"))
    s += bullets([
        "<b>Wi-Fi and Bluetooth radio</b>: the RF front end (LNA, PA, mixers, PLL) is analog/RF circuitry and the 802.11/BLE "
        "baseband and MAC are very large DSP and protocol IP blocks. None of this can be written as a single student RTL project.",
        "<b>ADC, temperature sensor, RTC power domain</b>: analog and power-management circuits.",
        "<b>Flash cache / XIP, crypto accelerators, USB, DMA</b>: valuable next steps, but each is a large project on its "
        "own. The bus architecture (AHB-Lite + APB) is designed so they can be added as new slaves or masters.",
        "<b>Compressed instructions (C extension)</b>: omitted to keep the fetch unit easy to follow (all instructions are "
        "32-bit aligned). Adding C is the natural next upgrade of the core."])
    s.append(P("1.5  Industrial design rules used throughout", "h2"))
    s += bullets([
        "One clock domain. Every asynchronous input passes through a 2-flip-flop synchronizer before use.",
        "Reset tree: asynchronous assertion, synchronous de-assertion, reset stretching, recorded reset cause.",
        "Standard on-chip buses: AMBA AHB-Lite (high speed) and APB3 (peripherals), with a default slave for unmapped addresses.",
        "No latches: every combinational block assigns every output on every path (default-assignment style).",
        "No reset on datapath pipeline registers or memory arrays (smaller, faster, maps to RAM); valid bits are reset.",
        "<font name='Mono'>`default_nettype none</font> in every file; lint-clean under Verilator <font name='Mono'>-Wall</font>.",
        "Precise exceptions, protected registers (watchdog key, software-reset key), sticky event flags that never lose events.",
        "Verification at three levels, and FPGA timing closure driven by measured critical paths."])
    s.append(P("1.6  Project files", "h2"))
    s.append(table([["Folder", "Contents"],
                    ["rtl/", "the 25 synthesizable Verilog files (this book)"],
                    ["src/", "the same files with their embedded //@ explanations (the source this book is generated from)"],
                    ["tb/", "chip-level testbench: UART monitor and driver, I2C EEPROM model, PWM meter, trace output"],
                    ["fw/", "bare-metal C firmware: start-up code, trap entry, register header, system test, CPI benchmark"],
                    ["isa/", "AV32 environment for the official riscv-tests (riscv_test.h, linker script, ROM boot stub)"],
                    ["tools/", "Python golden-model ISS, random co-simulation, test runners, hex conversion, annotation stripper"],
                    ["syn/", "Yosys scripts (ECP5 FPGA, technology-independent gate count)"]],
                   [24 * mm, 150 * mm], mono_cols=(0,)))
    s.append(PageBreak())
    return s


# ------------------------------------------------------------------ chapter 2
def ch_arch():
    s = [P("2  Chip architecture", "h1")]
    s.append(P("2.1  Block diagram", "h2"))
    s.append(figure(soc_diagram(), "Figure 2-1. AV32 SoC block diagram. Blue: instruction bus. Black: data bus. Red: interrupts."))
    s.append(P("The CPU has two AHB-Lite master ports, so it can fetch an instruction and access data in the same cycle (a "
               "Harvard arrangement). Each port has its own interconnect. The instruction bus reaches the ROM and the SRAM. "
               "The data bus reaches the ROM (for constants), the SRAM, and the AHB-to-APB bridge, behind which all ten "
               "peripherals sit in 4 KB slots. Both memories are dual-ported: port A serves instruction fetch and port B "
               "serves data, so the two buses never compete. Peripheral pins are not wired to fixed pads: every serial line "
               "and PWM output goes through the GPIO matrix, which can route any signal to any of the 22 pads, as on an "
               "ESP32. Interrupts from the peripherals are prioritised by the interrupt controller into the CPU's machine "
               "external interrupt. The system timer drives the machine timer and software interrupts directly, as in the "
               "standard RISC-V CLINT model."))
    s.append(CondPageBreak(90 * mm))
    s.append(P("2.2  Memory map", "h2"))
    s.append(table([["Address range", "Size", "Region", "Bus / notes"],
                    ["0x3FC8_0000 - 0x3FC8_FFFF", "64 KB", "SRAM", "I-bus + D-bus; data, stack, heap, optional code"],
                    ["0x4000_0000 - 0x4000_3FFF", "16 KB", "Boot ROM", "I-bus + D-bus (read-only); reset vector 0x4000_0000"],
                    ["0x6000_0000", "4 KB", "UART0", "APB slot 0 (console)"],
                    ["0x6000_1000", "4 KB", "UART1", "APB slot 1"],
                    ["0x6000_2000", "4 KB", "SPI2", "APB slot 2"],
                    ["0x6000_3000", "4 KB", "I2C0", "APB slot 3"],
                    ["0x6000_4000", "4 KB", "GPIO + matrix", "APB slot 4"],
                    ["0x6000_5000", "4 KB", "LEDC", "APB slot 5"],
                    ["0x6000_6000", "4 KB", "TIMG0", "APB slot 6 (timer + watchdog)"],
                    ["0x6000_7000", "4 KB", "SYSTIMER", "APB slot 7 (mtime, mtimecmp, msip)"],
                    ["0x6000_8000", "4 KB", "INTC", "APB slot 8"],
                    ["0x6000_9000", "4 KB", "SYSCON", "APB slot 9"],
                    ["0x6000_A000 - 0x6000_FFFF", "24 KB", "(empty slots)", "PSLVERR -> access fault"],
                    ["everything else", "-", "unmapped", "default slave ERROR -> access fault"]],
                   [44 * mm, 16 * mm, 30 * mm, 84 * mm], mono_cols=(0,)))
    s.append(P("2.3  The two buses", "h2"))
    s.append(P("<b>AHB-Lite</b> (AMBA 3) is a pipelined bus. Every transfer has an <i>address phase</i>, in which the master "
               "drives HADDR, HTRANS (NONSEQ for a transfer, IDLE for none), HWRITE and HSIZE, and a <i>data phase</i> one "
               "cycle later, in which write data travels on HWDATA or read data returns on HRDATA. The address phase of the "
               "next transfer overlaps the data phase of the current one. A slave stretches the data phase by holding "
               "HREADY low (wait states), and reports an error with a two-cycle ERROR response on HRESP. The two cycles "
               "give the master time to cancel the transfer it has already pipelined. AV32's CPU uses exactly that "
               "window to make bus errors precise exceptions."))
    s.append(P("<b>APB</b> (AMBA APB3) is a simple, non-pipelined bus for registers. Each transfer takes a SETUP cycle "
               "(PSEL = 1, PENABLE = 0) followed by one or more ACCESS cycles (PENABLE = 1) until the slave raises PREADY. "
               "All AV32 peripherals answer in zero wait states, so a peripheral access costs the CPU one wait state on AHB."))
    s.append(P("2.4  Clock and reset", "h2"))
    s.append(P("AV32 is a single-clock design (50 MHz nominal, set by the CLK_HZ parameter, which firmware can read from "
               "SYSCON). The reset generator synchronizes the external power-on reset (asynchronous assert, synchronous "
               "release) and produces <font name='Mono'>sys_rst_n</font>, which resets every other block. Watchdog and "
               "software reset requests re-trigger it for 15 clocks. The generator itself is reset only by power-on, so "
               "it remembers the cause. SYSCON can additionally hold six peripherals in reset individually."))
    s.append(P("2.5  Interrupt system", "h2"))
    s.append(table([["ID", "Source", "Condition"],
                    ["1 / 2", "UART0 / UART1", "RX threshold, TX threshold, overflow, framing, parity, TX done (masked)"],
                    ["3", "GPIO", "any pin interrupt flag set (rising, falling, any edge, low or high level)"],
                    ["4", "SPI2", "transfer done, RX overflow"],
                    ["5", "I2C0", "command done"],
                    ["6", "LEDC", "timer overflow (period end)"],
                    ["7 / 8", "TIMG0", "timer alarm / watchdog stage-0 warning"],
                    ["MTIP", "SYSTIMER", "mtime >= mtimecmp (directly to the core)"],
                    ["MSIP", "SYSTIMER", "msip register bit (directly to the core)"]],
                   [16 * mm, 32 * mm, 126 * mm]))
    s.append(Spacer(1, 6))
    s.append(P("An external interrupt flows like this. A peripheral raises its line. The INTC gateway latches it as pending. "
               "The comparator tree selects the highest priority above the threshold and asserts MEIP. The core stops "
               "issuing, lets the pipeline drain, and traps to mtvec (or its vector entry). The handler reads CLAIM to get "
               "the ID, services the device, and writes the ID back to COMPLETE. MRET then returns to the interrupted "
               "instruction."))
    s.append(P("2.6  GPIO matrix signal tables", "h2"))
    s.append(table([["Out #", "Peripheral output", "In #", "Peripheral input"],
                    ["0", "UART0 TXD", "0", "UART0 RXD"],
                    ["1", "UART1 TXD", "1", "UART1 RXD"],
                    ["2", "SPI2 SCK", "2", "SPI2 MISO"],
                    ["3", "SPI2 MOSI", "3", "I2C0 SCL (line level)"],
                    ["4", "SPI2 CS", "4", "I2C0 SDA (line level)"],
                    ["5 / 6", "I2C0 SCL / SDA (open drain: value 0, OE = pull low)", "5-7", "spare"],
                    ["7-12", "LEDC channel 0-5", "", ""],
                    ["63", "plain GPIO (GPIO_OUT / GPIO_ENABLE)", "63", "constant 1 (idle)"]],
                   [14 * mm, 76 * mm, 14 * mm, 70 * mm]))
    s.append(Spacer(1, 6))
    s.append(P("Example: to put UART0's TX on GPIO21 and take RX from GPIO20 (the ESP32-C3 console pins), firmware writes "
               "<font name='Mono'>FUNC21_OUT_SEL = 0</font> and <font name='Mono'>FUNC0_IN_SEL = 20</font>."))
    s.append(P("2.7  How the modules work together", "h2"))
    s += bullets([
        "<b>Instruction fetch.</b> The fetch unit puts the PC on the instruction bus. The I-bus interconnect selects the ROM "
        "(or SRAM). The memory registers the word at the end of the address phase and returns it in the data phase. The "
        "fetch unit hands it to the decoder, or queues it if decode is stalled.",
        "<b>Load from SRAM.</b> EX computes the address. MEM drives the AHB address phase on the data bus. The SRAM reads "
        "its port B. In WB the word arrives on HRDATA, is shifted and sign-extended, and is written to the register file.",
        "<b>Store to a peripheral.</b> The D-bus interconnect selects the APB bridge. The bridge runs SETUP and ACCESS while "
        "holding the CPU for one wait state. The APB decoder raises PSEL for, say, UART0, which pushes the byte into its "
        "TX FIFO. The UART shifts it out through the GPIO matrix onto a pad.",
        "<b>Interrupt.</b> The UART raises its line. The INTC raises MEIP. The core drains and traps. The handler claims "
        "the interrupt, reads the RX FIFO, completes it, and returns with MRET.",
        "<b>Watchdog.</b> If firmware stops feeding TIMG0, stage 0 interrupts and stage 1 requests a reset. The reset "
        "generator resets the SoC and records the cause, and the boot code reads RESET_CAUSE and can report it."])
    s.append(PageBreak())
    return s


# ------------------------------------------------------------------ chapter 3
def ch_cpu(bench):
    s = [P("3  The CPU core", "h1")]
    s.append(P("3.1  Instruction set", "h2"))
    s.append(table([["Group", "Instructions"],
                    ["RV32I integer", "LUI AUIPC JAL JALR BEQ BNE BLT BGE BLTU BGEU LB LH LW LBU LHU SB SH SW ADDI SLTI SLTIU "
                                      "XORI ORI ANDI SLLI SRLI SRAI ADD SUB SLL SLT SLTU XOR SRL SRA OR AND FENCE"],
                    ["RV32M", "MUL MULH MULHSU MULHU (2 cycles), DIV DIVU REM REMU (34 cycles)"],
                    ["Zicsr", "CSRRW CSRRS CSRRC CSRRWI CSRRSI CSRRCI"],
                    ["Zifencei", "FENCE.I (flushes and refetches)"],
                    ["Privileged (M-mode)", "ECALL EBREAK MRET WFI"],
                    ["Everything else", "illegal-instruction exception (cause 2), including 16-bit compressed encodings"]],
                   [32 * mm, 142 * mm]))
    s.append(P("3.2  The 5-stage pipeline", "h2"))
    s.append(figure(pipeline_diagram(), "Figure 3-1. AV32 pipeline: stages, pipeline registers, forwarding (orange), "
                                        "register write (green) and redirects (red)."))
    s += bullets([
        "<b>IF</b>: the fetch unit issues AHB-Lite reads. Its 2-entry queue absorbs stalls. A redirect (branch, trap, MRET, "
        "FENCE.I or interrupt) discards wrong-path instructions.",
        "<b>ID</b>: decode, register read (with write-through bypass), illegal-instruction detection, the load-use hazard "
        "check, WFI and interrupt draining, and precomputation of the forwarding selects for EX.",
        "<b>EX</b>: forwarding muxes, ALU, branch comparison and target, misalignment checks, multiply/divide, store-data "
        "lane replication.",
        "<b>MEM</b>: the data-bus address phase, cancelled if an older instruction in WB is trapping.",
        "<b>WB</b>: the data phase (HWDATA out, HRDATA in), load alignment, CSR read/write, exception and MRET commit, and "
        "the register-file write. WB is the single in-order commit point."])
    s.append(P("3.3  Hazards, forwarding and stalls", "h2"))
    s.append(table([["Situation", "How AV32 handles it", "Cost"],
                    ["ALU result needed by the next instruction", "forward from EX/MEM register", "0 cycles"],
                    ["ALU result needed 2 instructions later", "forward from MEM/WB register", "0 cycles"],
                    ["any result needed 3+ instructions later", "register-file write-through bypass in ID", "0 cycles"],
                    ["load or CSR result needed by next instruction", "wait in ID until producer reaches WB", "2 cycles"],
                    ["load or CSR result needed 2 instructions later", "wait in ID", "1 cycle"],
                    ["taken branch or jump", "resolved in EX, flush IF/ID", "2 cycles"],
                    ["MUL / DIV", "hold EX until the M unit is done", "1 / 33 cycles"],
                    ["data-bus wait state (APB, read-after-write)", "freeze EX/MEM/WB", "1 cycle each"],
                    ["exception or MRET in WB", "flush everything younger, redirect fetch", "~4 cycles"]],
                   [60 * mm, 82 * mm, 32 * mm]))
    s.append(Spacer(1, 6))
    s.append(figure(img(FIG + "wave_pipe_branch.png"), "Figure 3-2. Real simulation: taken jumps leave two bubbles."))
    s.append(figure(img(FIG + "wave_pipe_stall.png"), "Figure 3-3. Real simulation: a load-use hazard holds an instruction "
                    "(PC 510) in ID while bubbles enter EX; a peripheral access freezes the back end for a wait state."))
    s.append(P("3.4  Traps", "h2"))
    s.append(table([["mcause", "Name", "Detected in", "mtval"],
                    ["0", "instruction address misaligned", "EX (taken jump/branch target not 4-byte aligned)", "target"],
                    ["1", "instruction access fault", "IF (bus ERROR on fetch)", "PC"],
                    ["2", "illegal instruction", "ID (decoder)", "instruction bits"],
                    ["3", "breakpoint (EBREAK)", "ID", "PC"],
                    ["4 / 6", "load / store address misaligned", "EX", "address"],
                    ["5 / 7", "load / store access fault", "WB (bus ERROR, e.g. unmapped or ROM write)", "address"],
                    ["11", "environment call from M-mode (ECALL)", "ID", "0"],
                    ["0x8000_0003 / 7 / 11", "machine software / timer / external interrupt", "ID (after drain)", "0"]],
                   [30 * mm, 56 * mm, 66 * mm, 22 * mm]))
    s.append(Spacer(1, 6))
    s.append(P("Exceptions travel with their instruction and are taken when it reaches WB, so everything older has "
               "completed and nothing younger has had an effect: the trap is <i>precise</i>. Interrupts use a "
               "<i>drain-then-trap</i> scheme: once one must be taken, ID stops issuing, the pipeline empties, and the trap "
               "is taken on the waiting instruction, which re-executes after MRET. CSR side effects of older instructions "
               "are therefore always visible, and no bus transfer is ever cancelled half-way."))
    s.append(P("3.5  Control and status registers", "h2"))
    s.append(table([["Address", "CSR", "Implementation"],
                    ["0x300", "mstatus", "MIE (bit 3), MPIE (bit 7), MPP fixed at 11 (machine mode)"],
                    ["0x301", "misa", "0x4000_1100 (RV32, I, M); writes ignored"],
                    ["0x304 / 0x344", "mie / mip", "MSIE/MSIP bit 3, MTIE/MTIP bit 7, MEIE/MEIP bit 11 (mip read-only)"],
                    ["0x305", "mtvec", "BASE + MODE (0 direct, 1 vectored; vectored BASE 64-byte aligned)"],
                    ["0x340 - 0x343", "mscratch, mepc, mcause, mtval", "trap state"],
                    ["0xB00 / 0xB80, 0xB02 / 0xB82", "mcycle(h), minstret(h)", "64-bit counters, writable"],
                    ["0xC00 - 0xC82", "cycle, time, instret (+h)", "read-only shadows (time = SYSTIMER mtime)"],
                    ["0xF11 - 0xF14", "mvendorid, marchid, mimpid, mhartid", "0, 0, 0x0001_0000, 0"],
                    ["0x310", "mstatush", "reads 0 (little-endian, RV32)"]],
                   [40 * mm, 46 * mm, 88 * mm], mono_cols=(0,)))
    s.append(P("3.6  Measured performance", "h2"))
    rows = [["Benchmark (clang -O2)", "Cycles", "Instructions", "CPI"]] + bench
    s.append(table(rows, [70 * mm, 34 * mm, 34 * mm, 36 * mm]))
    s.append(P("Cycles per instruction from the mcycle/minstret counters while running compiled C on the RTL. The bubble "
               "sort is dominated by load-use pairs and taken branches; the CRC loop is close to the ideal of 1.", "caption"))
    s.append(PageBreak())
    return s


# ------------------------------------------------------------------ chapter 4
def ch_verif(isa_rows, cosim, soclog):
    s = [P("4  Verification", "h1")]
    s.append(P("4.1  Strategy", "h2"))
    s.append(P("A chip is only as good as its verification. AV32 uses four independent layers, each catching a different "
               "class of bug. All of them pass on the final RTL in this book."))
    s.append(table([["Layer", "What it proves", "Result"],
                    ["Lint (Verilator -Wall)", "no width mismatches, latches, loops or undeclared nets", "clean"],
                    ["Official riscv-tests (rv32ui, rv32um)", "each instruction against the RISC-V reference tests", f"{isa_rows[1]}/{isa_rows[0]} pass"],
                    ["Constrained-random co-simulation", "every retired instruction and final memory match a golden model", cosim],
                    ["Firmware system test", "every peripheral, trap, interrupt and both reset paths on the full chip", "82/82 checks + 2 reboots pass"]],
                   [52 * mm, 88 * mm, 34 * mm]))
    s.append(P("4.2  Official RISC-V ISA tests", "h2"))
    s.append(P("The riscv-tests suite from RISC-V International was compiled with a small AV32 environment "
               "(<font name='Mono'>isa/riscv_test.h</font>) that reports pass or fail through SYSCON SW_STATUS. The tests "
               "run from SRAM, which is also what lets <font name='Mono'>fence_i</font> modify its own code. "
               "<font name='Mono'>ma_data</font> is excluded on purpose: it requires hardware or trap-emulated misaligned "
               "access, while AV32 raises the misaligned exception (allowed by the specification)."))
    s.append(P(esc(isa_rows[2]), "bodysmall"))
    s.append(P("4.3  Constrained-random co-simulation", "h2"))
    s.append(P("<font name='Mono'>tools/rand_cosim.py</font> generates random RV32IM programs: dense register dependencies "
               "(70 % of operands come from x1-x7, to stress forwarding and hazards), all ALU and M operations, aligned "
               "loads and stores of every size into a 2 KB window, forward branches and jumps, AUIPC+JALR pairs, and CSR "
               "read-modify-writes. Each program runs on the RTL (which writes a trace of every retired instruction) and on "
               "<font name='Mono'>tools/iss.py</font>, an independent instruction-set simulator. The traces must match "
               f"exactly (PC, destination register and value), and the final data memory must match too. Final result: <b>{cosim}</b>."))
    s.append(P("4.4  System test on the full chip", "h2"))
    s.append(P("<font name='Mono'>fw/main.c</font> runs on the complete SoC in <font name='Mono'>tb/tb_av32.v</font>. The "
               "testbench provides pull-ups, a wire from GPIO2 to GPIO3, a UART monitor and driver, an I2C EEPROM model that "
               "stretches the clock, and a PWM duty meter. The firmware checks: RV32M corner cases (divide by zero, overflow), "
               "counters, FENCE.I self-modifying code, ten different exceptions, timer and software interrupts with WFI, "
               "GPIO edge interrupts through the INTC, UART reception, UART1 with parity, SPI in all modes, I2C write and "
               "read with repeated START, LEDC duty, the TIMG alarm, a keyed software reset and a watchdog reset. Console "
               "output of the run:"))
    s.append(P("<font name='Mono' size='7'>" + "<br/>".join(esc(l) for l in soclog) + "</font>", "note"))
    s.append(P("4.5  Waveforms from the system test", "h2"))
    for f, cap in [("wave_uart.png", "Figure 4-1. UART0 frame on the console pin, decoded bit by bit."),
                   ("wave_spi.png", "Figure 4-2. SPI mode 0 transfer of 0xA5 and 0x3C with continuous SCK."),
                   ("wave_i2c.png", "Figure 4-3. I2C START, 7-bit address 0x50, write bit, ACK from the EEPROM model, and clock stretching."),
                   ("wave_pwm.png", "Figure 4-4. LEDC channel 0: 25 % duty, measured by the testbench as exactly 25.0 %.")]:
        s.append(figure(img(FIG + f), cap))
    s.append(P("4.6  Real problems found and fixed", "h2"))
    s += bullets([
        "<b>Combinational loop</b> (Verilator UNOPTFLAT): redirect, then fetch-valid, then interrupt-accept, then redirect. "
        "Fixed by letting the fetch unit present an arriving instruction regardless of a same-cycle redirect (decode "
        "never issues during a redirect anyway).",
        "<b>64 KB SRAM built from 20,000 logic cells</b> instead of block RAM (Yosys): port B used different read and write "
        "addresses. Fixed by rewriting it in the single-address block-RAM template.",
        "<b>Branch generator bug in the random tester</b>: forward branches could land between an AUIPC and its JALR. The "
        "generator now emits multi-instruction groups as atomic units.",
        "<b>Nine timing-closure changes</b> in the CPU, fetch unit and INTC, each re-verified with all suites (section 5.3)."])
    s.append(PageBreak())
    return s


# ------------------------------------------------------------------ chapter 5
def ch_impl(util, gates):
    s = [P("5  Implementation results", "h1")]
    s.append(P("5.1  FPGA synthesis (Lattice ECP5, Yosys + nextpnr)", "h2"))
    s.append(P("The whole SoC (av32_soc, with the system-test firmware as ROM contents) was synthesized with Yosys "
               "<font name='Mono'>synth_ecp5</font> and placed and routed with nextpnr-ecp5 for an LFE5U-85F (CABGA381)."))
    s.append(table([["Resource", "Used", "Notes"]] + util, [50 * mm, 26 * mm, 98 * mm]))
    s.append(Spacer(1, 6))
    s.append(table([["Speed grade", "Fmax (system clock)", "Target 50 MHz"],
                    ["-6 (slowest)", "51.8 MHz", "PASS"],
                    ["-8 (fastest)", "68.3 MHz", "PASS"]], [50 * mm, 62 * mm, 62 * mm]))
    s.append(P("5.2  Technology-independent gate count (CPU core)", "h2"))
    s.append(P(gates))
    s.append(P("5.3  Timing closure, step by step", "h2"))
    s.append(P("Timing closure is the part of chip design that textbooks rarely show. After each place-and-route run, the "
               "critical path was read from the nextpnr report, the RTL was changed to break that path, and <i>all</i> "
               "verification suites were re-run before the next step. The table is the real history of this design."))
    s.append(table([["#", "Change", "Fmax (MHz, -6)", "Next critical path"],
                    ["1", "first place-and-route", "23.2", "INTC: 15-stage serial priority chain"],
                    ["2", "INTC: balanced 4-level comparator tree, registered IRQ", "26.2", "block-RAM load data -> align -> forward -> branch -> redirect"],
                    ["3", "loads/CSR results not forwarded in EX (register-file bypass instead)", "39.2", "30-bit adder for vectored interrupt address"],
                    ["4", "vectored BASE forced 64-byte aligned: vector = concatenation", "39.8", "forward -> DSP multiplier -> adder tree"],
                    ["5", "multiplier with registered operands (2-cycle MUL)", "41.3", "INTC claim -> clear pending bit"],
                    ["6", "INTC winner registered; claim uses it", "44.2", "branch decision -> fetch-queue enables"],
                    ["7", "fetch-queue pop independent of flush", "44.6", "forwarding comparators -> branch compare"],
                    ["8", "forwarding selects precomputed in ID", "44.7", "fetch block RAM -> decode -> issue"],
                    ["9", "circular fetch queue (data enables independent of decode)", "47.9", "fetch -> decode -> interrupt accept -> redirect"],
                    ["10", "interrupt accept from registered queue head", "51.8", "fetch block RAM -> decode -> ID/EX (inherent)"]],
                   [8 * mm, 74 * mm, 22 * mm, 70 * mm]))
    s.append(P("The remaining path starts at the block RAM's 5.8 ns clock-to-output. The next step would be a registered "
               "decode stage (6-stage pipeline), which trades one more cycle of branch penalty for frequency, the classic "
               "speed-versus-IPC decision.", "bodysmall"))
    s.append(P("5.4  Toward an ASIC", "h2"))
    s += bullets([
        "Replace the inferred ROM/SRAM arrays with foundry memory macros (an SRAM compiler or OpenRAM for Sky130), keeping "
        "the same AHB wrapper.",
        "Let synthesis insert integrated clock-gating cells on enable flops (the RTL is written with clean enables for this), "
        "and add scan chains for manufacturing test (DFT).",
        "Replace av32_chip's tri-state assigns with the foundry's bidirectional I/O cells.",
        "Flow: Yosys + OpenROAD (OpenLane) on Sky130. The full SoC is far larger than one Tiny Tapeout tile, so a first "
        "tape-out experiment would be a single peripheral (UART or PWM) or a cut-down core."])
    s.append(P("5.5  Running everything yourself", "h2"))
    cmds = [["Task", "Command (run in the project folder)"],
            ["Build firmware", "sh tools/build_fw.sh   (needs clang + lld with the RISC-V target, or riscv64-unknown-elf-gcc)"],
            ["Simulate (Icarus)", "iverilog -g2012 -o build/tb.vvp -s tb_av32 tb/tb_av32.v rtl/*.v\nvvp -n build/tb.vvp +rom=build/fw_rom.hex"],
            ["Waveforms", "add +vcd=build/run.vcd (whole design) or +wave=build/pads.vcd (pins only); open in GTKWave"],
            ["riscv-tests", "python3 tools/run_isa.py"],
            ["Random co-sim", "python3 tools/rand_cosim.py 50 2000"],
            ["Lint", "verilator --lint-only -Wall -Wno-UNUSEDSIGNAL -Wno-DECLFILENAME --top-module av32_chip rtl/*.v"],
            ["FPGA synthesis", "cd syn && yosys ecp5.ys && nextpnr-ecp5 --85k --package CABGA381 --json ../build/av32_ecp5.json --freq 50"],
            ["Vivado XSim (Windows)", "Add rtl/*.v and tb/tb_av32.v (set it as a SystemVerilog file, it uses fork/join_none), "
             "top = tb_av32. Simulation settings > xsim.simulate.xsim.more_options: -testplusarg rom=<path>/fw_rom.hex"]]
    s.append(table(cmds, [32 * mm, 142 * mm], mono_cols=(1,)))
    s.append(PageBreak())
    return s


# ------------------------------------------------------------------ chapter 6
def ch_guide():
    s = [P("6  Reading guide: every Verilog construct used", "h1")]
    s.append(P("AV32 uses a deliberately small subset of Verilog-2001/2005. If you understand the constructs in this table, "
               "you can read every line of the RTL. The walkthrough explanations then concentrate on <i>meaning</i>."))
    rows = [["Construct", "Example from AV32", "Meaning"],
            ["`timescale", "`timescale 1ns / 1ps", "simulation time unit / precision (no effect on hardware)"],
            ["`default_nettype", "`default_nettype none", "undeclared names become errors instead of implicit wires"],
            ["module / endmodule", "module av32_alu ( ... ); ... endmodule", "a hardware block with ports"],
            ["parameter", "parameter NPIN = 22", "a constant that each instance may override with #( .NPIN(..) )"],
            ["localparam", "localparam AW = $clog2(DEPTH);", "a constant that cannot be overridden"],
            ["input / output / inout", "output reg [31:0] prdata", "port direction; reg means assigned inside an always block"],
            ["wire", "wire wr = psel & penable & pwrite;", "a net driven continuously (combinational)"],
            ["reg", "reg [3:0] cnt;", "a variable assigned in always blocks (a flop only if clocked)"],
            ["vector [msb:lsb]", "[31:0]", "a bus, bit 31 down to bit 0"],
            ["array", "reg [31:0] mem [0:DEPTH-1];", "memory: DEPTH words of 32 bits"],
            ["assign", "assign q = sync;", "continuous assignment (combinational logic)"],
            ["always @(posedge clk or negedge rst_n)", "", "flip-flops with asynchronous active-low reset"],
            ["always @(posedge clk)", "", "flip-flops without reset (datapath, memory)"],
            ["always @(*)", "", "combinational logic; must assign every output on every path"],
            ["<= (non-blocking)", "cnt <= cnt + 1;", "registered update: all flops change together at the edge"],
            ["= (blocking)", "y = a + b;", "used only in combinational always blocks"],
            ["if / else, case / default", "case (op) ... default: ... endcase", "multiplexers and priority logic"],
            ["? :", "sel ? a : b", "2:1 multiplexer"],
            ["{ , } concatenation", "{rem, quo[31]}", "join bits into one vector"],
            ["{N{x}} replication", "{20{instr[31]}}", "repeat x N times (sign extension)"],
            ["part select +:", "s_hrdata[32*j +: 32]", "32 bits starting at bit 32*j"],
            ["reduction & | ^", "|dp_sel, ^tx_head", "AND/OR/XOR of all bits of a vector"],
            ["$signed / >>>", "$signed(a) >>> shamt", "treat as two's complement; arithmetic shift"],
            ["$clog2", "$clog2(DEPTH)", "ceiling log2, evaluated at elaboration"],
            ["generate / genvar / for", "for (g = 0; g < NS; g = g + 1) begin : g_dec", "replicate hardware at elaboration"],
            ["integer loop in always", "for (k = 0; k < 4; k = k + 1)", "unrolled by synthesis (byte lanes, arrays)"],
            ["instance", "av32_alu u_alu (.op(..), .a(..), .b(..), .y(..));", "place a sub-module, ports by name"],
            ["(* attribute *)", "(* ASYNC_REG = \"TRUE\" *)", "hint to synthesis/implementation tools"],
            ["$readmemh", "$readmemh(INIT_FILE, mem);", "load a hex file into a memory (simulation and FPGA init)"]]
    s.append(table(rows, [46 * mm, 62 * mm, 66 * mm], mono_cols=(0, 1)))
    s.append(Spacer(1, 6))
    s.append(P("Recurring idioms", "h2"))
    s += bullets([
        "<b>Default-then-override</b>: an always @(*) block first assigns safe defaults, then case branches change what they "
        "need. This guarantees no latches.",
        "<b>Valid + payload</b>: pipeline stages reset only their valid bit; payload registers have no reset and are only "
        "meaningful when valid is 1.",
        "<b>Strobes</b>: <font name='Mono'>wr = psel &amp; penable &amp; pwrite</font> and "
        "<font name='Mono'>rd = psel &amp; penable &amp; ~pwrite</font> mark the single APB ACCESS cycle in every peripheral.",
        "<b>Sticky flags</b>: set by a one-cycle event, cleared by writing 1; the event assignment comes last so it wins.",
        "<b>Write-1-to-set / write-1-to-clear</b>: bit-wise register updates without read-modify-write races."])
    s.append(PageBreak())
    return s


def references():
    s = [P("References", "h1")]
    s += bullets([
        "RISC-V International, <i>The RISC-V Instruction Set Manual, Volume I: Unprivileged ISA</i> (RV32I, M, Zicsr, Zifencei).",
        "RISC-V International, <i>The RISC-V Instruction Set Manual, Volume II: Privileged Architecture</i> (machine mode, CSRs, traps, CLINT/PLIC models).",
        "Arm, <i>AMBA 3 AHB-Lite Protocol Specification</i> (IHI 0033) and <i>AMBA APB Protocol Specification</i> (IHI 0024).",
        "Espressif Systems, <i>ESP32-C3 Series Datasheet</i>, documentation.espressif.com/esp32-c3_datasheet_en.pdf.",
        "riscv-software-src/riscv-tests, github.com/riscv-software-src/riscv-tests (rv32ui, rv32um).",
        "Tools: Icarus Verilog 12, Verilator 5.020, Yosys 0.33, nextpnr-ecp5, clang/LLVM 18 (RV32IM target)."])
    return s
