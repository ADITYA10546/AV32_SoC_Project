//@ File banner: the integer register file of the RISC-V core, holding the 32 general-purpose
//@ registers x0-x31 that every instruction reads and writes.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_regfile.v
// Desc : RV32 integer register file, 2 read ports + 1 write port, x0 hard-wired to 0
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_regfile (
//@ Ports. Two read addresses (rs1, rs2) give two operands in the same cycle, because most
//@ RISC-V instructions need two source registers. One write port is driven by the write-back
//@ stage: enable, destination register and value.
    input  wire        clk,
    input  wire [4:0]  ra1,
    input  wire [4:0]  ra2,
    output wire [31:0] rd1,
    output wire [31:0] rd2,
    input  wire        we,
    input  wire [4:0]  wa,
    input  wire [31:0] wd
);

//@ Storage for x1..x31 only. x0 is architecturally always zero, so no flops are spent on it.
//@ There is no reset: the RISC-V specification leaves registers undefined after reset and the
//@ start-up code initializes them. Without a reset the array can map to dense LUT-RAM or a
//@ register-file macro.
    reg [31:0] r [1:31];

//@ Synchronous write at the clock edge. Writes to x0 are discarded, which keeps x0 at zero.
    always @(posedge clk) begin
        if (we && (wa != 5'd0)) r[wa] <= wd;
    end

//@ Asynchronous (combinational) reads with write-through bypass. Register x0 reads as zero.
//@ If the register being read is written in this same cycle, the new value (wd) is returned
//@ instead of the stored one. This closes the hazard where an instruction in decode reads a
//@ register that the instruction in write-back is updating at the same clock edge.
    assign rd1 = (ra1 == 5'd0) ? 32'd0 : ((we && (wa == ra1)) ? wd : r[ra1]);
    assign rd2 = (ra2 == 5'd0) ? 32'd0 : ((we && (wa == ra2)) ? wd : r[ra2]);

endmodule

`default_nettype wire
