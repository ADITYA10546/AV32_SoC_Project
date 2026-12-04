//@ File banner: the timer group, modelled on the ESP32 TIMG block. It contains a 64-bit
//@ general-purpose timer with alarm and auto-reload, plus the main-system watchdog (MWDT), which
//@ resets the chip if firmware hangs. The watchdog is protected by the same write-protect key
//@ (0x50D83AA1) the ESP32 uses.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_timg.v
// Desc : Timer group: 64-bit up/down timer with alarm/auto-reload + 2-stage watchdog
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_timg (
    input  wire        clk,
    input  wire        rst_n,
//@ APB slave interface.
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
//@ Outputs: the timer alarm interrupt, the watchdog stage-0 interrupt, and the watchdog system
//@ reset request (a one-cycle pulse to the reset generator).
    output wire        irq_t0,
    output wire        irq_wdt,
    output reg         wdt_rst
);

//@ The watchdog unlock key, the same value as the ESP32 TIMG_WDT_WKEY.
    localparam [31:0] WKEY = 32'h50D8_3AA1;
    wire       wr = psel & penable & pwrite;
    wire [4:0] a  = paddr[6:2];

    // ------------------------------------------------------------------ general-purpose timer
//@ Timer T0 registers. Config bits: [0] enable, [1] count up (1) or down (0), [2] auto-reload on
//@ alarm, [3] alarm enable (cleared by hardware when the alarm fires, ESP32 behaviour).
//@ t_div: prescaler. t_cnt: 64-bit counter. t_snap: snapshot for reading. t_alarm: alarm value.
//@ t_load: reload value.
    reg        t_en, t_up, t_arld, t_alen;
    reg [15:0] t_div, t_pcnt;
    reg [63:0] t_cnt, t_snap, t_alarm, t_load;
//@ Alarm condition: reached or passed, depending on the count direction. Using >= / <= instead
//@ of == means an alarm set slightly in the past still fires instead of being missed forever.
    wire       t_step = t_en & (t_pcnt == t_div);
    wire       t_hit  = t_alen & (t_up ? (t_cnt >= t_alarm) : (t_cnt <= t_alarm));

    // ------------------------------------------------------------------ watchdog
//@ Watchdog registers. w_en: enable. w_act0/w_act1: action of stage 0 and stage 1 (0 = none,
//@ 1 = interrupt, 2 = system reset). w_pre: prescaler. w_hold0/1: stage timeouts in prescaled
//@ ticks. w_lock: the write-protect state. w_stage/w_cnt: current stage and its count.
    reg        w_en, w_lock, w_stage;
    reg [1:0]  w_act0, w_act1;
    reg [15:0] w_pre, w_pcnt;
    reg [31:0] w_hold0, w_hold1, w_cnt;
