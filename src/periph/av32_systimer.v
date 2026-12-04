//@ File banner: the system timer. It plays the role of the ESP32-C3 SYSTIMER (the OS tick source)
//@ using the standard RISC-V CLINT programming model: a free-running 64-bit mtime, a compare
//@ register mtimecmp, and msip for software interrupts. FreeRTOS's RISC-V port uses exactly this.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_systimer.v
// Desc : CLINT-compatible machine timer (mtime / mtimecmp) + software interrupt (msip)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_systimer (
    input  wire        clk,
    input  wire        rst_n,
//@ APB slave interface.
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
//@ Outputs straight to the core: mtime (for the "time" CSR), the machine timer interrupt and
//@ the machine software interrupt. They bypass the external interrupt controller, as in the
//@ RISC-V CLINT architecture.
    output reg  [63:0] mtime,
    output wire        irq_timer,
    output wire        irq_soft
);

//@ Register map: MSIP 0x00, PRESCALE 0x04, MTIME_LO/HI 0x08/0x0C, MTIMECMP_LO/HI 0x10/0x14.
    wire       wr = psel & penable & pwrite;
    wire [2:0] a  = paddr[4:2];

//@ State: msip bit, prescaler (mtime advances every pre+1 clocks; software sets it for, say,
//@ 1 MHz), and the 64-bit compare value.
    reg        msip;
    reg [15:0] pre, pcnt;
    reg [63:0] mtimecmp;

//@ The timer interrupt is a level: it stays asserted while mtime >= mtimecmp, until software
//@ writes a new compare value. That is the standard RISC-V way to schedule the next tick.
    assign irq_timer = (mtime >= mtimecmp);
    assign irq_soft  = msip;

//@ Reset values: mtime = 0, no prescaling, and mtimecmp = all ones (the maximum), so no timer
//@ interrupt can fire before software programs it.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            msip     <= 1'b0;
            pre      <= 16'd0;
            pcnt     <= 16'd0;
            mtime    <= 64'd0;
            mtimecmp <= {64{1'b1}};
//@ Counting and register writes. mtime normally increments on every prescaler expiry. A write
//@ to either half of mtime or mtimecmp replaces just that half. Writing mtime overrides the
//@ increment in that cycle, so software sets the time exactly.
        end else begin
            pcnt <= (pcnt == pre) ? 16'd0 : pcnt + 16'd1;
            if (pcnt == pre) mtime <= mtime + 64'd1;
            if (wr) begin
                case (a)
                    3'd0: msip            <= pwdata[0];
                    3'd1: pre             <= pwdata[15:0];
                    3'd2: mtime[31:0]     <= pwdata;
                    3'd3: mtime[63:32]    <= pwdata;
                    3'd4: mtimecmp[31:0]  <= pwdata;
                    3'd5: mtimecmp[63:32] <= pwdata;
                    default: ;
                endcase
            end
        end
    end

//@ Read multiplexer.
    always @(*) begin
        case (a)
            3'd0:    prdata = {31'd0, msip};
            3'd1:    prdata = {16'd0, pre};
            3'd2:    prdata = mtime[31:0];
            3'd3:    prdata = mtime[63:32];
            3'd4:    prdata = mtimecmp[31:0];
            3'd5:    prdata = mtimecmp[63:32];
            default: prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
