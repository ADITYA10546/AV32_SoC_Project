//@ File banner: the LED-control PWM, modelled on the ESP32 "LEDC" peripheral. One shared timer
//@ and six channels generate PWM for LED dimming, servo pulses or ESC motor control (useful for
//@ a quadcopter flight controller).
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_ledc.v
// Desc : LED PWM controller: 1 timer (prescaler + 1..15-bit resolution), NCH channels
//        with duty, phase (hpoint), invert, idle level, glitch-free shadow update
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ NCH: number of PWM channels (6, like the ESP32-C3).
module av32_ledc #(
    parameter NCH = 6
) (
    input  wire           clk,
    input  wire           rst_n,
//@ APB slave interface.
    input  wire           psel,
    input  wire           penable,
    input  wire           pwrite,
    input  wire [11:0]    paddr,
    input  wire [31:0]    pwdata,
    output reg  [31:0]    prdata,
//@ One PWM output per channel (to the GPIO matrix) and the timer-overflow interrupt.
    output wire [NCH-1:0] pwm,
    output wire           irq
);

//@ APB strobes and word index (paddr[7:2] covers the timer registers and all channels). rch is
//@ the channel number of a channel-register access (word index / 4 - 2), and CW is the width of
//@ a channel index.
    wire       wr  = psel & penable & pwrite;
    wire [5:0] a   = paddr[7:2];
    wire [3:0] rch = a[5:2] - 4'd2;
    localparam CW  = $clog2(NCH);

//@ Timer configuration. res: duty resolution in bits (period = 2^res counts). pause: freeze the
//@ counter. div: prescaler (the counter steps every div+1 clocks). cnt: the timer value.
//@ int_ena/st_ovf: the overflow interrupt.
    reg [3:0]  res;
    reg        pause;
    reg [15:0] div, pcnt, cnt;
    reg        int_ena, st_ovf;

//@ Channel registers. conf bits: [0] enable, [1] idle level, [2] invert. The shadow registers
//@ (hp_sh, duty_sh) are what software writes. The active registers (hp_act, duty_act) are what
//@ the comparators use. Copying shadow to active only at the start of a period prevents a
//@ half-updated period, which would be a visible LED glitch or a motor jerk.
    reg [2:0]  conf     [0:NCH-1];
    reg [15:0] hp_sh    [0:NCH-1];
    reg [15:0] duty_sh  [0:NCH-1];
    reg [15:0] hp_act   [0:NCH-1];
    reg [15:0] duty_act [0:NCH-1];

