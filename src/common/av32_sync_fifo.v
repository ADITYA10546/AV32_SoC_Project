//@ File banner: this is the generic FIFO (first-in first-out queue). The UARTs and the SPI
//@ controller use it to buffer bytes between the CPU and the serial shift registers.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_sync_fifo.v
// Desc : Synchronous first-word-fall-through FIFO, power-of-two depth
// =============================================================================
//@ Simulation time unit/precision and strict net declaration, as in every AV32 file.
`timescale 1ns / 1ps
`default_nettype none

//@ WIDTH is the size of each entry in bits and DEPTH is the number of entries (a power of two).
//@ AW, the address width, is computed with $clog2 so it always matches DEPTH; DEPTH = 16 gives
//@ AW = 4. It is a localparam because nobody should override it.
module av32_sync_fifo #(
    parameter WIDTH = 8,
    parameter DEPTH = 16
) (
//@ Clock, asynchronous reset, and clr, a synchronous flush that software uses to empty the
//@ FIFO (for example ESP32-style "TX FIFO reset" bits).
    input  wire                     clk,
    input  wire                     rst_n,
    input  wire                     clr,
//@ Write side: push stores wdata at the tail. Read side: pop removes the head entry.
//@ "First-word-fall-through" means rdata always shows the head entry, with no read latency.
    input  wire                     push,
    input  wire [WIDTH-1:0]         wdata,
    input  wire                     pop,
    output wire [WIDTH-1:0]         rdata,
//@ Status outputs: empty, full, and the current occupancy (count). count needs one bit more
//@ than the address (AW+1) because it must be able to show DEPTH itself (16 needs 5 bits).
    output wire                     empty,
    output wire                     full,
    output wire [$clog2(DEPTH):0]   count
);

//@ AW = log2(DEPTH) is the index width of the storage array (4 bits for 16 entries). Declaring
//@ it as a localparam keeps the many pointer slices below short and impossible to mismatch.
    localparam AW = $clog2(DEPTH);

//@ Storage array plus write and read pointers. Each pointer has one extra MSB (wrap bit). When
//@ the pointers are equal including the wrap bit, the FIFO is empty. When only the wrap bits
//@ differ, the FIFO is full. This classic trick needs no separate counter register.
    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [AW:0]      wptr;
    reg [AW:0]      rptr;

//@ Guarded operations: a push into a full FIFO or a pop from an empty one is ignored. This keeps
//@ the pointers consistent even if a block above makes a mistake (defensive design). The
//@ peripheral that owns the FIFO separately reports overflow to software.
    wire do_push = push & ~full;
    wire do_pop  = pop & ~empty;

//@ Status decoding from the pointers. The pointer difference (modulo 2^(AW+1)) is the
//@ occupancy. Empty: pointers identical. Full: same index bits but opposite wrap bits.
    assign count = wptr - rptr;
    assign empty = (wptr == rptr);
    assign full  = (wptr[AW] != rptr[AW]) && (wptr[AW-1:0] == rptr[AW-1:0]);
//@ Asynchronous read of the head entry. It maps to fast distributed (LUT) RAM on FPGAs or to
//@ a small register file in an ASIC. This combinational read is what makes the FIFO "fall through".
    assign rdata = mem[rptr[AW-1:0]];

//@ The data array is written on the clock edge. It deliberately has no reset: clearing
//@ storage would cost area and is pointless, because the pointers already mark it empty.
//@ Leaving the reset off is also what lets FPGA tools map it into LUT-RAM.
    always @(posedge clk) begin
        if (do_push) mem[wptr[AW-1:0]] <= wdata;
    end

//@ Pointer registers: reset to zero (empty), cleared together by clr, otherwise each advances
//@ by one when its operation happens. A push and a pop can happen in the same cycle, which
//@ keeps the count unchanged.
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

//@ End of module; restore the default net type for any file compiled afterwards.
endmodule

`default_nettype wire
