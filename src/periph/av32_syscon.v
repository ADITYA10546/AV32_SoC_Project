//@ File banner: the system controller (like the ESP32 "SYSTEM" register block). It provides chip
//@ identification, reset-cause reporting, software reset, per-peripheral reset control, the
//@ system clock frequency and scratch registers.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_syscon.v
// Desc : System controller: chip ID, reset cause, SW reset, peripheral resets, scratch
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ CLK_HZ: the system clock frequency, readable by firmware so drivers can compute baud rates
//@ and timer settings without hard-coding them. CHIP_ID: the ASCII string "AV32".
module av32_syscon #(
    parameter [31:0] CLK_HZ  = 32'd50_000_000,
    parameter [31:0] CHIP_ID = 32'h4156_3332
) (
    input  wire        clk,
    input  wire        rst_n,
//@ APB slave interface.
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
//@ Reset cause from the reset generator (which survives system reset), the software reset
//@ request, and the per-peripheral reset controls.
    input  wire [2:0]  rst_cause,
    output reg         sw_rst,
    output reg  [7:0]  periph_rst
);

//@ Register map: CHIP_ID 0x00, RESET_CAUSE 0x04, SW_RESET 0x08, PERIPH_RST 0x0C, SCRATCH0/1
//@ 0x10/0x14, CLK_HZ 0x18, SW_STATUS 0x1C.
    wire       wr = psel & penable & pwrite;
    wire [2:0] a  = paddr[4:2];

//@ Scratch registers and the software status word. SW_STATUS has no hardware function. Boot
//@ code and tests write progress or pass/fail codes into it, which the simulation testbench and
//@ a debugger can watch.
    reg [31:0] scratch0, scratch1, sw_status;

//@ Register writes. SW_RESET requires the key 0xA5 in bits [31:24] together with bit 0, so a
//@ single stray write cannot reset the chip (the same idea as the watchdog key). The request is
//@ a one-cycle pulse to the reset generator, which then resets everything including this block.
//@ PERIPH_RST bits hold individual peripherals in reset (1 = reset), as with ESP32
//@ SYSTEM_PERIP_RST_EN.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sw_rst     <= 1'b0;
            periph_rst <= 8'd0;
            scratch0   <= 32'd0;
            scratch1   <= 32'd0;
            sw_status  <= 32'd0;
        //@ Normal operation. sw_rst is a one-cycle pulse: it is recomputed every cycle and is high only
        //@ in the cycle after a correctly keyed write. The case statement stores PERIPH_RST, the two
        //@ scratch registers and SW_STATUS. CHIP_ID, RESET_CAUSE and CLK_HZ are read-only, so they
        //@ have no write branch.
        end else begin
            sw_rst <= wr && (a == 3'd2) && (pwdata[31:24] == 8'hA5) && pwdata[0];
            if (wr) begin
                case (a)
                    3'd3: periph_rst <= pwdata[7:0];
                    3'd4: scratch0   <= pwdata;
                    3'd5: scratch1   <= pwdata;
                    3'd7: sw_status  <= pwdata;
                    default: ;
                endcase
            end
        end
    end

//@ Read multiplexer. RESET_CAUSE bits: [0] power-on, [1] watchdog, [2] software.
    always @(*) begin
        case (a)
            3'd0:    prdata = CHIP_ID;
            3'd1:    prdata = {29'd0, rst_cause};
            3'd3:    prdata = {24'd0, periph_rst};
            3'd4:    prdata = scratch0;
            3'd5:    prdata = scratch1;
            3'd6:    prdata = CLK_HZ;
            3'd7:    prdata = sw_status;
            default: prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
