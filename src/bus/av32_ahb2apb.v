//@ File banner: the AHB-Lite to APB bridge. APB (AMBA Advanced Peripheral Bus) is the simple,
//@ low-power bus used for register-style peripherals such as UART, SPI, I2C and timers. The
//@ bridge makes the whole peripheral region appear as one slave on the fast AHB data bus.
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
//@ AHB-Lite slave side. These inputs come from the data-bus master through the interconnect.
//@ hreadyout, hresp and hrdata go back through the interconnect's response multiplexer.
    input  wire        hsel,
    input  wire [31:0] haddr,
    input  wire [1:0]  htrans,
    input  wire        hwrite,
    input  wire [31:0] hwdata,
    input  wire        hready,
    output reg         hreadyout,
    output reg         hresp,
    output wire [31:0] hrdata,
//@ APB3 master side. PSEL selects the peripheral region, PENABLE marks the second (ACCESS)
//@ cycle of each transfer, PREADY lets a slave add wait states, and PSLVERR reports an error.
    output reg  [31:0] paddr,
    output reg         pwrite,
    output wire [31:0] pwdata,
    output wire        psel,
    output wire        penable,
    input  wire [31:0] prdata,
    input  wire        pready,
    input  wire        pslverr
);

//@ The bridge is a four-state FSM. IDLE: no transfer. SETUP: first APB cycle (PSEL = 1,
//@ PENABLE = 0). ACCESS: second APB cycle, repeated while PREADY is low. ERR: second cycle of
//@ the AHB two-cycle ERROR response. Two-bit binary encoding is enough for four states.
    localparam [1:0] S_IDLE   = 2'd0,
                     S_SETUP  = 2'd1,
                     S_ACCESS = 2'd2,
                     S_ERR    = 2'd3;

    reg  [1:0] state;
    reg  [1:0] nstate;
//@ "go" means an AHB address phase for the bridge is accepted in this cycle (selected, real
//@ transfer, bus ready). It starts a new APB transfer.
    wire       go = hsel & htrans[1] & hready;

//@ Next-state and output logic (combinational). These first lines are the default assignments:
//@ stay in the current state, report ready and OKAY. Because every signal gets a value before
//@ the case statement, no path can leave one unassigned, so no latches can be inferred. Each
//@ state below overrides only what differs.
    always @(*) begin
        nstate    = state;
        hreadyout = 1'b1;
        hresp     = 1'b0;
        case (state)
            //@ IDLE: no transfer in progress, so the bridge reports ready. An accepted AHB address phase
            //@ (go) starts an APB transfer in the next cycle.
            S_IDLE: begin
                if (go) nstate = S_SETUP;
            end
            //@ SETUP: PSEL = 1, PENABLE = 0 for exactly one cycle (APB rule). The AHB master is held with
            //@ HREADYOUT = 0 while the APB transfer runs.
            S_SETUP: begin
                hreadyout = 1'b0;
                nstate    = S_ACCESS;
            end
            //@ ACCESS: PENABLE = 1. The AHB data phase finishes in the same cycle the peripheral raises
            //@ PREADY: OKAY with the read data, or the first ERROR cycle if PSLVERR is set. If a new AHB
            //@ transfer is accepted at that moment, the FSM goes straight to SETUP (back-to-back).
            S_ACCESS: begin
                hreadyout = pready & ~pslverr;
                hresp     = pready & pslverr;
                if (pready) nstate = pslverr ? S_ERR : (go ? S_SETUP : S_IDLE);
            end
            //@ ERR (the default branch): second cycle of the AHB ERROR response, with HREADYOUT = 1 and
            //@ HRESP = 1. After it, the next accepted transfer can start immediately.
            default: begin
                hresp  = 1'b1;
                nstate = go ? S_SETUP : S_IDLE;
            end
        endcase
    end

//@ State register, plus capture of the APB address and direction from the AHB address phase.
//@ They must be registered because AHB moves on to the next address while APB still needs the
//@ old one for both SETUP and ACCESS.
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

//@ APB control decoded from the state register. AHB requires the master to hold HWDATA stable
//@ for the whole (extended) data phase, which covers SETUP and ACCESS, so it can drive PWDATA
//@ directly. Read data passes straight back to the AHB side in the final ACCESS cycle.
    assign psel    = (state == S_SETUP) | (state == S_ACCESS);
    assign penable = (state == S_ACCESS);
    assign pwdata  = hwdata;
    assign hrdata  = prdata;

endmodule

`default_nettype wire
