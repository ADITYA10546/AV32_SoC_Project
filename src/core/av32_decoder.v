//@ File banner: the instruction decoder. It is purely combinational and turns a 32-bit RISC-V
//@ instruction into the control signals the pipeline needs. It also detects every illegal
//@ encoding, so that undefined instructions trap instead of doing something random.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_decoder.v
// Desc : RV32IM + Zicsr + Zifencei decoder with full illegal-instruction detection
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_decoder (
//@ Input: the instruction word. Outputs: the sign-extended immediate, register numbers
//@ (rs1, rs2, rd) and the funct3 field. funct3 is passed on unchanged because later stages
//@ reuse it as the branch condition, memory size, multiply/divide operation and CSR operation.
    input  wire [31:0] instr,
    output reg  [31:0] imm,
    output wire [4:0]  rs1,
    output wire [4:0]  rs2,
    output wire [4:0]  rd,
    output wire [2:0]  funct3,
//@ Datapath controls. alu_op: {bit30, funct3}. rs1_used/rs2_used: the instruction really reads
//@ that register, so hazard detection does not stall on fields that are actually immediate
//@ bits. rd_we: writes a register other than x0. a_pc/a_zero: ALU operand A is the PC or zero
//@ instead of rs1. b_imm: ALU operand B is the immediate instead of rs2.
    output reg  [3:0]  alu_op,
    output reg         rs1_used,
    output reg         rs2_used,
    output reg         rd_we,
    output reg         a_pc,
    output reg         a_zero,
    output reg         b_imm,
//@ Instruction-class flags used by the execute, memory and write-back stages.
    output reg         is_jal,
    output reg         is_jalr,
    output reg         is_branch,
    output reg         is_load,
    output reg         is_store,
    output reg         is_md,
    output reg         is_csr,
    output reg         csr_wr,
//@ System instructions and the illegal-instruction flag. ECALL and EBREAK always raise
//@ exceptions. MRET returns from a trap, WFI waits for an interrupt, and FENCE.I flushes
//@ instruction fetch after code has been modified.
    output reg         is_ecall,
    output reg         is_ebreak,
    output reg         is_mret,
    output reg         is_wfi,
    output reg         is_fencei,
    output reg         illegal
);

//@ Fixed-position fields. RISC-V keeps rs1, rs2, rd and funct3 in the same bit positions in
//@ every format, so they can be extracted with no knowledge of the opcode. That is exactly why
//@ the ISA was designed that way: registers can be read in parallel with decoding.
    wire [6:0] opcode = instr[6:0];
    wire [6:0] funct7 = instr[31:25];
    assign rs1    = instr[19:15];
    assign rs2    = instr[24:20];
    assign rd     = instr[11:7];
    assign funct3 = instr[14:12];

