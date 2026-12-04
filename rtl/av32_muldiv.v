// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_muldiv.v
// Desc : RV32M unit. 2-cycle registered-operand multiplier,
//        32-cycle radix-2 restoring divider, shared start/done handshake
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_muldiv (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [2:0]  op,
    input  wire [31:0] a,
    input  wire [31:0] b,
    input  wire        start,
    input  wire        kill,
    input  wire        ack,
    output wire [31:0] y,
    output wire        busy,
    output wire        done
);

    // ------------------------------------------------------------------ operand preparation
    wire a_sgn = (op[1:0] == 2'b01) | (op[1:0] == 2'b10);
    wire b_sgn = (op[1:0] == 2'b01);

    wire        sgn   = ~op[0];
    wire [31:0] a_abs = (sgn & a[31]) ? (~a + 32'd1) : a;
    wire [31:0] b_abs = (sgn & b[31]) ? (~b + 32'd1) : b;

    // ------------------------------------------------------------------ state
    reg  signed [32:0] ma, mb;
    reg         is_div, mul_hi, want_rem, done_q;
    reg  [5:0]  cnt;
    reg  [31:0] quo, rem, dvs;
    reg         neg_q, neg_r;

    // ------------------------------------------------------------------ datapath
    wire signed [65:0] prod  = ma * mb;
    wire [31:0]        mul_y = mul_hi ? prod[63:32] : prod[31:0];

    wire [32:0] sh  = {rem, quo[31]};
    wire        ge  = (sh >= {1'b0, dvs});
    wire [32:0] sub = sh - {1'b0, dvs};

    // ------------------------------------------------------------------ sequencer
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ma       <= 33'sd0;
            mb       <= 33'sd0;
            is_div   <= 1'b0;
            mul_hi   <= 1'b0;
            want_rem <= 1'b0;
            done_q   <= 1'b0;
            cnt      <= 6'd0;
            quo      <= 32'd0;
            rem      <= 32'd0;
            dvs      <= 32'd0;
            neg_q    <= 1'b0;
            neg_r    <= 1'b0;
        end else if (kill) begin
            cnt    <= 6'd0;
            done_q <= 1'b0;
        end else if (start) begin
            ma       <= {a_sgn & a[31], a};
            mb       <= {b_sgn & b[31], b};
            is_div   <= op[2];
            mul_hi   <= (op[1:0] != 2'b00);
            want_rem <= op[1];
            done_q   <= ~op[2];
            cnt      <= op[2] ? 6'd32 : 6'd0;
            quo      <= a_abs;
            rem      <= 32'd0;
            dvs      <= b_abs;
            neg_q    <= sgn & (a[31] ^ b[31]) & (b != 32'd0);
            neg_r    <= sgn & a[31];
        end else if (cnt != 6'd0) begin
            rem    <= ge ? sub[31:0] : sh[31:0];
            quo    <= {quo[30:0], ge};
            cnt    <= cnt - 6'd1;
            done_q <= (cnt == 6'd1);
        end else if (ack) begin
            done_q <= 1'b0;
        end
    end

    // ------------------------------------------------------------------ result
    wire [31:0] q_fix = neg_q ? (~quo + 32'd1) : quo;
    wire [31:0] r_fix = neg_r ? (~rem + 32'd1) : rem;
    assign y    = is_div ? (want_rem ? r_fix : q_fix) : mul_y;
    assign busy = (cnt != 6'd0);
    assign done = done_q;

endmodule

`default_nettype wire
