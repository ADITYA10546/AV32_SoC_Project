"""Per-module reference content: purpose, role in the chip, internal diagram (DOT), register map."""
from pdfkit import c

PARTS = [
    ("A", "Common building blocks", ["av32_sync2", "av32_sync_fifo", "av32_rstgen"]),
    ("B", "On-chip buses and memories", ["av32_ahbl_ic", "av32_ahbl_mem", "av32_ahb2apb", "av32_apb_mux"]),
    ("C", "The RISC-V CPU core", ["av32_regfile", "av32_alu", "av32_muldiv", "av32_decoder", "av32_csr",
                                 "av32_fetch", "av32_core"]),
    ("D", "Peripherals", ["av32_gpio", "av32_uart", "av32_spi", "av32_i2c", "av32_ledc", "av32_timg",
                          "av32_systimer", "av32_intc", "av32_syscon"]),
    ("E", "Chip integration", ["av32_soc", "av32_chip"]),
]

P_ = 'shape=plaintext, style="", fontsize=9, fontcolor="#374151"'

M = {}

M["av32_sync2"] = dict(cat="sys", title="Two-flip-flop synchronizer",
    purpose="Brings an asynchronous signal (a GPIO pin, a UART RX line) safely into the clk domain. "
            "The first flip-flop may go metastable; the second samples it a full clock later, when it has "
            "settled with overwhelming probability.",
    role="Used once, inside the GPIO block, for all 22 pads. Every peripheral that reads a pin through the "
         "GPIO matrix therefore receives clean, synchronous signals.",
    points=["Parameterised width and reset value (idle-high lines reset to 1).",
            "ASYNC_REG attribute keeps both flops together in an FPGA and tells timing tools they form a synchronizer.",
            "Latency: 2 clocks. This is why SPI and I2C enforce a minimum clock divider."],
    dot=f'''d [label="d\\n(async pin)", {P_}]; m [label="meta flop\\n(may go metastable)", {c("sys")}];
           s [label="sync flop\\n(settled)", {c("sys")}]; q [label="q\\n(clk domain)", {P_}];
           d -> m -> s -> q; ck [label="clk / rst_n", {P_}]; ck -> m [style=dashed]; ck -> s [style=dashed];''')

M["av32_sync_fifo"] = dict(cat="mem", title="Synchronous FIFO",
    purpose="A first-in, first-out queue with first-word-fall-through output: the oldest entry is always "
            "visible on rdata. Full/empty come from pointers with an extra wrap bit, so no counter register is needed.",
    role="Buffers bytes between the CPU (APB writes and reads) and the serial shift registers of both UARTs "
         "(16 entries) and the SPI controller (8 entries).",
    points=["Push into a full FIFO and pop from an empty FIFO are ignored, so the pointers can never be corrupted.",
            "The storage array has no reset (it maps to LUT-RAM); only the pointers are reset.",
            "clr is a synchronous flush used by the 'FIFO reset' bits of the peripherals."],
    dot=f'''w [label="push / wdata", {P_}]; wp [label="write pointer\\n(AW+1 bits)", {c("sys")}];
           mem [label="storage array\\nDEPTH x WIDTH", {c("mem")}]; rp [label="read pointer\\n(AW+1 bits)", {c("sys")}];
           st [label="status\\nempty / full / count", {c("neutral")}]; r [label="rdata (head)", {P_}];
           pp [label="pop", {P_}]; w -> wp; w -> mem; wp -> mem; wp -> st; rp -> st; rp -> mem; mem -> r; pp -> rp;''')

M["av32_rstgen"] = dict(cat="sys", title="Reset generator",
    purpose="Turns the asynchronous power-on reset pin and the internal reset requests (watchdog, software) into a "
            "clean system reset that asserts asynchronously and releases synchronously, and records the reset cause.",
    role="The only block on the power-on reset; everything else in the SoC is reset by sys_rst_n. Its cause "
         "register survives watchdog and software resets, so firmware can tell why it rebooted (like esp_reset_reason()).",
    points=["Reset synchronizer: asynchronous assert, synchronous de-assert (2 flops).",
            "Every system reset is stretched to 15 clocks.",
            "One-hot cause: bit0 power-on, bit1 watchdog, bit2 software."],
    dot=f'''por [label="por_n pin", {P_}]; sy [label="2-flop reset\\nsynchronizer", {c("sys")}];
           cnt [label="stretch counter\\n+ cause register", {c("sys")}]; o1 [label="sys_rst_n\\n(whole SoC)", {P_}];
           o2 [label="cause[2:0]", {P_}]; rq [label="wdt_req / sw_req", {P_}];
           por -> sy -> cnt [label="por_rst_n"]; rq -> cnt; cnt -> o1; cnt -> o2;''')