//@ The five immediate formats, each sign-extended from instruction bit 31 (RISC-V always keeps
//@ the sign bit there). I-type: loads, ALU-immediate, JALR. S-type: stores (split field).
//@ B-type: branches (bit 0 always 0). U-type: LUI/AUIPC (upper 20 bits). J-type: JAL.
    wire [31:0] imm_i = {{20{instr[31]}}, instr[31:20]};
    wire [31:0] imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
    wire [31:0] imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
    wire [31:0] imm_u = {instr[31:12], 12'd0};
    wire [31:0] imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

//@ Major opcodes from the RISC-V specification, named for readability.
    localparam [6:0] OP_LUI    = 7'b0110111,
                     OP_AUIPC  = 7'b0010111,
                     OP_JAL    = 7'b1101111,
                     OP_JALR   = 7'b1100111,
                     OP_BRANCH = 7'b1100011,
                     OP_LOAD   = 7'b0000011,
                     OP_STORE  = 7'b0100011,
                     OP_IMM    = 7'b0010011,
                     OP_OP     = 7'b0110011,
                     OP_FENCE  = 7'b0001111,
                     OP_SYSTEM = 7'b1110011;

//@ CSR address check. Only the control/status registers this core implements are legal, and
//@ accessing any other CSR number raises an illegal-instruction exception, as the privileged
//@ specification requires. That lets software detect missing features safely.
    reg csr_ok;
    always @(*) begin
        case (instr[31:20])
            12'h300, 12'h301, 12'h304, 12'h305, 12'h310,
            12'h340, 12'h341, 12'h342, 12'h343, 12'h344,
            12'hB00, 12'hB02, 12'hB80, 12'hB82,
            12'hC00, 12'hC01, 12'hC02, 12'hC80, 12'hC81, 12'hC82,
            12'hF11, 12'hF12, 12'hF13, 12'hF14: csr_ok = 1'b1;
            default:                            csr_ok = 1'b0;
        endcase
    end
//@ CSRRW/CSRRWI always write. CSRRS/CSRRC (and their immediate forms) write only when the rs1
//@ field (register or 5-bit immediate) is non-zero, so "csrr" reads have no side effects.
//@ CSR numbers with bits [11:10] = 11 are read-only, and writing them is illegal.
    wire csr_writes = (funct3[1:0] == 2'b01) | (rs1 != 5'd0);
    wire csr_ro     = (instr[31:30] == 2'b11);

//@ Main decode block. The defaults describe a harmless NOP: I-immediate, no register reads or
//@ writes, ALU = ADD with operand B = immediate, and every flag cleared. Each opcode below then
//@ changes only what it needs. This pattern prevents latches and makes the decoder easy to
//@ review.
    always @(*) begin
        imm       = imm_i;
        alu_op    = 4'b0000;
        rs1_used  = 1'b0;
        rs2_used  = 1'b0;
        rd_we     = 1'b0;
        a_pc      = 1'b0;
        a_zero    = 1'b0;
        b_imm     = 1'b1;
        is_jal    = 1'b0;
        is_jalr   = 1'b0;
        is_branch = 1'b0;
        is_load   = 1'b0;
        is_store  = 1'b0;
        is_md     = 1'b0;
        is_csr    = 1'b0;
        csr_wr    = 1'b0;
        is_ecall  = 1'b0;
        is_ebreak = 1'b0;
        is_mret   = 1'b0;
        is_wfi    = 1'b0;
        is_fencei = 1'b0;
        illegal   = 1'b0;

        case (opcode)
//@ LUI: rd = imm_u, computed as 0 + imm. AUIPC: rd = PC + imm_u. Both reuse the ALU adder, so
//@ no extra hardware is needed.
            OP_LUI: begin
                imm = imm_u; a_zero = 1'b1; rd_we = 1'b1;
            end
            OP_AUIPC: begin
                imm = imm_u; a_pc = 1'b1; rd_we = 1'b1;
            end
//@ JAL: the ALU computes the target PC + imm_j, and rd receives the return address PC + 4.
//@ JALR: target = rs1 + imm_i (bit 0 cleared later). Its funct3 must be 000.
            OP_JAL: begin
                imm = imm_j; a_pc = 1'b1; is_jal = 1'b1; rd_we = 1'b1;
            end
            OP_JALR: begin
                is_jalr = 1'b1; rs1_used = 1'b1; rd_we = 1'b1;
                illegal = (funct3 != 3'b000);
            end
//@ Conditional branches: the ALU computes the target PC + imm_b while a separate comparator
//@ checks rs1 against rs2. funct3 010 and 011 are unused encodings and therefore illegal.
            OP_BRANCH: begin
                imm = imm_b; a_pc = 1'b1; is_branch = 1'b1;
                rs1_used = 1'b1; rs2_used = 1'b1;
                illegal = (funct3 == 3'b010) | (funct3 == 3'b011);
            end
//@ Loads: address = rs1 + imm_i. Legal sizes are LB(000), LH(001), LW(010), LBU(100) and
//@ LHU(101), so 011, 110 and 111 are illegal. Stores use the S-type immediate and are legal
//@ only for SB(000), SH(001) and SW(010).
            OP_LOAD: begin
                is_load = 1'b1; rs1_used = 1'b1; rd_we = 1'b1;
                illegal = (funct3 == 3'b011) | (funct3[2:1] == 2'b11);
            end
            OP_STORE: begin
                imm = imm_s; is_store = 1'b1; rs1_used = 1'b1; rs2_used = 1'b1;
                illegal = funct3[2] | (funct3[1:0] == 2'b11);
            end
//@ Register-immediate ALU instructions. The ALU op is funct3 with bit 3 = 0. Shift-immediates
//@ are special: SLLI needs funct7 = 0, and SRLI/SRAI use instr[30] to choose logical or
//@ arithmetic, with all other funct7 bits zero. For non-shifts, instr[30] is just an
//@ immediate bit and must not reach the ALU.
            OP_IMM: begin
                rs1_used = 1'b1; rd_we = 1'b1; alu_op = {1'b0, funct3};
                if (funct3 == 3'b001) begin
                    illegal = (funct7 != 7'd0);
                end else if (funct3 == 3'b101) begin
                    alu_op[3] = instr[30];
                    illegal   = ({funct7[6], funct7[4:0]} != 6'd0);
                end
            end
//@ Register-register instructions. funct7 = 0000001 selects the M extension, whose eight
//@ funct3 values are all legal. Otherwise funct7 must be 0, or 0100000 for SUB and SRA only.
//@ Operand B is rs2 here (b_imm = 0).
            OP_OP: begin
                rs1_used = 1'b1; rs2_used = 1'b1; rd_we = 1'b1; b_imm = 1'b0;
                if (funct7 == 7'b0000001) begin
                    is_md = 1'b1;
                end else begin
                    alu_op  = {instr[30], funct3};
                    illegal = ~((funct7 == 7'd0) ||
                                ((funct7 == 7'b0100000) &&
                                 ((funct3 == 3'b000) || (funct3 == 3'b101))));
                end
            end
//@ FENCE (000) orders memory accesses. This in-order core with single-cycle, in-order buses
//@ already keeps accesses in order, so FENCE executes as a NOP. FENCE.I (001) must
//@ guarantee that newly written code is fetched, so the core flushes and refetches.
            OP_FENCE: begin
                is_fencei = (funct3 == 3'b001);
                illegal   = (funct3 != 3'b000) && (funct3 != 3'b001);
            end
//@ SYSTEM opcode. funct3 = 000 holds the privileged instructions, identified by the full
//@ 12-bit field and requiring rd = rs1 = 0. funct3 = 100 is reserved (illegal). The six other
//@ values are the CSR read-modify-write instructions. For those, rs1 is a register only in
//@ the register forms (funct3[2] = 0). The immediate forms use the rs1 field as a 5-bit
//@ zero-extended constant.
            OP_SYSTEM: begin
                if (funct3 == 3'b000) begin
                    if ((rd != 5'd0) || (rs1 != 5'd0)) begin
                        illegal = 1'b1;
                    end else begin
                        case (instr[31:20])
                            12'h000: is_ecall  = 1'b1;
                            12'h001: is_ebreak = 1'b1;
                            12'h302: is_mret   = 1'b1;
                            12'h105: is_wfi    = 1'b1;
                            default: illegal   = 1'b1;
                        endcase
                    end
                end else if (funct3 == 3'b100) begin
                    illegal = 1'b1;
                end else begin
                    is_csr   = 1'b1;
                    csr_wr   = csr_writes;
                    rd_we    = 1'b1;
                    rs1_used = ~funct3[2];
                    illegal  = ~csr_ok | (csr_ro & csr_writes);
                end
            end
//@ Any other opcode (including floating point or atomics, which AV32 does not implement) is
//@ illegal.
            default: illegal = 1'b1;
        endcase

//@ Bits [1:0] = 11 mark a 32-bit instruction. Other values are 16-bit compressed (C extension)
//@ encodings, which this core does not implement, so they are illegal.
        if (instr[1:0] != 2'b11) illegal = 1'b1;

//@ Safety net: an illegal instruction must have no side effects. Every action flag is cleared,
//@ so the instruction travels down the pipeline only as an exception carrier, raising cause 2
//@ when it reaches write-back.
        if (illegal) begin
            rd_we     = 1'b0;
            rs1_used  = 1'b0;
            rs2_used  = 1'b0;
            is_jal    = 1'b0;
            is_jalr   = 1'b0;
            is_branch = 1'b0;
            is_load   = 1'b0;
            is_store  = 1'b0;
            is_md     = 1'b0;
            is_csr    = 1'b0;
            csr_wr    = 1'b0;
            is_ecall  = 1'b0;
            is_ebreak = 1'b0;
            is_mret   = 1'b0;
            is_wfi    = 1'b0;
            is_fencei = 1'b0;
        end
//@ Writes to x0 are dropped here once, so the hazard, forwarding and write-back logic never
//@ have to compare against register zero again.
        if (rd == 5'd0) rd_we = 1'b0;
    end

endmodule

`default_nettype wire
