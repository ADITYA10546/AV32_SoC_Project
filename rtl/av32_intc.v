// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_intc.v
// Desc : PLIC-style interrupt controller: NSRC level sources, 3-bit priorities,
//        enable mask, threshold, claim/complete with per-source gateway
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_intc #(
    parameter NSRC = 15
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          psel,
    input  wire          penable,
    input  wire          pwrite,
    input  wire [11:0]   paddr,
    input  wire [31:0]   pwdata,
    output reg  [31:0]   prdata,
    input  wire [NSRC:0] src,
    output wire          irq
);

    wire       wr = psel & penable & pwrite;
    wire       rd = psel & penable & ~pwrite;
    wire [9:0] a  = paddr[11:2];

    reg [2:0]    prio [1:NSRC];
    reg [NSRC:0] pend, inflt, en;
    reg [2:0]    thr;

    reg [2:0] node_pr [0:30];
    reg [3:0] node_id [0:30];
    reg [3:0] best_id;
    integer i;
    always @(*) begin
        for (i = 0; i < 16; i = i + 1) begin
            node_pr[15 + i] = (i >= 1 && i <= NSRC && pend[i] && en[i]) ? prio[i] : 3'd0;
            node_id[15 + i] = i[3:0];
        end
        for (i = 14; i >= 0; i = i - 1) begin
            if (node_pr[2*i + 2] > node_pr[2*i + 1]) begin
                node_pr[i] = node_pr[2*i + 2];
                node_id[i] = node_id[2*i + 2];
            end else begin
                node_pr[i] = node_pr[2*i + 1];
                node_id[i] = node_id[2*i + 1];
            end
        end
        best_id = (node_pr[0] > thr) ? node_id[0] : 4'd0;
    end
    reg [3:0] best_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) best_q <= 4'd0;
        else        best_q <= best_id;
    end
    assign irq = (best_q != 4'd0);

    wire claim    = rd & (a == 10'h081);
    wire complete = wr & (a == 10'h081);

    integer r;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pend  <= {(NSRC+1){1'b0}};
            inflt <= {(NSRC+1){1'b0}};
            en    <= {(NSRC+1){1'b0}};
            thr   <= 3'd0;
            for (r = 1; r <= NSRC; r = r + 1) prio[r] <= 3'd0;
        end else begin
            for (r = 1; r <= NSRC; r = r + 1)
                if (src[r] && !pend[r] && !inflt[r]) pend[r] <= 1'b1;
            if (claim && best_q != 4'd0) begin
                pend[best_q]  <= 1'b0;
                inflt[best_q] <= 1'b1;
            end
            if (complete && pwdata[3:0] != 4'd0)
                inflt[pwdata[3:0]] <= 1'b0;
            if (wr && a >= 10'd1 && a <= NSRC) prio[a] <= pwdata[2:0];
            if (wr && a == 10'h040) en  <= {pwdata[NSRC:1], 1'b0};
            if (wr && a == 10'h080) thr <= pwdata[2:0];
        end
    end

    always @(*) begin
        prdata = 32'd0;
        if (a >= 10'd1 && a <= NSRC) prdata = {29'd0, prio[a]};
        else if (a == 10'h020)      prdata[NSRC:0] = pend;
        else if (a == 10'h040)      prdata[NSRC:0] = en;
        else if (a == 10'h080)      prdata = {29'd0, thr};
        else if (a == 10'h081)      prdata = {28'd0, best_q};
    end

endmodule

`default_nettype wire
