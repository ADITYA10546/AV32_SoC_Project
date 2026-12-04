//@ File banner: the "M" extension unit. The ESP32-C3 core implements RV32IMC, and this block
//@ gives AV32 the same integer multiply and divide instructions: MUL, MULH, MULHSU, MULHU,
//@ DIV, DIVU, REM and REMU.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_muldiv.v
// Desc : RV32M unit. 2-cycle registered-operand multiplier,
//        32-cycle radix-2 restoring divider, shared start/done handshake
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_muldiv (
//@ Clock and reset for the operand registers and the iterative divider.
    input  wire        clk,
    input  wire        rst_n,
//@ op is the instruction's funct3 (000 MUL ... 111 REMU), and a/b are the forwarded operands.
    input  wire [2:0]  op,
    input  wire [31:0] a,
    input  wire [31:0] b,
//@ Handshake with the pipeline (used by every M instruction). start: capture the operands now.
//@ kill: abandon the operation because the instruction was flushed (trap). ack: the finished
//@ result has been consumed (the instruction left the execute stage).
    input  wire        start,
    input  wire        kill,
    input  wire        ack,
//@ Result and status: busy while the divider iterates, and done once the result is valid (it
//@ stays valid until ack).
    output wire [31:0] y,
    output wire        busy,
    output wire        done
);

    // ------------------------------------------------------------------ operand preparation
//@ Multiplier operand signedness by funct3: MULH (01) is signed x signed, MULHSU (10) is signed
//@ x unsigned, and MULHU (11) is unsigned x unsigned. MUL (00) returns the low 32 bits, which
//@ are the same for every signedness.
    wire a_sgn = (op[1:0] == 2'b01) | (op[1:0] == 2'b10);
    wire b_sgn = (op[1:0] == 2'b01);

//@ Divider operand preparation. DIV/REM (op[0] = 0) are signed and DIVU/REMU (op[0] = 1)
//@ unsigned. Restoring division works on magnitudes, so negative signed operands are negated
//@ (two's complement) before starting.
    wire        sgn   = ~op[0];
    wire [31:0] a_abs = (sgn & a[31]) ? (~a + 32'd1) : a;
    wire [31:0] b_abs = (sgn & b[31]) ? (~b + 32'd1) : b;

    // ------------------------------------------------------------------ state
//@ Registered state. ma/mb: the multiplier operands extended to 33 bits (sign bit for signed
//@ operands, 0 for unsigned), captured at start. Multiplying from registers is what makes the
//@ unit fast: place-and-route showed that "forwarding mux -> DSP multiplier -> adder tree" in
//@ one cycle limited the whole chip to 40 MHz. is_div/mul_hi/want_rem: which result to return.
//@ Divider: cnt (iterations left), quo (dividend, then quotient), rem (partial remainder), dvs
//@ (divisor magnitude), neg_q/neg_r (final sign fixes). done_q: result ready.
    reg  signed [32:0] ma, mb;
    reg         is_div, mul_hi, want_rem, done_q;
    reg  [5:0]  cnt;
    reg  [31:0] quo, rem, dvs;
    reg         neg_q, neg_r;

    // ------------------------------------------------------------------ datapath
//@ Multiplier: one signed 33 x 33 product covers all four variants. Synthesis maps it onto FPGA
//@ DSP blocks or onto a Booth/Wallace array in an ASIC. MUL returns bits [31:0] and the MULH
//@ variants return bits [63:32].
    wire signed [65:0] prod  = ma * mb;
    wire [31:0]        mul_y = mul_hi ? prod[63:32] : prod[31:0];

//@ One restoring divide step. Shift the remainder left and bring in the next dividend bit (the
//@ top of quo), making a 33-bit trial value. If that is at least the divisor, subtract and record
//@ a quotient 1, otherwise keep it and record a 0. Thirty-two steps give the exact quotient and
//@ remainder.
    wire [32:0] sh  = {rem, quo[31]};
    wire        ge  = (sh >= {1'b0, dvs});
    wire [32:0] sub = sh - {1'b0, dvs};

    // ------------------------------------------------------------------ sequencer
//@ Sequencer, reset branch: idle, with no result pending.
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
//@ kill has the highest priority: an instruction flushed by a trap must not leave a stale
//@ "done".
        end else if (kill) begin
            cnt    <= 6'd0;
            done_q <= 1'b0;
//@ start: capture everything. A multiply is "done" immediately, so its product is computed from
//@ the registers in the next cycle (2 cycles in total). A divide loads the operand magnitudes,
//@ sets 32 iterations and works out the result signs. Per the RISC-V specification, the
//@ quotient is negative when the operand signs differ, except for division by zero, which must
//@ return all ones. The remainder takes the dividend's sign.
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
//@ Busy (divide only): one restoring step per clock. The step that brings cnt from 1 to 0
//@ raises done. Afterwards, ack (the instruction left EX) clears done, ready for the next
//@ operation.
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
//@ Divider sign correction and result selection. Two special cases come out automatically.
//@ Divide by zero: every trial subtraction succeeds, so quo is all ones and rem equals the
//@ dividend, exactly as the specification requires. Overflow (-2^31 / -1): the magnitude result
//@ 2^31 negated is still 0x8000_0000, with remainder 0, also as required.
    wire [31:0] q_fix = neg_q ? (~quo + 32'd1) : quo;
    wire [31:0] r_fix = neg_r ? (~rem + 32'd1) : rem;
    assign y    = is_div ? (want_rem ? r_fix : q_fix) : mul_y;
    assign busy = (cnt != 6'd0);
    assign done = done_q;

endmodule

`default_nettype wire