M["av32_ahbl_ic"] = dict(cat="bus", title="AHB-Lite interconnect",
    purpose="Connects one AHB-Lite master to several slaves: decodes the address into one HSEL per slave, remembers "
            "which slave owns the current data phase, multiplexes the responses back, and contains the default slave "
            "that answers unmapped addresses with a two-cycle ERROR.",
    role="Instantiated twice: the instruction bus (ROM, SRAM) and the data bus (ROM, SRAM, APB bridge). The default "
         "slave is what turns a wild pointer into a precise access-fault exception.",
    points=["Address decode by BASE/MASK parameter pairs (flattened vectors).",
            "Data-phase owner register updated only when HREADY is high (pipelined AHB).",
            "IDLE transfers select nobody and always complete with OKAY in zero wait states."],
    dot=f'''a [label="HADDR / HTRANS\\n(master)", {P_}]; dec [label="address decoder\\nBASE / MASK", {c("bus")}];
           own [label="data-phase owner\\ndp_sel (register)", {c("bus")}]; dflt [label="default slave\\n2-cycle ERROR", {c("io")}];
           mux [label="response mux\\nHRDATA / HREADY / HRESP", {c("bus")}]; s [label="slaves", {P_}];
           m [label="to master\\n+ HREADY to slaves", {P_}];
           a -> dec -> s [label="HSEL"]; dec -> own; dec -> dflt; s -> mux; own -> mux; dflt -> mux; mux -> m;''')

M["av32_ahbl_mem"] = dict(cat="mem", title="Dual-port AHB-Lite memory (ROM / SRAM)",
    purpose="On-chip memory with two AHB-Lite slave ports: port A (read-only) for instruction fetch and port B "
            "(read/write, byte enables) for data. WRITABLE=0 builds the boot ROM (writes answer ERROR); WRITABLE=1 "
            "builds the SRAM.",
    role="The 16 KB boot ROM at 0x4000_0000 and the 64 KB SRAM at 0x3FC8_0000. Two ports let the CPU fetch code "
         "and access data in the same cycle.",
    points=["Zero-wait-state reads on both ports; a read right after a write on port B costs one wait state.",
            "Port B is written in the single-address block-RAM template, so synthesis maps it to true dual-port block RAM "
            "(found and fixed through Yosys).",
            "$readmemh pre-load (INIT_FILE) also initialises FPGA block RAM."],
    dot=f'''pa [label="port A (I-bus)", {P_}]; ra [label="read register", {c("mem")}];
           pb [label="port B (D-bus)", {P_}]; dp [label="data-phase regs\\naddr, byte enables", {c("bus")}];
           arb [label="single-port control\\nwrite / read / delayed read", {c("bus")}];
           ram [label="RAM array\\n32-bit words", {c("mem")}]; err [label="ROM write\\nERROR response", {c("io")}];
           pa -> ra; ra -> ram [dir=both]; pb -> dp -> arb -> ram [dir=both]; dp -> err;''')

M["av32_ahb2apb"] = dict(cat="bus", title="AHB-Lite to APB3 bridge",
    purpose="Makes the whole peripheral region appear as one AHB-Lite slave. Each AHB transfer becomes one APB "
            "transfer (SETUP then ACCESS); PSLVERR becomes an AHB ERROR response.",
    role="Data-bus slave 2. Every peripheral register access passes through it, adding one wait state.",
    points=["4-state FSM: IDLE, SETUP, ACCESS, ERR.",
            "Back-to-back transfers go straight from ACCESS to SETUP.",
            "PWDATA comes directly from HWDATA, which AHB keeps stable for the whole data phase."],
    rankdir="LR",
    dot='''node [shape=circle, width=0.75, fixedsize=true, style="filled", fillcolor="#E2E8F0", color="#475569"];
           IDLE; SETUP; ACCESS; ERR;
           IDLE -> SETUP [label="AHB transfer"]; SETUP -> ACCESS [label="always"];
           ACCESS -> ACCESS [label="!PREADY"]; ACCESS -> IDLE [label="PREADY, no new"];
           ACCESS -> SETUP [label="PREADY + new transfer"]; ACCESS -> ERR [label="PREADY & PSLVERR"];
           ERR -> IDLE; ERR -> SETUP [label="new transfer"]; IDLE -> IDLE [label="idle"];''')

M["av32_apb_mux"] = dict(cat="bus", title="APB slot decoder",
    purpose="Splits the 64 KB peripheral window into sixteen 4 KB slots (PADDR[15:12]), generates one PSEL per "
            "peripheral, and multiplexes PRDATA/PREADY/PSLVERR back to the bridge.",
    role="Ten slots are populated (UART0 ... SYSCON). An access to an empty slot completes immediately with PSLVERR, "
         "which the CPU sees as an access fault.",
    points=["Purely combinational.", "Unmapped slot: PRDATA = 0, PREADY = 1, PSLVERR = 1."],
    dot=f'''a [label="PADDR[15:12]\\nPSEL", {P_}]; d [label="slot decoder", {c("bus")}];
           p [label="10 peripherals", {c("per")}]; m [label="response mux\\n(+ PSLVERR if empty)", {c("bus")}];
           b [label="to bridge", {P_}]; a -> d -> p [label="psel_s[9:0]"]; p -> m -> b;''')

