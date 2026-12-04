// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_alu.v
// Desc : RV32I ALU. op = {instr[30], funct3} (the RISC-V encoding itself)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_alu (
    input  wire [3:0]  op,
    input  wire [31:0] a,
    input  wire [31:0] b,
    output reg  [31:0] y
);

    wire [4:0] shamt = b[4:0];

    always @(*) begin
        case (op)
            4'b0000:          y = a + b;                                  // ADD / ADDI
            4'b1000:          y = a - b;                                  // SUB
            4'b0001, 4'b1001: y = a << shamt;                             // SLL
            4'b0010, 4'b1010: y = {31'd0, $signed(a) < $signed(b)};       // SLT
            4'b0011, 4'b1011: y = {31'd0, a < b};                         // SLTU
            4'b0100, 4'b1100: y = a ^ b;                                  // XOR
            4'b0101:          y = a >> shamt;                             // SRL
            4'b1101:          y = $signed(a) >>> shamt;                   // SRA
            4'b0110, 4'b1110: y = a | b;                                  // OR
            default:          y = a & b;                                  // AND
        endcase
    end

endmodule

`default_nettype wire
