// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_syscon.v
// Desc : System controller: chip ID, reset cause, SW reset, peripheral resets, scratch
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_syscon #(
    parameter [31:0] CLK_HZ  = 32'd50_000_000,
    parameter [31:0] CHIP_ID = 32'h4156_3332
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    input  wire [2:0]  rst_cause,
    output reg         sw_rst,
    output reg  [7:0]  periph_rst
);

    wire       wr = psel & penable & pwrite;
    wire [2:0] a  = paddr[4:2];

    reg [31:0] scratch0, scratch1, sw_status;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sw_rst     <= 1'b0;
            periph_rst <= 8'd0;
            scratch0   <= 32'd0;
            scratch1   <= 32'd0;
            sw_status  <= 32'd0;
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