M["av32_regfile"] = dict(cat="cpu", title="Integer register file",
    purpose="The 31 writable general-purpose registers (x0 is hard-wired to zero) with two combinational read "
            "ports and one write port. A write-through bypass returns the value being written in the same cycle.",
    role="Read in the ID stage, written from the WB stage. The bypass is also how load and CSR results reach the "
         "next instructions, because those values are not forwarded inside EX (a timing decision).",
    points=["No reset (registers are undefined after reset per the RISC-V spec; start-up code clears them).",
            "Maps to LUT-RAM on FPGAs or a register-file macro in an ASIC."],
    dot=f'''ra [label="ra1, ra2\\n(rs1, rs2)", {P_}]; arr [label="31 x 32-bit array\\n(x1..x31)", {c("cpu")}];
           byp [label="x0 = 0 /\\nwrite-through bypass", {c("cpu")}]; rd [label="rd1, rd2", {P_}];
           w [label="we, wa, wd\\n(from WB)", {P_}]; ra -> arr -> byp -> rd; w -> arr; w -> byp;''')

M["av32_alu"] = dict(cat="cpu", title="Arithmetic logic unit",
    purpose="Executes the ten RV32I integer operations. The 4-bit operation code is simply {instr[30], funct3}, "
            "the ISA's own encoding, so the decoder needs no translation table.",
    role="Used in EX for arithmetic/logic results, load/store addresses, AUIPC/LUI and branch/jump targets.",
    points=["Bit 3 matters only for ADD/SUB and SRL/SRA.", "Signed comparisons and arithmetic shift use $signed()."],
    dot=f'''ab [label="a, b, op", {P_}]; add [label="adder /\\nsubtractor", {c("cpu")}]; sh [label="shifter\\nSLL SRL SRA", {c("cpu")}];
           cmp [label="compare\\nSLT SLTU", {c("cpu")}]; lg [label="logic\\nAND OR XOR", {c("cpu")}];
           mx [label="result mux\\n(op)", {c("cpu")}]; y [label="y", {P_}];
           ab -> add -> mx; ab -> sh -> mx; ab -> cmp -> mx; ab -> lg -> mx; mx -> y;''')

M["av32_muldiv"] = dict(cat="cpu", title="Multiply / divide unit (RV32M)",
    purpose="Implements MUL, MULH, MULHSU, MULHU (registered operands, result one cycle later) and DIV, DIVU, REM, "
            "REMU (radix-2 restoring division, 32 iterations), including the RISC-V divide-by-zero and overflow rules.",
    role="Started by the EX stage for every M instruction; EX holds (ex_hold) until done. Multiplying from registers "
         "was a timing fix: the single-cycle version limited the chip to 40 MHz.",
    points=["Multiply: 2 cycles. Divide: 34 cycles (start + 32 steps + handshake).",
            "Signed division works on magnitudes with a final sign fix; special cases fall out of the algorithm.",
            "kill (pipeline flush) has priority, so a squashed instruction never leaves a stale result."],
    dot=f'''in [label="a, b, op\\nstart / kill / ack", {P_}]; ops [label="operand registers\\n33-bit sign-extended", {c("cpu")}];
           mul [label="33x33 multiplier\\n(DSP blocks)", {c("cpu")}]; abs [label="|a|, |b|", {c("cpu")}];
           div [label="restoring divider\\nquo / rem / dvs\\n32 steps", {c("cpu")}]; fix [label="sign fix", {c("cpu")}];
           sel [label="result select", {c("cpu")}]; out [label="y, busy, done", {P_}];
           in -> ops -> mul -> sel; in -> abs -> div -> fix -> sel; sel -> out;''')

M["av32_decoder"] = dict(cat="cpu", title="Instruction decoder",
    purpose="Purely combinational decoder for RV32IM + Zicsr + Zifencei. Produces register numbers, the immediate, "
            "ALU controls and instruction-class flags, and flags every illegal encoding (including unimplemented CSRs, "
            "writes to read-only CSRs and 16-bit compressed encodings).",
    role="The ID stage. An illegal instruction has all its side-effect flags cleared and travels down the pipeline "
         "only to raise cause 2 at write-back.",
    points=["Register fields are extracted without looking at the opcode (RISC-V keeps them in fixed places).",
            "Five immediate formats, all sign-extended from bit 31.",
            "Default-NOP coding style: no latches, easy review."],
    dot=f'''i [label="instr[31:0]", {P_}]; f [label="fixed fields\\nrs1 rs2 rd funct3", {c("cpu")}];
           im [label="immediates\\nI S B U J", {c("cpu")}]; op [label="opcode decode\\n(case)", {c("cpu")}];
           lg [label="legality\\nfunct7, CSR list,\\nread-only, 16-bit", {c("io")}]; o [label="controls, imm,\\nillegal", {P_}];
           i -> f -> o; i -> im -> o; i -> op -> o; i -> lg -> op;''')

