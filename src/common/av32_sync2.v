//@ File banner. Every AV32 source file opens with the project name, the file name and a one-line
//@ description, so anyone who opens a file knows at once where it fits in the chip.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_sync2.v
// Desc : Two-flip-flop synchronizer for asynchronous inputs (pins) entering clk domain
// =============================================================================
//@ `timescale fixes the simulation time unit (1 ns) and precision (1 ps). It does not affect
//@ synthesis, but it keeps Icarus, Verilator and Vivado XSim consistent. `default_nettype none
//@ turns any undeclared (mistyped) signal name into a compile error. Without it, Verilog
//@ silently creates a 1-bit wire, which is one of the most common integration bugs.
`timescale 1ns / 1ps
`default_nettype none

//@ Module header. WIDTH lets one instance synchronize a whole bus of independent bits (for
//@ example all 22 GPIO pins). RESET_VAL is the value the outputs show while in reset. Idle-high
//@ lines, such as a UART RX pin, must reset to 1 or the logic would see a false start bit.
module av32_sync2 #(
    parameter             WIDTH     = 1,
    parameter [WIDTH-1:0] RESET_VAL = {WIDTH{1'b0}}
) (
//@ Ports: the destination clock, its active-low asynchronous reset, the asynchronous input d,
//@ and the synchronized output q, which is safe to use in normal synchronous logic.
    input  wire             clk,
    input  wire             rst_n,
    input  wire [WIDTH-1:0] d,
    output wire [WIDTH-1:0] q
);

//@ Two register stages. A pin can change at any moment, so the first flop (meta) can go
//@ metastable when its setup or hold time is violated. Giving it one full clock period to
//@ settle before the second flop samples it makes the chance of failure negligible.
//@ ASYNC_REG tells Vivado to place both flops in the same slice and to treat them as a
//@ synchronizer (no retiming, timing analysis aware). Other tools simply ignore the attribute.
    (* ASYNC_REG = "TRUE" *) reg [WIDTH-1:0] meta;
    (* ASYNC_REG = "TRUE" *) reg [WIDTH-1:0] sync;

//@ The synchronizer shift register. It uses the AV32 reset style: an asynchronous active-low
//@ reset (rst_n in the sensitivity list), so the outputs reach RESET_VAL immediately, even
//@ without a running clock. Out of reset, each clock edge moves d into meta and meta into sync.
//@ Non-blocking assignments (<=) make both flops update together, the way real hardware does.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            meta <= RESET_VAL;
            sync <= RESET_VAL;
        end else begin
            meta <= d;
            sync <= meta;
        end
    end

//@ Only the second stage is visible outside. Logic must never read the first stage, because
//@ it may still be metastable.
    assign q = sync;

//@ endmodule closes the module. Restoring `default_nettype wire leaves the compiler in its
//@ normal state, so third-party files compiled after this one are not affected.
endmodule

`default_nettype wire
