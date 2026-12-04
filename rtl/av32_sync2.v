// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_sync2.v
// Desc : Two-flip-flop synchronizer for asynchronous inputs (pins) entering clk domain
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_sync2 #(
    parameter             WIDTH     = 1,
    parameter [WIDTH-1:0] RESET_VAL = {WIDTH{1'b0}}
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [WIDTH-1:0] d,
    output wire [WIDTH-1:0] q
);

    (* ASYNC_REG = "TRUE" *) reg [WIDTH-1:0] meta;
    (* ASYNC_REG = "TRUE" *) reg [WIDTH-1:0] sync;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            meta <= RESET_VAL;
            sync <= RESET_VAL;
        end else begin
            meta <= d;
            sync <= meta;
        end
    end

    assign q = sync;

endmodule

`default_nettype wire
