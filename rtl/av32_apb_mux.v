// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_apb_mux.v
// Desc : APB slot decoder (4 KB per peripheral) and response multiplexer
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_apb_mux #(
    parameter NS = 10
) (
    input  wire [31:0]      paddr,
    input  wire             psel,
    output wire [NS-1:0]    psel_s,
    input  wire [32*NS-1:0] prdata_s,
    input  wire [NS-1:0]    pready_s,
    input  wire [NS-1:0]    pslverr_s,
    output wire [31:0]      prdata,
    output wire             pready,
    output wire             pslverr
);

    wire [3:0] slot = paddr[15:12];
    wire       hit  = (slot < NS);

    genvar g;
    generate
        for (g = 0; g < NS; g = g + 1) begin : g_sel
            assign psel_s[g] = psel & (slot == g);
        end
    endgenerate

    assign prdata  = hit ? prdata_s[32*slot +: 32] : 32'h0000_0000;
    assign pready  = hit ? pready_s[slot]          : 1'b1;
    assign pslverr = hit ? pslverr_s[slot]         : 1'b1;

endmodule

`default_nettype wire
