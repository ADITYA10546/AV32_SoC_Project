// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_ahbl_ic.v
// Desc : AHB-Lite single-master interconnect: address decoder, response mux,
//        built-in default slave (ERROR response for unmapped addresses)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_ahbl_ic #(
    parameter             NS   = 2,
    parameter [32*NS-1:0] BASE = {32'h1000_0000, 32'h0000_0000},
    parameter [32*NS-1:0] MASK = {32'hFFFF_0000, 32'hFFFF_C000}
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [31:0]      haddr,
    input  wire [1:0]       htrans,
    output wire             hready,
    output wire             hresp,
    output reg  [31:0]      hrdata,
    output wire [NS-1:0]    hsel,
    input  wire [32*NS-1:0] s_hrdata,
    input  wire [NS-1:0]    s_hreadyout,
    input  wire [NS-1:0]    s_hresp
);

    genvar g;
    generate
        for (g = 0; g < NS; g = g + 1) begin : g_dec
            assign hsel[g] = ((haddr & MASK[32*g +: 32]) == BASE[32*g +: 32]);
        end
    endgenerate
    wire hit = |hsel;

    reg [NS-1:0] dp_sel;
    reg          dp_def;
    reg          def2;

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

    integer j;
    always @(*) begin
        hrdata = 32'h0000_0000;
        for (j = 0; j < NS; j = j + 1)
            if (dp_sel[j]) hrdata = hrdata | s_hrdata[32*j +: 32];
    end

    assign hready = dp_def ? def2 : ((dp_sel == {NS{1'b0}}) ? 1'b1 : |(dp_sel & s_hreadyout));
    assign hresp  = dp_def | (|(dp_sel & s_hresp));

endmodule

`default_nettype wire
