// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_chip.v
// Desc : Chip top with bidirectional GPIO pads around av32_soc
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_chip #(
    parameter CLK_HZ    = 50000000,
    parameter ROM_FILE  = "av32_rom.hex",
    parameter SRAM_FILE = "",
    parameter NGPIO     = 22
) (
    input  wire             clk,
    input  wire             rst_n,
    inout  wire [NGPIO-1:0] gpio
);

    wire [NGPIO-1:0] pad_out, pad_oe;

    av32_soc #(.CLK_HZ(CLK_HZ), .ROM_FILE(ROM_FILE), .SRAM_FILE(SRAM_FILE), .NGPIO(NGPIO))
    u_soc (
        .clk(clk), .por_n(rst_n), .gpio_in(gpio), .gpio_out(pad_out), .gpio_oe(pad_oe)
    );

    genvar i;
    generate
        for (i = 0; i < NGPIO; i = i + 1) begin : g_pad
            assign gpio[i] = pad_oe[i] ? pad_out[i] : 1'bz;
        end
    endgenerate

endmodule

`default_nettype wire