//@ unl: the write targets a protected watchdog register (0x40-0x50) and the block is unlocked.
//@ w_feed: a write to WDT_FEED restarts the watchdog from stage 0.
    wire       unl     = ~w_lock;
    wire       w_feed  = wr & (a == 5'd20) & unl;
    wire       w_tick  = w_en & (w_pcnt == w_pre);
    wire [31:0] w_hold = w_stage ? w_hold1 : w_hold0;
    wire       w_exp   = w_tick & (w_cnt >= w_hold);
    wire [1:0] w_act   = w_stage ? w_act1 : w_act0;

//@ Interrupt registers: raw flags, enables, and the outputs (raw AND enable).
    reg [1:0] int_raw, int_ena;
    assign irq_t0  = int_raw[0] & int_ena[0];
    assign irq_wdt = int_raw[1] & int_ena[1];

//@ Reset values. Timer stopped, counting up, divider 1. Watchdog disabled but LOCKED, so stray
//@ writes cannot change it. Stage 0 = interrupt, stage 1 = reset, generous timeouts.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            t_en    <= 1'b0;
            t_up    <= 1'b1;
            t_arld  <= 1'b0;
            t_alen  <= 1'b0;
            t_div   <= 16'd1;
            t_pcnt  <= 16'd0;
            t_cnt   <= 64'd0;
            t_snap  <= 64'd0;
            t_alarm <= 64'd0;
            t_load  <= 64'd0;
            w_en    <= 1'b0;
            w_lock  <= 1'b1;
            w_stage <= 1'b0;
            w_act0  <= 2'd1;
            w_act1  <= 2'd2;
            w_pre   <= 16'd0;
            w_pcnt  <= 16'd0;
            w_hold0 <= 32'h00FF_FFFF;
            w_hold1 <= 32'h00FF_FFFF;
            w_cnt   <= 32'd0;
            int_raw <= 2'd0;
            int_ena <= 2'd0;
            wdt_rst <= 1'b0;
//@ Timer counting. The prescaler counts clocks while enabled. On each step the counter moves up
//@ or down.
        end else begin
            wdt_rst <= 1'b0;
            if (t_en) t_pcnt <= (t_pcnt == t_div) ? 16'd0 : t_pcnt + 16'd1;
            if (t_step) t_cnt <= t_up ? t_cnt + 64'd1 : t_cnt - 64'd1;
//@ Alarm: set the interrupt flag, clear the alarm enable, and with auto-reload restart from the
//@ load value. This gives a periodic interrupt that software re-arms in its handler (as in
//@ ESP-IDF).
            if (t_hit) begin
                int_raw[0] <= 1'b1;
                t_alen     <= 1'b0;
                if (t_arld) t_cnt <= t_load;
            end
//@ Timer register writes. CONFIG 0x00 (divider in [31:16]), UPDATE 0x0C (latch the 64-bit
//@ counter into the snapshot, so software reads LO/HI that belong together), alarm and load
//@ halves 0x10-0x1C, and LOAD 0x20 (copy the load value into the counter now).
            if (wr) begin
                case (a)
                    5'd0: begin
                        t_en   <= pwdata[0];
                        t_up   <= pwdata[1];
                        t_arld <= pwdata[2];
                        t_alen <= pwdata[3];
                        t_div  <= pwdata[31:16];
                    end
                    5'd3: t_snap          <= t_cnt;
                    5'd4: t_alarm[31:0]   <= pwdata;
                    5'd5: t_alarm[63:32]  <= pwdata;
                    5'd6: t_load[31:0]    <= pwdata;
                    5'd7: t_load[63:32]   <= pwdata;
                    5'd8: t_cnt           <= t_load;
                    default: ;
                endcase
            end
//@ Watchdog write protection. Writing the key to WPROTECT (0x54) unlocks the watchdog, and
//@ writing anything else locks it again. The protected registers (CONFIG 0x40, PRESCALE 0x44,
//@ STG0 0x48, STG1 0x4C) change only while unlocked. Firmware uses the sequence: unlock, feed or
//@ configure, lock. A runaway program is unlikely to produce that sequence by accident.
            if (wr && a == 5'd21) w_lock <= (pwdata != WKEY);
            if (wr && unl) begin
                case (a)
                    5'd16: begin
                        w_en   <= pwdata[0];
                        w_act0 <= pwdata[2:1];
                        w_act1 <= pwdata[4:3];
                    end
                    5'd17: w_pre   <= pwdata[15:0];
                    5'd18: w_hold0 <= pwdata;
                    5'd19: w_hold1 <= pwdata;
                    default: ;
                endcase
            end
//@ Watchdog engine. A feed (or disable) restarts at stage 0. Otherwise each prescaled tick
//@ counts up. When the stage timeout expires, perform the stage action: action 1 raises the WDT
//@ interrupt (the "last warning" for software), and action 2 requests a system reset. Then
//@ move to the other stage with a fresh count.
            if (w_feed || !w_en) begin
                w_stage <= 1'b0;
                w_cnt   <= 32'd0;
                w_pcnt  <= 16'd0;
            end else begin
                w_pcnt <= (w_pcnt == w_pre) ? 16'd0 : w_pcnt + 16'd1;
                if (w_tick) w_cnt <= w_cnt + 32'd1;
                if (w_exp) begin
                    if (w_act == 2'd1) int_raw[1] <= 1'b1;
                    if (w_act == 2'd2) wdt_rst    <= 1'b1;
                    w_stage <= ~w_stage;
                    w_cnt   <= 32'd0;
                end
            end
//@ Interrupt registers: INT_ENA 0x60, INT_CLR 0x64 (write 1 to clear a flag).
            if (wr && a == 5'd24) int_ena <= pwdata[1:0];
            if (wr && a == 5'd25) int_raw <= int_raw & ~pwdata[1:0];
        end
    end

//@ Read multiplexer. Timer snapshot LO/HI at 0x04/0x08, alarm, load, watchdog configuration,
//@ the lock state at 0x54 (1 = locked), and the interrupt registers.
    always @(*) begin
        case (a)
            5'd0:  prdata = {t_div, 12'd0, t_alen, t_arld, t_up, t_en};
            5'd1:  prdata = t_snap[31:0];
            5'd2:  prdata = t_snap[63:32];
            5'd4:  prdata = t_alarm[31:0];
            5'd5:  prdata = t_alarm[63:32];
            5'd6:  prdata = t_load[31:0];
            5'd7:  prdata = t_load[63:32];
            5'd16: prdata = {27'd0, w_act1, w_act0, w_en};
            5'd17: prdata = {16'd0, w_pre};
            5'd18: prdata = w_hold0;
            5'd19: prdata = w_hold1;
            5'd21: prdata = {31'd0, w_lock};
            5'd24: prdata = {30'd0, int_ena};
            5'd26: prdata = {30'd0, int_raw};
            default: prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
