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
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        irq_t0,
    output wire        irq_wdt,
    output reg         wdt_rst
);

    localparam [31:0] WKEY = 32'h50D8_3AA1;
    wire       wr = psel & penable & pwrite;
    wire [4:0] a  = paddr[6:2];

    // ------------------------------------------------------------------ general-purpose timer
    reg        t_en, t_up, t_arld, t_alen;
    reg [15:0] t_div, t_pcnt;
    reg [63:0] t_cnt, t_snap, t_alarm, t_load;
    wire       t_step = t_en & (t_pcnt == t_div);
    wire       t_hit  = t_alen & (t_up ? (t_cnt >= t_alarm) : (t_cnt <= t_alarm));

    // ------------------------------------------------------------------ watchdog
    reg        w_en, w_lock, w_stage;
    reg [1:0]  w_act0, w_act1;
    reg [15:0] w_pre, w_pcnt;
    reg [31:0] w_hold0, w_hold1, w_cnt;
    wire       unl     = ~w_lock;
    wire       w_feed  = wr & (a == 5'd20) & unl;
    wire       w_tick  = w_en & (w_pcnt == w_pre);
    wire [31:0] w_hold = w_stage ? w_hold1 : w_hold0;
    wire       w_exp   = w_tick & (w_cnt >= w_hold);
    wire [1:0] w_act   = w_stage ? w_act1 : w_act0;

    reg [1:0] int_raw, int_ena;
    assign irq_t0  = int_raw[0] & int_ena[0];
    assign irq_wdt = int_raw[1] & int_ena[1];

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
        end else begin
            wdt_rst <= 1'b0;
            if (t_en) t_pcnt <= (t_pcnt == t_div) ? 16'd0 : t_pcnt + 16'd1;
            if (t_step) t_cnt <= t_up ? t_cnt + 64'd1 : t_cnt - 64'd1;
            if (t_hit) begin
                int_raw[0] <= 1'b1;
                t_alen     <= 1'b0;
                if (t_arld) t_cnt <= t_load;
            end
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
            if (wr && a == 5'd24) int_ena <= pwdata[1:0];
            if (wr && a == 5'd25) int_raw <= int_raw & ~pwdata[1:0];
        end
    end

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