M["av32_csr"] = dict(cat="sys", title="Machine-mode CSRs, traps and interrupts",
    purpose="Holds the machine-mode control and status registers (mstatus, misa, mie, mtvec, mscratch, mepc, mcause, "
            "mtval, mip, mcycle, minstret, time, mimpid, mhartid), performs trap entry and MRET, and arbitrates the "
            "three interrupt sources.",
    role="Accessed from WB, the single in-order commit point, so CSR side effects are always precise.",
    points=["Atomic read-modify-write (CSRRW / CSRRS / CSRRC).",
            "Vectored mode: interrupts jump to BASE + 4 x cause; BASE is forced to 64-byte alignment so the vector is a "
            "concatenation, not an adder (timing fix).",
            "Priority: external (11) > software (3) > timer (7)."],
    dot=f'''ci [label="CSR instruction\\naddr, op, wsrc", {P_}]; rm [label="read mux\\n+ RMW", {c("sys")}];
           regs [label="mstatus mie mtvec\\nmscratch mepc mcause\\nmtval mcycle minstret", {c("sys")}];
           tr [label="trap / mret", {P_}]; irq [label="irq_ext, irq_timer,\\nirq_sw", {P_}];
           ar [label="enable + priority", {c("sys")}]; vec [label="exc_vector /\\nirq_vector", {c("sys")}];
           o [label="rdata, irq_req,\\nirq_code, mepc", {P_}];
           ci -> rm -> regs; tr -> regs; regs -> rm; irq -> ar; regs -> ar; ar -> vec; regs -> vec; rm -> o; ar -> o;''')

M["av32_fetch"] = dict(cat="cpu", title="Instruction fetch unit",
    purpose="The IF stage: an AHB-Lite instruction master that obeys the wait-state rules (a stretched address "
            "phase is repeated unchanged), tracks the data phase, discards wrong-path fetches after a redirect, and "
            "buffers up to two instructions in a circular queue with a bypass to decode.",
    role="Keeps bus timing independent of pipeline stalls: HTRANS depends only on registered state.",
    points=["Issue rule: fetch only if queued + in-flight instructions leave room.",
            "Redirect while an address phase is frozen is remembered (rd_pend) and applied later.",
            "Queue data written on every arrival; the late decode handshake only moves the pointers (timing fix)."],
    dot=f'''rd [label="redirect\\n(branch / trap / irq)", {P_}]; ap [label="address phase\\nfa_pc, fa_hold, rd_pend", {c("cpu")}];
           bus [label="I-bus\\nHADDR/HTRANS/HRDATA", {c("bus")}]; dpt [label="data-phase tracker\\ndp_valid, dp_kill", {c("cpu")}];
           q [label="2-entry circular queue\\n{{fault, pc, instr}}", {c("mem")}]; mx [label="head / bypass mux", {c("cpu")}];
           id [label="to decode\\n(valid/ready)", {P_}];
           rd -> ap -> bus; bus -> dpt -> q; dpt -> mx [label="bypass"]; q -> mx -> id; ap -> dpt;''')

M["av32_core"] = dict(cat="cpu", title="CPU core: 5-stage pipeline",
    purpose="Ties fetch, decode, register file, ALU, multiply/divide and CSRs into an in-order 5-stage pipeline with "
            "two AHB-Lite masters, operand forwarding, hazard detection, precise exceptions, drain-then-trap interrupts "
            "and WFI.",
    role="The processor of the chip (the ESP32-C3 uses a 4-stage RV32IMC core at up to 160 MHz). Machine mode only, "
         "which is all an MCU firmware needs.",
    points=["Branches resolve in EX with static not-taken prediction (2-cycle penalty).",
            "Loads and CSR reads are late results: consumers wait in ID and get the value through the register-file bypass.",
            "Exceptions are taken in WB; interrupts are taken in ID once EX/MEM/WB are empty.",
            "A load/store is cancelled in MEM if an older instruction in WB traps (AHB two-cycle ERROR rule)."],
    dot=None)

M["av32_gpio"] = dict(cat="io", title="GPIO controller and GPIO matrix",
    purpose="22 general-purpose I/Os with ESP32-style registers (OUT/ENABLE with write-1-to-set/clear variants, IN, "
            "STATUS), per-pin interrupts (rising, falling, any edge, low, high level), open-drain mode, and a full "
            "matrix: any peripheral output signal to any pin, any pin to any peripheral input.",
    role="Sits between every peripheral and the pads. It is the single place where pins are synchronized.",
    points=["FUNC_OUT_SEL = 63 selects plain GPIO (reset default); FUNC_IN_SEL = 63 feeds a constant 1 (idle).",
            "OE from GPIO_ENABLE or from the peripheral (OE_SEL), enabling true open-drain I2C on any pin.",
            "Interrupt events win over a simultaneous W1TC clear, so no event is lost."],
    dot=f'''pin [label="pad_in[21:0]", {P_}]; sy [label="2-flop sync", {c("sys")}]; inr [label="IN + edge/level\\ndetect -> STATUS", {c("io")}];
           im [label="input matrix\\nFUNC_IN_SEL", {c("io")}]; si [label="sig_in to\\nperipherals", {P_}];
           so [label="sig_out / sig_oe\\nfrom peripherals", {P_}]; regs [label="OUT, ENABLE\\n(W1TS / W1TC)", {c("io")}];
           om [label="output matrix\\nFUNC_OUT_SEL, invert,\\nOE select, open drain", {c("io")}]; po [label="pad_out / pad_oe", {P_}];
           irq [label="irq", {P_}];
           pin -> sy -> inr -> irq; sy -> im -> si; so -> om; regs -> om -> po;''')

