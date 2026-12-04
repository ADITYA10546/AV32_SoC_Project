// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_sync_fifo.v
// Desc : Synchronous first-word-fall-through FIFO, power-of-two depth
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_sync_fifo #(
    parameter WIDTH = 8,
    parameter DEPTH = 16
) (
    input  wire                     clk,
    input  wire                     rst_n,
    input  wire                     clr,
    input  wire                     push,
    input  wire [WIDTH-1:0]         wdata,
    input  wire                     pop,
    output wire [WIDTH-1:0]         rdata,
    output wire                     empty,
    output wire                     full,
    output wire [$clog2(DEPTH):0]   count
);

    localparam AW = $clog2(DEPTH);

    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [AW:0]      wptr;
    reg [AW:0]      rptr;

    wire do_push = push & ~full;
    wire do_pop  = pop & ~empty;

    assign count = wptr - rptr;
    assign empty = (wptr == rptr);
    assign full  = (wptr[AW] != rptr[AW]) && (wptr[AW-1:0] == rptr[AW-1:0]);
    assign rdata = mem[rptr[AW-1:0]];

    always @(posedge clk) begin
        if (do_push) mem[wptr[AW-1:0]] <= wdata;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr <= {(AW+1){1'b0}};
            rptr <= {(AW+1){1'b0}};
        end else if (clr) begin
            wptr <= {(AW+1){1'b0}};
            rptr <= {(AW+1){1'b0}};
        end else begin
            if (do_push) wptr <= wptr + 1'b1;
            if (do_pop)  rptr <= rptr + 1'b1;
        end
    end

endmodule

`default_nettype wire
