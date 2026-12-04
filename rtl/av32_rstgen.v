// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_rstgen.v
// Desc : Reset generator: POR synchronizer, WDT / software system reset, reset cause
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_rstgen #(
    parameter [3:0] STRETCH = 4'd15
) (
    input  wire       clk,
    input  wire       por_n,
    input  wire       wdt_req,
    input  wire       sw_req,
    output wire       por_rst_n,
    output reg        sys_rst_n,
    output reg  [2:0] cause
);

    reg [1:0] por_ff;
    always @(posedge clk or negedge por_n) begin
        if (!por_n) por_ff <= 2'b00;
        else        por_ff <= {por_ff[0], 1'b1};
    end
    assign por_rst_n = por_ff[1];

    reg [3:0] cnt;
    wire      req = wdt_req | sw_req;

    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) begin
            cnt       <= STRETCH;
            sys_rst_n <= 1'b0;
            cause     <= 3'b001;
        end else begin
            if (req) begin
                cnt   <= STRETCH;
                cause <= {sw_req, wdt_req, 1'b0};
            end else if (cnt != 4'd0) begin
                cnt <= cnt - 4'd1;
            end
            sys_rst_n <= (cnt == 4'd0) & ~req;
        end
    end

endmodule

`default_nettype wire