M["av32_uart"] = dict(cat="per", title="UART",
    purpose="Asynchronous serial port with 16-byte TX and RX FIFOs, a 12.4 fractional baud divider (like the ESP32 "
            "UART_CLKDIV), 16x oversampling with 3-sample majority voting, optional parity, 1 or 2 stop bits, internal "
            "loopback, and maskable interrupts (FIFO thresholds, overflow, framing, parity, TX done).",
    role="UART0 is the console (TX on GPIO21 and RX on GPIO20 in the tests, as on ESP32-C3 boards); UART1 is a "
         "second port.",
    points=["Reset state can print immediately: 8N1, 115200 baud at 50 MHz.",
            "False-start rejection and mid-stop-bit completion make RX robust.",
            "Verified: RX from the testbench, UART1 with parity and 2 stop bits looped through a pad."],
    dot=f'''apb [label="APB registers", {c("bus")}]; txf [label="TX FIFO 16x8", {c("mem")}]; baud [label="fractional baud\\ngenerator (16x tick)", {c("sys")}];
           tx [label="TX shifter\\nstart / data / parity / stop", {c("per")}]; txd [label="txd", {P_}];
           rxd [label="rxd (or loopback)", {P_}]; rx [label="RX sampler\\nmajority vote", {c("per")}];
           rxf [label="RX FIFO 16x8", {c("mem")}]; irq [label="irq", {P_}];
           apb -> txf -> tx -> txd; baud -> tx; baud -> rx; rxd -> rx -> rxf -> apb; apb -> irq;''')

M["av32_spi"] = dict(cat="per", title="SPI master (GP-SPI)",
    purpose="SPI master supporting all four modes (CPOL/CPHA), MSB- or LSB-first, 8-byte TX and RX FIFOs, continuous "
            "back-to-back bytes, automatic or manual chip select, a programmable SCK divider and done/overflow interrupts.",
    role="Talks to sensors, displays and flash through any pins (via the matrix). Minimum SCK half period is 4 clocks "
         "because MISO passes through a 2-flop synchronizer.",
    points=["16 SCK edges per byte; each edge samples or shifts depending on the mode.",
            "Verified in all 4 modes, MSB and LSB first, with MOSI looped to MISO through one pad."],
    dot=f'''apb [label="APB registers", {c("bus")}]; txf [label="TX FIFO 8x8", {c("mem")}];
           sh [label="shifter + SCK generator\\nCPOL / CPHA / LSB", {c("per")}]; cs [label="CS control\\nauto / manual", {c("per")}];
           o [label="SCK, MOSI, CS", {P_}]; mi [label="MISO", {P_}]; rxf [label="RX FIFO 8x8", {c("mem")}];
           apb -> txf -> sh -> o; sh -> cs -> o; mi -> sh -> rxf -> apb;''')

M["av32_i2c"] = dict(cat="per", title="I2C master",
    purpose="Byte-command I2C master (START, WRITE, READ with ACK/NACK, STOP, repeated START) with open-drain outputs "
            "and clock-stretching support. Every bit and condition is four quarter-period phases.",
    role="Talks to I2C sensors and EEPROMs. Verified against a behavioural EEPROM model that stretches the clock.",
    points=["Outputs are 'pull low' enables; the matrix drives 0 or floats; pull-ups set the high level.",
            "SCL release waits until the line really reads high (stretching).",
            "STATUS reports busy, NACK, done and the live line levels."],
    dot=f'''apb [label="APB: CMD, TXDATA", {c("bus")}]; seq [label="command sequencer\\nSTART / 9 bit slots / STOP\\n4 phases each", {c("per")}];
           tm [label="quarter-period timer\\n+ stretch wait", {c("sys")}]; o [label="scl_lo, sda_lo", {P_}];
           i [label="scl_in, sda_in", {P_}]; st [label="RXDATA, NACK,\\ndone -> irq", {c("per")}];
           apb -> seq -> o; tm -> seq; i -> seq -> st;''')

M["av32_ledc"] = dict(cat="per", title="LED PWM controller (LEDC)",
    purpose="One timer (prescaler plus 1- to 15-bit resolution) shared by six channels. Each channel has duty, "
            "phase (hpoint), invert and idle level. New duty values are double-buffered and applied at the period "
            "boundary, so outputs never glitch.",
    role="LED dimming, servo and motor-ESC signals (useful for the quadcopter flight controller).",
    points=["Output active while hpoint <= count < hpoint + duty.", "Overflow interrupt once per period."],
    dot=f'''pre [label="prescaler", {c("sys")}]; cnt [label="counter\\n0 .. 2^res - 1", {c("per")}];
           sh [label="shadow -> active\\n(at wrap)", {c("mem")}]; ch [label="6 channel comparators\\nhpoint, duty, invert", {c("per")}];
           o [label="pwm[5:0]", {P_}]; irq [label="overflow irq", {P_}];
           pre -> cnt -> ch -> o; cnt -> sh [label="wrap"]; sh -> ch; cnt -> irq;''')

