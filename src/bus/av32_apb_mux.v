//@ File banner: the APB decoder/multiplexer. ESP32-class chips give each peripheral its own
//@ 4 KB register window, and this block does the same, routing each APB transfer to the
//@ peripheral that owns its slot.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_apb_mux.v
// Desc : APB slot decoder (4 KB per peripheral) and response multiplexer
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ NS = number of peripheral slots that are actually populated (at most 16).
module av32_apb_mux #(
    parameter NS = 10
) (
//@ From the bridge: address and the shared PSEL. Out to peripherals: one PSEL per slot.
//@ Back from peripherals: flattened read data, ready and error flags. To the bridge: the
//@ selected peripheral's response.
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

//@ Address bits [15:12] select one of sixteen 4 KB slots inside the 64 KB peripheral window.
//@ "hit" is false for unpopulated slots.
    wire [3:0] slot = paddr[15:12];
    wire       hit  = (slot < NS);

//@ One PSEL per peripheral: the bridge's PSEL qualified with a slot-number comparison.
    genvar g;
    generate
        for (g = 0; g < NS; g = g + 1) begin : g_sel
            assign psel_s[g] = psel & (slot == g);
        end
    endgenerate

//@ Response mux. An empty slot reads as zero, completes at once, and raises PSLVERR. The bridge
//@ turns PSLVERR into an AHB ERROR, and the CPU then takes a precise load or store access-fault
//@ exception, so a wild pointer into unused peripheral space is caught instead of ignored.
    assign prdata  = hit ? prdata_s[32*slot +: 32] : 32'h0000_0000;
    assign pready  = hit ? pready_s[slot]          : 1'b1;
    assign pslverr = hit ? pslverr_s[slot]         : 1'b1;

endmodule

`default_nettype wire
