//@ File banner: the machine-mode CSR (control and status register) file. It holds the trap
//@ machinery of the RISC-V privileged architecture (mstatus, mtvec, mepc, mcause, mtval, mie,
//@ mip), the performance counters, and the interrupt-priority logic.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_csr.v
// Desc : Machine-mode CSRs, trap entry/exit, interrupt pending/enable/priority
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ HART_ID is returned by mhartid (the CPU number in a multi-core chip, 0 here). MIMPID is an
//@ implementation version number that software can read to identify the core revision.
module av32_csr #(
    parameter [31:0] HART_ID = 32'd0,
    parameter [31:0] MIMPID  = 32'h0001_0000
) (
    input  wire        clk,
    input  wire        rst_n,
//@ CSR instruction port, used by the write-back stage. addr: the CSR number. rdata: its current
//@ value (combinational read). wen: commit a write this cycle. op: 01 = write (RW), 10 = set
//@ bits (RS), 11 = clear bits (RC). wsrc: rs1 value or zero-extended immediate.
    input  wire [11:0] addr,
    output reg  [31:0] rdata,
    input  wire        wen,
    input  wire [1:0]  op,
    input  wire [31:0] wsrc,
//@ Trap entry. trap: take a trap this cycle. trap_irq: interrupt (1) or exception (0). cause:
//@ the cause code. trap_pc: value for mepc. trap_tval: value for mtval (bad address or
//@ instruction). exc_vector/irq_vector: where the PC jumps for an exception or for the
//@ currently winning interrupt.
    input  wire        trap,
    input  wire        trap_irq,
    input  wire [3:0]  trap_cause,
    input  wire [31:0] trap_pc,
    input  wire [31:0] trap_tval,
    output wire [31:0] exc_vector,
    output wire [31:0] irq_vector,
//@ Trap return (MRET) and its target (mepc). retire pulses once per completed instruction
//@ to count minstret.
    input  wire        mret,
    output wire [31:0] mepc_o,
    input  wire        retire,
//@ Interrupt lines: the PLIC-style external interrupt, the machine timer (mtime >= mtimecmp) and
//@ the software interrupt, plus the 64-bit mtime value that the read-only "time" CSR shows.
    input  wire        irq_ext,
    input  wire        irq_timer,
    input  wire        irq_sw,
    input  wire [63:0] mtime,
//@ Interrupt status for the pipeline. irq_any: some interrupt is pending AND individually
//@ enabled (this wakes WFI even when interrupts are globally off). irq_req: the same, gated by
//@ the global enable mstatus.MIE (a trap must be taken). irq_code: the highest-priority cause.
    output wire        irq_any,
    output wire        irq_req,
    output wire [3:0]  irq_code
);

//@ Architectural state. mstatus keeps only MIE (global interrupt enable) and MPIE (MIE saved at
//@ trap entry). MPP is fixed at 11 because only machine mode exists. mie keeps three enable
//@ bits. mtvec: trap base address plus mode bit (0 = direct, 1 = vectored). mscratch: scratch
//@ word for trap handlers. mepc[31:2]: the low bits are always 0 (32-bit instructions only).
//@ mcause: interrupt flag plus 4-bit code. mtval. 64-bit mcycle and minstret counters.
    reg        st_mie, st_mpie;
    reg        ie_mei, ie_mti, ie_msi;
    reg [31:2] tvec_base;
    reg        tvec_mode;
    reg [31:0] scratch;
    reg [31:2] epc;
    reg        cause_int;
    reg [3:0]  cause_code;
    reg [31:0] tval;
    reg [63:0] cycle, instret;

//@ Packing state bits into the official register layouts. mstatus: MIE = bit 3, MPIE = bit 7,
//@ MPP = bits 12:11. mie/mip: software = bit 3, timer = bit 7, external = bit 11. mip is
//@ read-only here: it simply shows the live interrupt lines.
    wire [31:0] mstatus = {19'd0, 2'b11, 3'd0, st_mpie, 3'd0, st_mie, 3'd0};
    wire [31:0] mie_r   = {20'd0, ie_mei, 3'd0, ie_mti, 3'd0, ie_msi, 3'd0};
    wire [31:0] mip_r   = {20'd0, irq_ext, 3'd0, irq_timer, 3'd0, irq_sw, 3'd0};

//@ CSR read multiplexer. misa = 0x40001100 advertises RV32 (MXL = 1) with the I and M
//@ extensions. The user-level cycle/instret/time CSRs (0xC00 range) are read-only shadows of
//@ the machine counters and mtime. Implemented CSRs not listed here (mstatush, mvendorid,
//@ marchid) read as zero, which the specification allows. The decoder has already made
//@ unimplemented CSR numbers illegal.
    always @(*) begin
        case (addr)
            12'h300:          rdata = mstatus;
            12'h301:          rdata = 32'h4000_1100;
            12'h304:          rdata = mie_r;
            12'h305:          rdata = {tvec_base, 1'b0, tvec_mode};
            12'h340:          rdata = scratch;
            12'h341:          rdata = {epc, 2'b00};
            12'h342:          rdata = {cause_int, 27'd0, cause_code};
            12'h343:          rdata = tval;
            12'h344:          rdata = mip_r;
            12'hB00, 12'hC00: rdata = cycle[31:0];
            12'hB80, 12'hC80: rdata = cycle[63:32];
            12'hB02, 12'hC02: rdata = instret[31:0];
            12'hB82, 12'hC82: rdata = instret[63:32];
            12'hC01:          rdata = mtime[31:0];
            12'hC81:          rdata = mtime[63:32];
            12'hF13:          rdata = MIMPID;
            12'hF14:          rdata = HART_ID;
            default:          rdata = 32'd0;
        endcase
    end

