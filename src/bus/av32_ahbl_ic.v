//@ File banner: the AHB-Lite interconnect. AHB-Lite (ARM AMBA 3) is the industry-standard
//@ high-speed on-chip bus, used for example by Cortex-M microcontrollers. AV32 has two such
//@ buses, one for instruction fetch and one for data. Each uses one instance of this module
//@ to connect its single master (the CPU port) to several slaves.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_ahbl_ic.v
// Desc : AHB-Lite single-master interconnect: address decoder, response mux,
//        built-in default slave (ERROR response for unmapped addresses)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ NS is the number of slaves. BASE and MASK are "flattened" arrays (NS x 32 bits packed into
//@ one vector, because Verilog-2001 cannot pass arrays as parameters). Slave i is selected when
//@ (HADDR & MASK[i]) == BASE[i]. Example: MASK = FFFF_0000 decodes a 64 KB window.
module av32_ahbl_ic #(
    parameter             NS   = 2,
    parameter [32*NS-1:0] BASE = {32'h1000_0000, 32'h0000_0000},
    parameter [32*NS-1:0] MASK = {32'hFFFF_0000, 32'hFFFF_C000}
) (
//@ Clock and reset for the small amount of state (which slave owns the data phase).
    input  wire             clk,
    input  wire             rst_n,
//@ Master side. HADDR and HTRANS come from the CPU port. The interconnect returns the
//@ multiplexed HREADY, HRESP and HRDATA of whichever slave owns the current data phase.
//@ HREADY also goes back to every slave, because AHB slaves must see when the bus advances.
    input  wire [31:0]      haddr,
    input  wire [1:0]       htrans,
    output wire             hready,
    output wire             hresp,
    output reg  [31:0]      hrdata,
//@ Slave side: one HSEL per slave, plus the flattened response buses coming back from slaves.
    output wire [NS-1:0]    hsel,
    input  wire [32*NS-1:0] s_hrdata,
    input  wire [NS-1:0]    s_hreadyout,
    input  wire [NS-1:0]    s_hresp
);

//@ Address decoder. A generate loop makes one comparator per slave. HSEL is pure address decode.
//@ Following the AHB specification, the slave itself qualifies it with HTRANS (whether there is
//@ really a transfer). "hit" is high when some slave owns the address.
    genvar g;
    generate
        for (g = 0; g < NS; g = g + 1) begin : g_dec
            assign hsel[g] = ((haddr & MASK[32*g +: 32]) == BASE[32*g +: 32]);
        end
    endgenerate
    wire hit = |hsel;

//@ AHB is pipelined: the address phase of one transfer overlaps the data phase of the previous
//@ one. So the interconnect must remember which slave was addressed and use that to pick the
//@ response one cycle later. dp_sel holds that one-hot choice. dp_def marks a data phase that
//@ belongs to the built-in default slave (unmapped address). def2 marks the second cycle of the
//@ default slave's two-cycle ERROR response.
    reg [NS-1:0] dp_sel;
    reg          dp_def;
    reg          def2;

//@ The data-phase owner is updated only when HREADY is high, because that is the only moment an
//@ address phase is accepted. IDLE transfers (HTRANS[1] = 0) select nobody, so a garbage
//@ address on an idle bus can never cause a false response. The default-slave sequence runs one
//@ cycle with HREADY low and HRESP high, then one cycle with both high. AHB requires two cycles
//@ so that the master has time to cancel the transfer it already pipelined behind the error.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dp_sel <= {NS{1'b0}};
            dp_def <= 1'b0;
            def2   <= 1'b0;
        end else begin
            if (hready) begin
                dp_sel <= htrans[1] ? hsel : {NS{1'b0}};
                dp_def <= htrans[1] & ~hit;
            end
            def2 <= dp_def & ~def2;
        end
    end

//@ Read-data multiplexer in AND-OR form: start from zero and OR in the data of the selected
//@ slave. With a one-hot select this equals a normal mux, and synthesizes into a shallow,
//@ fast tree (preferred over a priority if-else chain).
    integer j;
    always @(*) begin
        hrdata = 32'h0000_0000;
        for (j = 0; j < NS; j = j + 1)
            if (dp_sel[j]) hrdata = hrdata | s_hrdata[32*j +: 32];
    end

//@ Ready/response multiplexing. During a default-slave data phase, HREADY = def2 (low, then
//@ high) and HRESP = 1 (ERROR). When no slave owns the data phase (IDLE), the bus is ready
//@ with OKAY. Otherwise the selected slave's HREADYOUT and HRESP are forwarded.
    assign hready = dp_def ? def2 : ((dp_sel == {NS{1'b0}}) ? 1'b1 : |(dp_sel & s_hreadyout));
    assign hresp  = dp_def | (|(dp_sel & s_hresp));

endmodule

`default_nettype wire
