// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_ahb2apb.v
// Desc : AHB-Lite slave to APB3 master bridge (one APB transfer per AHB transfer)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_ahb2apb (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        hsel,
    input  wire [31:0] haddr,
    input  wire [1:0]  htrans,
    input  wire        hwrite,
    input  wire [31:0] hwdata,
    input  wire        hready,
    output reg         hreadyout,
    output reg         hresp,
    output wire [31:0] hrdata,
    output reg  [31:0] paddr,
    output reg         pwrite,
    output wire [31:0] pwdata,
    output wire        psel,
    output wire        penable,
    input  wire [31:0] prdata,
    input  wire        pready,
    input  wire        pslverr
);

    localparam [1:0] S_IDLE   = 2'd0,
                     S_SETUP  = 2'd1,
                     S_ACCESS = 2'd2,
                     S_ERR    = 2'd3;

    reg  [1:0] state;
    reg  [1:0] nstate;
    wire       go = hsel & htrans[1] & hready;

    always @(*) begin
        nstate    = state;
        hreadyout = 1'b1;
        hresp     = 1'b0;
        case (state)
            S_IDLE: begin
                if (go) nstate = S_SETUP;
            end
            S_SETUP: begin
                hreadyout = 1'b0;
                nstate    = S_ACCESS;
            end
            S_ACCESS: begin
                hreadyout = pready & ~pslverr;
                hresp     = pready & pslverr;
                if (pready) nstate = pslverr ? S_ERR : (go ? S_SETUP : S_IDLE);
            end
            default: begin
                hresp  = 1'b1;
                nstate = go ? S_SETUP : S_IDLE;
            end
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state  <= S_IDLE;
            paddr  <= 32'h0000_0000;
            pwrite <= 1'b0;
        end else begin
            state <= nstate;
            if (go) begin
                paddr  <= haddr;
                pwrite <= hwrite;
            end
        end
    end

    assign psel    = (state == S_SETUP) | (state == S_ACCESS);
    assign penable = (state == S_ACCESS);
    assign pwdata  = hwdata;
    assign hrdata  = prdata;

endmodule

`default_nettype wire