//@ Read-modify-write value for the CSR instructions: write (RW), set bits (RS) or clear bits
//@ (RC). Computing it here from rdata gives exactly the atomic swap semantics the
//@ specification defines.
    wire [31:0] wval = (op == 2'b01) ? wsrc :
                       (op == 2'b10) ? (rdata | wsrc) : (rdata & ~wsrc);

//@ State update, part 1: reset. Everything clears. In particular MIE = 0 (interrupts off at
//@ boot), mtvec = 0 and the counters start at 0, which is the defined machine-mode reset state.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st_mie     <= 1'b0;
            st_mpie    <= 1'b0;
            ie_mei     <= 1'b0;
            ie_mti     <= 1'b0;
            ie_msi     <= 1'b0;
            tvec_base  <= 30'd0;
            tvec_mode  <= 1'b0;
            scratch    <= 32'd0;
            epc        <= 30'd0;
            cause_int  <= 1'b0;
            cause_code <= 4'd0;
            tval       <= 32'd0;
            cycle      <= 64'd0;
            instret    <= 64'd0;
//@ Part 2: performance counters. mcycle counts every clock and minstret every retired
//@ instruction. A CSR write later in this block overrides the increment for that cycle.
        end else begin
            cycle <= cycle + 64'd1;
            if (retire) instret <= instret + 64'd1;

//@ Part 3: trap entry (highest priority). Save the PC, cause and tval, copy MIE into MPIE and
//@ clear MIE, so the handler starts with interrupts off. This is the hardware half of a context
//@ switch.
            if (trap) begin
                epc        <= trap_pc[31:2];
                cause_int  <= trap_irq;
                cause_code <= trap_cause;
                tval       <= trap_tval;
                st_mpie    <= st_mie;
                st_mie     <= 1'b0;
//@ Part 4: MRET restores the interrupt-enable state from before the trap: MIE <- MPIE,
//@ MPIE <- 1.
            end else if (mret) begin
                st_mie  <= st_mpie;
                st_mpie <= 1'b1;
//@ Part 5: CSR instruction write. Only the legal (WARL) bits of each register are stored, so
//@ read-only fields such as MPP or the mip bits silently keep their fixed values. mepc and
//@ mtvec drop their low bits to stay 4-byte aligned. In vectored mode the mtvec base is also
//@ forced to a 64-byte boundary, which the privileged specification permits (see below). Writes to misa, mip and mstatush land on
//@ "default" and are ignored, which the specification allows.
            end else if (wen) begin
                case (addr)
                    12'h300: begin st_mie <= wval[3]; st_mpie <= wval[7]; end
                    12'h304: begin ie_mei <= wval[11]; ie_mti <= wval[7]; ie_msi <= wval[3]; end
                    12'h305: begin
                        tvec_base <= {wval[31:6], (wval[0] ? 4'd0 : wval[5:2])};
                        tvec_mode <= wval[0];
                    end
                    12'h340: scratch <= wval;
                    12'h341: epc <= wval[31:2];
                    12'h342: begin cause_int <= wval[31]; cause_code <= wval[3:0]; end
                    12'h343: tval <= wval;
                    12'hB00: cycle[31:0]    <= wval;
                    12'hB80: cycle[63:32]   <= wval;
                    12'hB02: instret[31:0]  <= wval;
                    12'hB82: instret[63:32] <= wval;
                    default: ;
                endcase
            end
        end
    end

//@ Trap vectors. Exceptions, and every trap in direct mode, go to BASE. In vectored mode
//@ (mtvec.MODE = 1), interrupts jump to BASE + 4 x cause, so each interrupt source gets its own
//@ entry, like the ESP32's per-interrupt vectors. Because a vectored BASE is 64-byte aligned
//@ (cause <= 15 means offset <= 60), the "addition" is simply a concatenation: no adder, and
//@ therefore no carry chain on the interrupt-redirect timing path. irq_vector is computed for the
//@ currently winning interrupt (irq_code) before any decision is made, so the pipeline only
//@ has to select it. mepc_o feeds the MRET jump.
    assign exc_vector = {tvec_base, 2'b00};
    assign irq_vector = tvec_mode ? {tvec_base[31:6], irq_code, 2'b00} : {tvec_base, 2'b00};
    assign mepc_o     = {epc, 2'b00};

//@ Interrupt arbitration. A source counts only when its mie enable bit is set. The fixed
//@ priority from the privileged specification is external (11) > software (3) > timer (7).
    wire p_mei = irq_ext   & ie_mei;
    wire p_msi = irq_sw    & ie_msi;
    wire p_mti = irq_timer & ie_mti;
    assign irq_any  = p_mei | p_msi | p_mti;
    assign irq_req  = st_mie & irq_any;
    assign irq_code = p_mei ? 4'd11 : (p_msi ? 4'd3 : 4'd7);

endmodule

`default_nettype wire
