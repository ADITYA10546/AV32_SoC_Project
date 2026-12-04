//@ File banner: the integer ALU (arithmetic logic unit). It executes the ten RV32I
//@ arithmetic, logic, shift and compare operations, and also computes addresses and branch
//@ targets (PC + offset) for the rest of the pipeline.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_alu.v
// Desc : RV32I ALU. op = {instr[30], funct3} (the RISC-V encoding itself)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ The 4-bit operation code is the instruction's own funct3 field with bit 30 above it. Bit 30
//@ is the only bit that separates ADD from SUB and SRL from SRA. Reusing the ISA encoding
//@ directly means the decoder needs no translation table, which is a common industrial trick.
module av32_alu (
    input  wire [3:0]  op,
    input  wire [31:0] a,
    input  wire [31:0] b,
    output reg  [31:0] y
);

//@ Shift amount: RV32 shifts use only the low 5 bits of the second operand (0 to 31 places).
    wire [4:0] shamt = b[4:0];

//@ One case statement selects the operation, and the default branch makes the block fully
//@ combinational (no latch). Bit 3 matters only for ADD/SUB (0000/1000) and SRL/SRA
//@ (0101/1101). For the others both values of bit 3 are listed, so the decoder never has to
//@ clear it. SLT/SLTU produce 1 or 0. $signed() makes the comparison and the arithmetic
//@ right shift (>>>) treat the operands as two's-complement numbers.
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
