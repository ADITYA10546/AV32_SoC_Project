// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_regfile.v
// Desc : RV32 integer register file, 2 read ports + 1 write port, x0 hard-wired to 0
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_regfile (
    input  wire        clk,
    input  wire [4:0]  ra1,
    input  wire [4:0]  ra2,
    output wire [31:0] rd1,
    output wire [31:0] rd2,
    input  wire        we,
    input  wire [4:0]  wa,
    input  wire [31:0] wd
);

    reg [31:0] r [1:31];

    always @(posedge clk) begin
        if (we && (wa != 5'd0)) r[wa] <= wd;
    end

    assign rd1 = (ra1 == 5'd0) ? 32'd0 : ((we && (wa == ra1)) ? wd : r[ra1]);
    assign rd2 = (ra2 == 5'd0) ? 32'd0 : ((we && (wa == ra2)) ? wd : r[ra2]);

endmodule

`default_nettype wire