//@ Timer control. top = 2^res - 1 is the last count value of a period. step: the prescaler
//@ expired, so the counter moves this cycle. wrap: the counter goes from top back to 0, which
//@ ends one PWM period. tmr_rst: software timer reset (TIMER_CONF bit 5).
    wire [15:0] top     = (16'd1 << res) - 16'd1;
    wire        step    = ~pause & (pcnt == div);
    wire        wrap    = step & (cnt >= top);
    wire        tmr_rst = wr & (a == 6'd0) & pwdata[5];

//@ Prescaler and counter. On reset or a software reset both clear. Otherwise the prescaler
//@ counts clocks, and on each step the counter advances, returning to 0 after "top".
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pcnt <= 16'd0;
            cnt  <= 16'd0;
        end else if (tmr_rst) begin
            pcnt <= 16'd0;
            cnt  <= 16'd0;
        end else if (!pause) begin
            pcnt <= (pcnt == div) ? 16'd0 : pcnt + 16'd1;
            if (step) cnt <= wrap ? 16'd0 : cnt + 16'd1;
        end
    end

//@ Channel outputs. The output is active when hpoint <= count < hpoint + duty: duty sets the
//@ pulse width and hpoint shifts its start within the period (phase), which lets channels be
//@ staggered to spread supply current. The 17-bit sum avoids overflow. invert flips the
//@ polarity, and a disabled channel shows its idle level.
    genvar c;
    generate
        for (c = 0; c < NCH; c = c + 1) begin : g_ch
            wire [16:0] hend = {1'b0, hp_act[c]} + {1'b0, duty_act[c]};
            wire        act  = ({1'b0, cnt} >= {1'b0, hp_act[c]}) & ({1'b0, cnt} < hend);
            assign pwm[c] = conf[c][0] ? (act ^ conf[c][2]) : conf[c][1];
        end
    endgenerate

//@ Overflow interrupt: one flag per period end, enabled by INT_ENA.
    assign irq = st_ovf & int_ena;

//@ Register writes, reset branch. Default 8-bit resolution, no prescaling, all channels off.
    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            res     <= 4'd8;
            pause   <= 1'b0;
            div     <= 16'd0;
            int_ena <= 1'b0;
            st_ovf  <= 1'b0;
            for (i = 0; i < NCH; i = i + 1) begin
                conf[i]     <= 3'd0;
                hp_sh[i]    <= 16'd0;
                duty_sh[i]  <= 16'd0;
                hp_act[i]   <= 16'd0;
                duty_act[i] <= 16'd0;
            end
//@ Timer registers: TIMER_CONF 0x00 (resolution 1-15, pause; bit 5 is the self-clearing reset
//@ strobe handled above), TIMER_DIV 0x04, INT_ENA 0x10, INT_CLR 0x14. The overflow flag is set
//@ at every wrap.
        end else begin
            if (wr && a == 6'd0) begin
                res   <= (pwdata[3:0] == 4'd0) ? 4'd1 : pwdata[3:0];
                pause <= pwdata[4];
            end
            if (wr && a == 6'd1) div     <= pwdata[15:0];
            if (wr && a == 6'd4) int_ena <= pwdata[0];
            if (wr && a == 6'd5 && pwdata[0]) st_ovf <= 1'b0;
            if (wrap) st_ovf <= 1'b1;
//@ Channel n registers sit at 0x20 + 0x10 x n: CONF (+0), HPOINT (+4), DUTY (+8). The word
//@ index splits as a[5:2] - 2 = channel and a[1:0] = register. Active values reload from the
//@ shadows at each wrap, or at once while the timer is paused or being reset, so static
//@ settings also take effect immediately.
            for (i = 0; i < NCH; i = i + 1) begin
                if (wr && a[5:2] >= 4'd2 && rch == i[3:0]) begin
                    case (a[1:0])
                        2'd0:    conf[i]    <= pwdata[2:0];
                        2'd1:    hp_sh[i]   <= pwdata[15:0];
                        2'd2:    duty_sh[i] <= pwdata[15:0];
                        default: ;
                    endcase
                end
                if (wrap | pause | tmr_rst) begin
                    hp_act[i]   <= hp_sh[i];
                    duty_act[i] <= duty_sh[i];
                end
            end
        end
    end

//@ Read multiplexer: timer registers, live counter (0x08), interrupt flag (0x0C), and per-channel
//@ CONF/HPOINT/DUTY (the shadow values software wrote).
    always @(*) begin
        prdata = 32'd0;
        case (a)
            6'd0: prdata = {27'd0, pause, res};
            6'd1: prdata = {16'd0, div};
            6'd2: prdata = {16'd0, cnt};
            6'd3: prdata = {31'd0, st_ovf};
            6'd4: prdata = {31'd0, int_ena};
            default: begin
                if (a[5:2] >= 4'd2 && rch < NCH) begin
                    case (a[1:0])
                        2'd0:    prdata = {29'd0, conf[rch[CW-1:0]]};
                        2'd1:    prdata = {16'd0, hp_sh[rch[CW-1:0]]};
                        2'd2:    prdata = {16'd0, duty_sh[rch[CW-1:0]]};
                        default: prdata = 32'd0;
                    endcase
                end
            end
        endcase
    end

endmodule

`default_nettype wire