M["av32_timg"] = dict(cat="sys", title="Timer group: 64-bit timer + watchdog",
    purpose="A 64-bit up/down timer with prescaler, alarm (auto-cleared enable), auto-reload and atomic snapshot read; "
            "plus a two-stage main watchdog (interrupt, then system reset) protected by the ESP32 key 0x50D83AA1.",
    role="Periodic interrupts and protection against firmware hangs. The watchdog reset path was verified end to end: "
         "stage-0 interrupt, stage-1 reset, reboot with RESET_CAUSE = watchdog.",
    points=["Alarm uses >= / <= so an alarm set slightly in the past still fires.",
            "Watchdog registers (including FEED) are writable only while unlocked."],
    dot=f'''tp [label="prescaler", {c("sys")}]; tc [label="64-bit counter\\nup / down", {c("sys")}];
           al [label="alarm compare\\n+ auto-reload", {c("sys")}]; i0 [label="irq_t0", {P_}];
           key [label="write-protect key\\n0x50D83AA1", {c("io")}]; wd [label="watchdog stages\\nstage0 -> stage1", {c("sys")}];
           o1 [label="irq_wdt", {P_}]; o2 [label="wdt_rst", {P_}];
           tp -> tc -> al -> i0; key -> wd -> o1; wd -> o2;''')

M["av32_systimer"] = dict(cat="sys", title="System timer (CLINT-compatible)",
    purpose="A free-running 64-bit mtime with prescaler, a 64-bit mtimecmp, and msip: the standard RISC-V machine "
            "timer and software interrupt, playing the role of the ESP32-C3 SYSTIMER.",
    role="The OS tick (FreeRTOS's RISC-V port uses exactly this model) and the source of the core's time CSR.",
    points=["Timer interrupt is a level while mtime >= mtimecmp.", "mtimecmp resets to all ones (no early interrupt)."],
    dot=f'''pre [label="prescaler", {c("sys")}]; mt [label="mtime (64-bit)", {c("sys")}];
           cmp [label=">= mtimecmp", {c("sys")}]; o1 [label="irq_timer (MTIP)", {P_}];
           ms [label="msip", {c("sys")}]; o2 [label="irq_soft (MSIP)", {P_}]; o3 [label="mtime -> time CSR", {P_}];
           pre -> mt -> cmp -> o1; ms -> o2; mt -> o3;''')

M["av32_intc"] = dict(cat="sys", title="Interrupt controller (PLIC-style)",
    purpose="Collects up to 15 level-sensitive interrupt sources, applies per-source priority (0-7) and enable, "
            "a threshold, and claim/complete gateways; drives the core's machine external interrupt.",
    role="Plays the part of the ESP32-C3 interrupt matrix using the standard RISC-V PLIC programming model.",
    points=["Balanced 4-level comparator tree (a 15-stage chain was the chip's slowest path).",
            "Winner and interrupt line are registered; a claim returns the registered winner.",
            "Ties go to the lowest ID."],
    dot=f'''src [label="src[15:1]", {P_}]; gw [label="gateways\\npending / in-flight", {c("sys")}];
           en [label="priority + enable", {c("sys")}]; tree [label="4-level comparator tree", {c("sys")}];
           th [label="> threshold", {c("sys")}]; bq [label="best_q (register)", {c("sys")}];
           o [label="irq (MEIP),\\nCLAIM value", {P_}]; cm [label="claim / complete", {P_}];
           src -> gw -> en -> tree -> th -> bq -> o; cm -> gw;''')

M["av32_syscon"] = dict(cat="sys", title="System controller",
    purpose="Chip identification ('AV32'), reset cause, keyed software reset, per-peripheral resets, the system clock "
            "frequency for drivers, scratch registers and a software status word.",
    role="Like the ESP32 SYSTEM block. The simulation testbench watches SW_STATUS for pass/fail codes.",
    points=["SW_RESET needs key 0xA5 in bits [31:24].", "PERIPH_RST bits hold individual peripherals in reset."],
    dot=f'''apb [label="APB writes", {c("bus")}]; key [label="key check\\n0xA5 + bit0", {c("io")}]; sw [label="sw_rst pulse", {P_}];
           pr [label="PERIPH_RST", {c("sys")}]; o [label="periph_rst[7:0]", {P_}];
           ro [label="CHIP_ID, CLK_HZ,\\nRESET_CAUSE (read-only)", {c("sys")}];
           apb -> key -> sw; apb -> pr -> o; ro -> apb [dir=back, label="reads"];''')

M["av32_soc"] = dict(cat="neutral", title="SoC top level",
    purpose="The chip's block diagram written as code: instantiates the core, the instruction and data AHB-Lite "
            "interconnects, ROM, SRAM, the APB bridge and decoder, all peripherals, the GPIO matrix signal tables, "
            "interrupt wiring and reset generation.",
    role="Everything inside the pads. Its external interface is one clock, one reset and 22 GPIOs.",
    points=["ESP32-C3-style address map: ROM 0x4000_0000, SRAM 0x3FC8_0000, peripherals 0x6000_0000.",
            "Interrupt IDs: 1 UART0, 2 UART1, 3 GPIO, 4 SPI, 5 I2C, 6 LEDC, 7 TIMG timer, 8 watchdog."],
    dot=None)

