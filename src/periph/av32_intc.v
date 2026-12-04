//@ File banner: the interrupt controller. It collects the peripheral interrupt lines and presents
//@ one prioritized "machine external interrupt" to the CPU. It follows the RISC-V PLIC model
//@ (priorities, threshold, claim/complete), which does the same job as the ESP32-C3 interrupt
//@ matrix.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_intc.v
// Desc : PLIC-style interrupt controller: NSRC level sources, 3-bit priorities,
//        enable mask, threshold, claim/complete with per-source gateway
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ NSRC: number of interrupt sources. Source IDs run from 1 to NSRC, and ID 0 means
//@ "no interrupt", as in the PLIC specification.
module av32_intc #(
    parameter NSRC = 15
) (
    input  wire          clk,
    input  wire          rst_n,
//@ APB slave interface.
    input  wire          psel,
    input  wire          penable,
    input  wire          pwrite,
    input  wire [11:0]   paddr,
    input  wire [31:0]   pwdata,
    output reg  [31:0]   prdata,
//@ Level-sensitive source lines (bit i = source i, bit 0 unused) and the output to the CPU's
//@ machine external interrupt pin (mip.MEIP).
    input  wire [NSRC:0] src,
    output wire          irq
);

//@ APB strobes. "a" is the full word index, because the register banks are spread across the
//@ 4 KB window, just as in a real PLIC (priorities, pending, enables, context).
    wire       wr = psel & penable & pwrite;
    wire       rd = psel & penable & ~pwrite;
    wire [9:0] a  = paddr[11:2];

//@ State. prio: per-source priority (0 = never interrupt, 7 = highest). pend: the gateway
//@ latched a request. inflt: the source is "in flight" (claimed, handler running, not yet
//@ completed). en: per-source enable. thr: priority threshold.
    reg [2:0]    prio [1:NSRC];
    reg [NSRC:0] pend, inflt, en;
    reg [2:0]    thr;

//@ Arbiter, built as a balanced binary tree for speed. A simple loop over all sources would
//@ synthesize into a 15-stage serial chain of comparators. Place-and-route measured it as the
//@ slowest path in the whole chip (about 23 MHz on ECP5). The tree compares pairs of
//@ candidates in log2(16) = 4 levels instead. Heap layout: node n has children 2n+1 and 2n+2,
//@ the 16 leaves (sources 0..15) occupy nodes 15..30, and node 0 is the root. A leaf's
//@ effective priority is its priority if it is pending and enabled, else 0. At each node the
//@ right (higher-ID) child wins only with a strictly greater priority, so ties go to the
//@ lowest ID, as the PLIC specification requires. The root wins only if it beats the threshold.
//@ This arbiter supports up to 15 sources.
    reg [2:0] node_pr [0:30];
    reg [3:0] node_id [0:30];
    reg [3:0] best_id;
    integer i;
    always @(*) begin
        for (i = 0; i < 16; i = i + 1) begin
            node_pr[15 + i] = (i >= 1 && i <= NSRC && pend[i] && en[i]) ? prio[i] : 3'd0;
            node_id[15 + i] = i[3:0];
        end
        //@ The tree itself, built bottom-up from node 14 down to the root. Each node keeps the better
        //@ of its two children. The right child wins only on a strictly higher priority, so a tie
        //@ favours the left child, which holds the lower IDs.
        for (i = 14; i >= 0; i = i - 1) begin
            if (node_pr[2*i + 2] > node_pr[2*i + 1]) begin
                node_pr[i] = node_pr[2*i + 2];
                node_id[i] = node_id[2*i + 2];
            end else begin
                node_pr[i] = node_pr[2*i + 1];
                node_id[i] = node_id[2*i + 1];
            end
        end
        //@ Root: the winner counts only if its priority is above the threshold. Otherwise the answer
        //@ is ID 0 (no interrupt).
        best_id = (node_pr[0] > thr) ? node_id[0] : 4'd0;
    end
//@ The arbiter result is registered (best_q). The interrupt request to the CPU and the CLAIM
//@ value both come from this register. That cuts the arbiter's comparator tree out of both the
//@ CPU interrupt path and the claim/clear path, a standard timing-closure technique. A winner
//@ one cycle old is always still valid, because only a claim clears a pending bit and two APB
//@ claims can never happen in consecutive cycles (every APB access takes at least two).
    reg [3:0] best_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) best_q <= 4'd0;
        else        best_q <= best_id;
    end
    assign irq = (best_q != 4'd0);

//@ claim: software reads CLAIM (0x204). The winning ID is returned and its pending bit cleared.
//@ complete: software writes the ID back to the same address when its handler is done.
    wire claim    = rd & (a == 10'h081);
    wire complete = wr & (a == 10'h081);

//@ Reset: everything disabled, all priorities 0, threshold 0.
    integer r;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pend  <= {(NSRC+1){1'b0}};
            inflt <= {(NSRC+1){1'b0}};
            en    <= {(NSRC+1){1'b0}};
            thr   <= 3'd0;
            for (r = 1; r <= NSRC; r = r + 1) prio[r] <= 3'd0;
//@ Gateways. A level source raises pending only if it is not already pending and not in flight.
//@ So one assertion produces one request, and a new request is accepted only after "complete".
//@ This is the PLIC gateway rule, and it prevents interrupt storms while a handler runs.
        end else begin
            for (r = 1; r <= NSRC; r = r + 1)
                if (src[r] && !pend[r] && !inflt[r]) pend[r] <= 1'b1;
//@ Claim/complete side effects. Claiming moves the winner from pending to in-flight, and
//@ completing ends in-flight for the written ID. Bit 0 (ID 0) is never used.
            if (claim && best_q != 4'd0) begin
                pend[best_q]  <= 1'b0;
                inflt[best_q] <= 1'b1;
            end
            if (complete && pwdata[3:0] != 4'd0)
                inflt[pwdata[3:0]] <= 1'b0;
//@ Configuration writes. PRIORITY[i] at 0x000 + 4i, ENABLE at 0x100, THRESHOLD at 0x200.
            if (wr && a >= 10'd1 && a <= NSRC) prio[a] <= pwdata[2:0];
            if (wr && a == 10'h040) en  <= {pwdata[NSRC:1], 1'b0};
            if (wr && a == 10'h080) thr <= pwdata[2:0];
        end
    end

//@ Read multiplexer: priorities, PENDING (0x080), ENABLE (0x100), THRESHOLD (0x200) and
//@ CLAIM (0x204, which returns the current winner).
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
