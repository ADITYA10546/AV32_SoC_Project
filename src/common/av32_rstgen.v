//@ File banner: the reset generator. Like the reset/power-management block of an ESP32, it
//@ turns the external power-on reset pin plus internal reset requests (watchdog, software)
//@ into clean reset signals for the rest of the chip, and remembers why the last reset happened.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_rstgen.v
// Desc : Reset generator: POR synchronizer, WDT / software system reset, reset cause
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ STRETCH is the number of clock cycles the system reset stays asserted after a watchdog or
//@ software request. A stretched reset guarantees every flop sees reset for several clocks,
//@ even ones whose reset network is slow (long reset tree in an ASIC).
module av32_rstgen #(
    parameter [3:0] STRETCH = 4'd15
) (
//@ Inputs: clk, the raw active-low power-on reset pin (por_n), and one-cycle request pulses
//@ from the watchdog (wdt_req) and from the SYSCON software-reset register (sw_req).
    input  wire       clk,
    input  wire       por_n,
    input  wire       wdt_req,
    input  wire       sw_req,
//@ Outputs: por_rst_n resets only the "always-on" logic (this block). sys_rst_n resets the
//@ whole SoC. cause is a one-hot record of the last reset: bit0 = power-on, bit1 = watchdog,
//@ bit2 = software. Firmware reads it after boot, much like esp_reset_reason() on an ESP32.
    output wire       por_rst_n,
    output reg        sys_rst_n,
    output reg  [2:0] cause
);

//@ Reset synchronizer: "asynchronous assert, synchronous de-assert". When por_n goes low both
//@ flops clear at once (no clock needed). When por_n is released, a 1 must ripple through two
//@ flops, so the reset release is aligned to a clock edge. An unsynchronized release could
//@ violate recovery/removal timing and start different flops on different cycles.
    reg [1:0] por_ff;
    always @(posedge clk or negedge por_n) begin
        if (!por_n) por_ff <= 2'b00;
        else        por_ff <= {por_ff[0], 1'b1};
    end
    assign por_rst_n = por_ff[1];

//@ cnt counts down the remaining reset cycles. req combines both internal reset sources.
    reg [3:0] cnt;
    wire      req = wdt_req | sw_req;

//@ System reset sequencer. It is reset only by the synchronized power-on reset, so it survives
//@ the system resets it creates. Power-on branch (these lines): load the stretch counter, hold
//@ sys_rst_n low and record cause = power-on. Because sys_rst_n is a registered output, it is
//@ glitch-free and changes only on clock edges, which makes it a safe asynchronous reset for
//@ every other flop in the chip.
    always @(posedge clk or negedge por_rst_n) begin
        if (!por_rst_n) begin
            cnt       <= STRETCH;
            sys_rst_n <= 1'b0;
            cause     <= 3'b001;
        //@ Normal operation. A request reloads the stretch counter and records its source (one-hot
        //@ {sw, wdt, 0}). Otherwise the counter runs down to zero. sys_rst_n is registered high only
        //@ once the counter has reached zero and no new request is arriving, so the reset is released
        //@ cleanly on a clock edge.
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
