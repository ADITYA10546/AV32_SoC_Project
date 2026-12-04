//@ File banner: the pad ring. This is the outermost level of the chip, where the core's
//@ separate input / output / output-enable signals become real bidirectional (tri-state) pins.
//@ In an ASIC these would be foundry I/O-cell instances. On an FPGA, synthesis infers IOBUFs.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_chip.v
// Desc : Chip top with bidirectional GPIO pads around av32_soc
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ The same parameters as the SoC, passed straight through.
module av32_chip #(
    parameter CLK_HZ    = 50000000,
    parameter ROM_FILE  = "av32_rom.hex",
    parameter SRAM_FILE = "",
    parameter NGPIO     = 22
) (
//@ Physical pins: clock, reset button / power-on reset, and the bidirectional GPIO pins.
    input  wire             clk,
    input  wire             rst_n,
    inout  wire [NGPIO-1:0] gpio
);

//@ Core-side pad signals.
    wire [NGPIO-1:0] pad_out, pad_oe;

//@ The SoC instance. The pad inputs are read directly from the pins. With an output enabled, a
//@ pin reads back its own driven value, which lets software verify its outputs.
    av32_soc #(.CLK_HZ(CLK_HZ), .ROM_FILE(ROM_FILE), .SRAM_FILE(SRAM_FILE), .NGPIO(NGPIO))
    u_soc (
        .clk(clk), .por_n(rst_n), .gpio_in(gpio), .gpio_out(pad_out), .gpio_oe(pad_oe)
    );

//@ Tri-state output buffers, one per pin: drive the output value when enabled, otherwise high
//@ impedance (z), so an external device or pull resistor sets the level.
    genvar i;
    generate
        for (i = 0; i < NGPIO; i = i + 1) begin : g_pad
            assign gpio[i] = pad_oe[i] ? pad_out[i] : 1'bz;
        end
    endgenerate

endmodule

`default_nettype wire
