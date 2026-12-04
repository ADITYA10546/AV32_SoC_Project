// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_decoder.v
// Desc : RV32IM + Zicsr + Zifencei decoder with full illegal-instruction detection
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_decoder (
    input  wire [31:0] instr,
    output reg  [31:0] imm,
    output wire [4:0]  rs1,
    output wire [4:0]  rs2,
    output wire [4:0]  rd,
    output wire [2:0]  funct3,
    output reg  [3:0]  alu_op,
    output reg         rs1_used,
    output reg         rs2_used,
    output reg         rd_we,
    output reg         a_pc,
    output reg         a_zero,
    output reg         b_imm,
    output reg         is_jal,
    output reg         is_jalr,
    output reg         is_branch,
    output reg         is_load,
    output reg         is_store,
    output reg         is_md,
    output reg         is_csr,
    output reg         csr_wr,
    output reg         is_ecall,
    output reg         is_ebreak,
    output reg         is_mret,
    output reg         is_wfi,
    output reg         is_fencei,
    output reg         illegal
);

    wire [6:0] opcode = instr[6:0];
    wire [6:0] funct7 = instr[31:25];
    assign rs1    = instr[19:15];
    assign rs2    = instr[24:20];
    assign rd     = instr[11:7];
    assign funct3 = instr[14:12];

    wire [31:0] imm_i = {{20{instr[31]}}, instr[31:20]};
    wire [31:0] imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
    wire [31:0] imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
    wire [31:0] imm_u = {instr[31:12], 12'd0};
    wire [31:0] imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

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
    wire csr_writes = (funct3[1:0] == 2'b01) | (rs1 != 5'd0);
    wire csr_ro     = (instr[31:30] == 2'b11);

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
            OP_LUI: begin
                imm = imm_u; a_zero = 1'b1; rd_we = 1'b1;
            end
            OP_AUIPC: begin
                imm = imm_u; a_pc = 1'b1; rd_we = 1'b1;
            end
            OP_JAL: begin
                imm = imm_j; a_pc = 1'b1; is_jal = 1'b1; rd_we = 1'b1;
            end
            OP_JALR: begin
                is_jalr = 1'b1; rs1_used = 1'b1; rd_we = 1'b1;
                illegal = (funct3 != 3'b000);
            end
            OP_BRANCH: begin
                imm = imm_b; a_pc = 1'b1; is_branch = 1'b1;
                rs1_used = 1'b1; rs2_used = 1'b1;
                illegal = (funct3 == 3'b010) | (funct3 == 3'b011);
            end
            OP_LOAD: begin
                is_load = 1'b1; rs1_used = 1'b1; rd_we = 1'b1;
                illegal = (funct3 == 3'b011) | (funct3[2:1] == 2'b11);
            end
            OP_STORE: begin
                imm = imm_s; is_store = 1'b1; rs1_used = 1'b1; rs2_used = 1'b1;
                illegal = funct3[2] | (funct3[1:0] == 2'b11);
            end
            OP_IMM: begin
                rs1_used = 1'b1; rd_we = 1'b1; alu_op = {1'b0, funct3};
                if (funct3 == 3'b001) begin
                    illegal = (funct7 != 7'd0);
                end else if (funct3 == 3'b101) begin
                    alu_op[3] = instr[30];
                    illegal   = ({funct7[6], funct7[4:0]} != 6'd0);
                end
            end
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
            OP_FENCE: begin
                is_fencei = (funct3 == 3'b001);
                illegal   = (funct3 != 3'b000) && (funct3 != 3'b001);
            end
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
            default: illegal = 1'b1;
        endcase

        if (instr[1:0] != 2'b11) illegal = 1'b1;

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
        if (rd == 5'd0) rd_we = 1'b0;
    end

endmodule

`default_nettype wire