M["av32_chip"] = dict(cat="io", title="Chip top with pad ring",
    purpose="Wraps the SoC with bidirectional tri-state GPIO pads: drive pad_out when pad_oe is set, otherwise high "
            "impedance.",
    role="The level that goes onto an FPGA (IOBUFs are inferred) or into an ASIC pad ring (foundry I/O cells).",
    points=["Pins read back their own driven value, which lets the tests loop a signal through a single pad."],
    dot=f'''soc [label="av32_soc", {c("neutral")}]; tri [label="22 tri-state buffers", {c("io")}];
           pins [label="gpio[21:0]\\n(inout pins)", {P_}];
           soc -> tri [label="pad_out, pad_oe"]; tri -> pins [dir=both]; pins -> soc [label="gpio_in", constraint=false];''')

# --------------------------------------------------------------------------- register maps
R = {}
R["av32_uart"] = [
    ("0x00", "DATA", "RW", "-", "Write: push byte to TX FIFO. Read: pop byte from RX FIFO (bits 7:0)."),
    ("0x04", "STATUS", "RO", "0x6", "[0] TX full [1] TX empty [2] RX empty [3] RX full [4] busy [12:8] TX count [20:16] RX count"),
    ("0x08", "CONF", "RW", "0x03", "[0] TX en [1] RX en [2] parity en [3] odd parity [4] 2 stop bits [5] loopback; [6]/[7] write 1 = flush TX/RX FIFO"),
    ("0x0C", "CLKDIV", "RW", "0x1B2", "[15:4] integer, [3:0] fraction (1/16). Tick = 16 x baud. 0x1B2 = 27.125 -> 115200 Bd at 50 MHz"),
    ("0x10", "INT_RAW", "RO", "-", "[0] RX >= threshold [1] TX <= threshold [2] RX overflow [3] framing err [4] parity err [5] TX done"),
    ("0x14", "INT_ENA", "RW", "0", "Interrupt enables (same bits)"),
    ("0x18", "INT_ST", "RO", "0", "INT_RAW & INT_ENA"),
    ("0x1C", "INT_CLR", "WO", "-", "Write 1 to clear sticky bits 2..5"),
    ("0x20", "FIFO_THR", "RW", "0x001", "[4:0] RX threshold, [12:8] TX threshold"),
]
R["av32_spi"] = [
    ("0x00", "DATA", "RW", "-", "Write: push byte to TX FIFO (starts a transfer). Read: pop RX byte."),
    ("0x04", "STATUS", "RO", "-", "[0] busy [1] TX full [2] TX empty [3] RX empty [4] RX full [11:8] TX count [19:16] RX count"),
    ("0x08", "CONF", "RW", "0x20", "[0] enable [1] CPOL [2] CPHA [3] LSB first [4] manual CS [5] CS level; [6]/[7] flush TX/RX"),
    ("0x0C", "CLKDIV", "RW", "3", "SCK half period = max(CLKDIV, 3) + 1 clocks"),
    ("0x10", "INT_RAW", "RO", "0", "[0] transfer done [1] RX overflow"),
    ("0x14", "INT_ENA", "RW", "0", "Interrupt enables"),
    ("0x18", "INT_CLR", "WO", "-", "Write 1 to clear"),
    ("0x1C", "INT_ST", "RO", "0", "INT_RAW & INT_ENA"),
]
R["av32_i2c"] = [
    ("0x00", "CLKDIV", "RW", "124", "Quarter SCL period - 1 (min 3). 124 = 100 kHz at 50 MHz"),
    ("0x04", "CTRL", "RW", "0", "[0] enable"),
    ("0x08", "TXDATA", "RW", "0", "Byte for the next WRITE command"),
    ("0x0C", "RXDATA", "RO", "0", "Byte received by the last READ command"),
    ("0x10", "CMD", "WO", "-", "[0] START [1] STOP [2] WRITE [3] READ [4] send NACK after read. Executes START, byte, STOP in order"),
    ("0x14", "STATUS", "RO", "-", "[0] busy [1] NACK received [2] done [3] SCL level [4] SDA level"),
    ("0x18", "INT_ENA", "RW", "0", "[0] done interrupt enable"),
    ("0x1C", "INT_CLR", "WO", "-", "[0] write 1 to clear done"),
]
R["av32_gpio"] = [
    ("0x000", "OUT", "RW", "0", "Output level per pin (GPIO mode)"),
    ("0x004", "OUT_W1TS", "WO", "-", "Write 1 = set OUT bit"),
    ("0x008", "OUT_W1TC", "WO", "-", "Write 1 = clear OUT bit"),
    ("0x00C", "ENABLE", "RW", "0", "Output enable per pin"),
    ("0x010", "ENABLE_W1TS", "WO", "-", "Write 1 = set ENABLE bit"),
    ("0x014", "ENABLE_W1TC", "WO", "-", "Write 1 = clear ENABLE bit"),
    ("0x018", "IN", "RO", "-", "Synchronized pin levels"),
    ("0x01C", "STATUS", "RO", "0", "Latched interrupt flags per pin"),
    ("0x020", "STATUS_W1TC", "WO", "-", "Write 1 = clear flag"),
    ("0x100+4n", "PINn", "RW", "0", "[2:0] INT_TYPE (0 off, 1 rise, 2 fall, 3 any, 4 low, 5 high) [3] open drain"),
    ("0x200+4n", "FUNCn_OUT_SEL", "RW", "0x3F", "[5:0] signal (63 = GPIO) [6] invert [7] OE from ENABLE register"),
    ("0x300+4k", "FUNCk_IN_SEL", "RW", "0x3F", "[5:0] pin (63 = constant 1, other = 0) [6] invert"),
]
R["av32_ledc"] = [
    ("0x00", "TIMER_CONF", "RW", "0x08", "[3:0] resolution bits (1..15) [4] pause; [5] write 1 = reset timer"),
    ("0x04", "TIMER_DIV", "RW", "0", "Counter steps every DIV + 1 clocks"),
    ("0x08", "TIMER_CNT", "RO", "-", "Current count"),
    ("0x0C", "INT_RAW", "RO", "0", "[0] overflow (period end)"),
    ("0x10", "INT_ENA", "RW", "0", "[0] overflow interrupt enable"),
    ("0x14", "INT_CLR", "WO", "-", "[0] write 1 to clear"),
    ("0x20+0x10n", "CHn_CONF", "RW", "0", "[0] enable [1] idle level [2] invert"),
    ("0x24+0x10n", "CHn_HPOINT", "RW", "0", "Phase: output starts at this count"),
    ("0x28+0x10n", "CHn_DUTY", "RW", "0", "Pulse width in counts (applied at next period)"),
]
R["av32_timg"] = [
    ("0x00", "T0_CONFIG", "RW", "0x10002", "[0] enable [1] up [2] auto-reload [3] alarm enable (self-clearing) [31:16] divider"),
    ("0x04/0x08", "T0_LO / T0_HI", "RO", "0", "Counter snapshot (latched by T0_UPDATE)"),
    ("0x0C", "T0_UPDATE", "WO", "-", "Write: latch the 64-bit counter into the snapshot"),
    ("0x10/0x14", "T0_ALARMLO/HI", "RW", "0", "Alarm value"),
    ("0x18/0x1C", "T0_LOADLO/HI", "RW", "0", "Reload value"),
    ("0x20", "T0_LOAD", "WO", "-", "Write: counter <- load value"),
    ("0x40", "WDT_CONFIG", "RW*", "0x12 (off)", "[0] enable [2:1] stage-0 action [4:3] stage-1 action (0 none, 1 irq, 2 reset)"),
    ("0x44", "WDT_PRESCALE", "RW*", "0", "Watchdog tick every PRESCALE + 1 clocks"),
    ("0x48/0x4C", "WDT_STG0/1", "RW*", "0xFFFFFF", "Stage timeouts in ticks"),
    ("0x50", "WDT_FEED", "WO*", "-", "Write: restart from stage 0"),
    ("0x54", "WDT_WPROTECT", "RW", "locked", "Write 0x50D83AA1 to unlock, anything else to lock; reads 1 when locked"),
    ("0x60/0x64/0x68", "INT_ENA/CLR/RAW", "-", "0", "[0] timer alarm [1] watchdog stage-0"),
]
R["av32_systimer"] = [
    ("0x00", "MSIP", "RW", "0", "[0] machine software interrupt"),
    ("0x04", "PRESCALE", "RW", "0", "mtime increments every PRESCALE + 1 clocks"),
    ("0x08/0x0C", "MTIME_LO/HI", "RW", "0", "64-bit time"),
    ("0x10/0x14", "MTIMECMP_LO/HI", "RW", "all 1s", "Timer interrupt while mtime >= mtimecmp"),
]
R["av32_intc"] = [
    ("0x004..0x03C", "PRIORITY[1..15]", "RW", "0", "[2:0] priority (0 = disabled)"),
    ("0x080", "PENDING", "RO", "0", "Pending bit per source"),
    ("0x100", "ENABLE", "RW", "0", "Enable bit per source"),
    ("0x200", "THRESHOLD", "RW", "0", "Interrupt only if priority > threshold"),
    ("0x204", "CLAIM / COMPLETE", "RW", "0", "Read: claim highest pending ID (0 = none). Write ID: complete"),
]
R["av32_syscon"] = [
    ("0x00", "CHIP_ID", "RO", "0x41563332", "ASCII 'AV32'"),
    ("0x04", "RESET_CAUSE", "RO", "-", "[0] power-on [1] watchdog [2] software"),
    ("0x08", "SW_RESET", "WO", "-", "Write 0xA5xxxxx1 to reset the system"),
    ("0x0C", "PERIPH_RST", "RW", "0", "[0] UART0 [1] UART1 [2] SPI [3] I2C [4] LEDC [5] TIMG (1 = held in reset)"),
    ("0x10/0x14", "SCRATCH0/1", "RW", "0", "Free for software"),
    ("0x18", "CLK_HZ", "RO", "50000000", "System clock frequency (parameter)"),
    ("0x1C", "SW_STATUS", "RW", "0", "Software status word (testbench pass/fail protocol)"),
]
