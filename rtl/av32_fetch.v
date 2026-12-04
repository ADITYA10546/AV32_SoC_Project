// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_fetch.v
// Desc : Instruction fetch unit: AHB-Lite master + 2-entry instruction queue
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_fetch #(
    parameter [31:0] RESET_PC = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        redirect,
    input  wire [31:0] redirect_pc,
    output wire        id_valid,
    output wire [31:0] id_pc,
    output wire [31:0] id_instr,
    output wire        id_fault,
    input  wire        id_ready,
    output wire        q_valid,
    output wire        q_is_wfi,
    output wire [31:0] haddr,
    output wire [1:0]  htrans,
    input  wire [31:0] hrdata,
    input  wire        hready,
    input  wire        hresp
);

    reg        started;
    reg [31:0] fa_pc;
    reg        fa_hold;
    reg        rd_pend;
    reg [31:0] rd_pc;
    reg        dp_valid;
    reg        dp_kill;
    reg [31:0] dp_pc;
    reg [1:0]  cnt;
    reg        hd, tl;
    reg [64:0] q0, q1;

    wire       inflight = dp_valid & ~dp_kill;
    wire       want     = started & ((cnt + {1'b0, inflight}) < 2'd2);
    wire       issue    = fa_hold | want;
    assign htrans = issue ? 2'b10 : 2'b00;
    assign haddr  = fa_pc;

    wire        accept   = issue & hready;
    wire        have_new = redirect | rd_pend;
    wire [31:0] new_pc   = redirect ? redirect_pc : rd_pc;

    wire        arrive   = dp_valid & hready & ~dp_kill;
    wire [64:0] arrive_e = {hresp, dp_pc, hrdata};

    wire        use_q = (cnt != 2'd0);
    wire [64:0] head  = hd ? q1 : q0;
    assign id_valid = use_q | arrive;
    assign {id_fault, id_pc, id_instr} = use_q ? head : arrive_e;
    assign q_valid  = use_q;
    assign q_is_wfi = ~head[64] & (head[31:0] == 32'h1050_0073);

    wire pop  = use_q & id_ready;
    wire push = arrive & (use_q | ~id_ready);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            started  <= 1'b0;
            fa_pc    <= RESET_PC;
            fa_hold  <= 1'b0;
            rd_pend  <= 1'b0;
            dp_valid <= 1'b0;
            dp_kill  <= 1'b0;
            cnt      <= 2'd0;
            hd       <= 1'b0;
            tl       <= 1'b0;
        end else begin
            started <= 1'b1;
            fa_hold <= issue & ~hready;

            if (issue & ~hready) begin
                if (redirect) rd_pend <= 1'b1;
            end else begin
                rd_pend <= 1'b0;
                if (have_new)    fa_pc <= new_pc;
                else if (accept) fa_pc <= fa_pc + 32'd4;
            end

            if (hready) begin
                dp_valid <= accept;
                dp_kill  <= have_new;
            end else if (redirect) begin
                dp_kill  <= 1'b1;
            end

            if (redirect) begin
                cnt <= 2'd0;
                hd  <= 1'b0;
                tl  <= 1'b0;
            end else begin
                if (push) tl <= ~tl;
                if (pop)  hd <= ~hd;
                case ({push, pop})
                    2'b10:   cnt <= cnt + 2'd1;
                    2'b01:   cnt <= cnt - 2'd1;
                    default: cnt <= cnt;
                endcase
            end
        end
    end

    always @(posedge clk) begin
        if ((issue & ~hready) & redirect) rd_pc <= redirect_pc;
        if (hready) dp_pc <= fa_pc;
        if (arrive) begin
            if (tl) q1 <= arrive_e;
            else    q0 <= arrive_e;
        end
    end

endmodule

`default_nettype wire
