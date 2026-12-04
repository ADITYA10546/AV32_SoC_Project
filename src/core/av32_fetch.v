//@ File banner: the instruction fetch unit (IF stage). It drives the instruction AHB-Lite bus,
//@ obeys the protocol's wait-state rules, and buffers up to two instructions, so that bus
//@ timing and pipeline stalls never depend on each other.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_fetch.v
// Desc : Instruction fetch unit: AHB-Lite master + 2-entry instruction queue
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ RESET_PC: the address of the first instruction after reset (the boot-ROM base).
module av32_fetch #(
    parameter [31:0] RESET_PC = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        rst_n,
//@ Redirect from the pipeline: a taken branch/jump, trap, MRET, FENCE.I or interrupt. All
//@ instructions already fetched become wrong-path and are discarded, and fetch restarts at
//@ redirect_pc.
    input  wire        redirect,
    input  wire [31:0] redirect_pc,
//@ Valid/ready handshake to the decode stage. While id_valid is high, the head instruction, its
//@ PC and a fault flag (bus error during fetch) are presented. When decode raises id_ready, it
//@ takes the instruction in this cycle.
    output wire        id_valid,
    output wire [31:0] id_pc,
    output wire [31:0] id_instr,
    output wire        id_fault,
    input  wire        id_ready,
//@ Registered view of the queue head for timing-critical consumers. q_valid: the head comes
//@ from a queue register, not from the bus bypass. q_is_wfi: that head is a WFI instruction.
    output wire        q_valid,
    output wire        q_is_wfi,
//@ AHB-Lite instruction master. Fetches are always 32-bit reads, so HWRITE and HSIZE are
//@ constants, tied off in the SoC.
    output wire [31:0] haddr,
    output wire [1:0]  htrans,
    input  wire [31:0] hrdata,
    input  wire        hready,
    input  wire        hresp
);

//@ Address-phase state. fa_pc: the address presented on HADDR. fa_hold: the previous NONSEQ
//@ was not accepted (HREADY low), and AHB says that address phase must be repeated unchanged.
//@ started: low for the first cycle after reset, because masters must drive IDLE during reset.
//@ rd_pend/rd_pc: a redirect that arrived while the address phase was frozen, remembered until
//@ it can be applied.
    reg        started;
    reg [31:0] fa_pc;
    reg        fa_hold;
    reg        rd_pend;
    reg [31:0] rd_pc;
//@ Data-phase state. dp_valid: a fetch is in its data phase. dp_pc: its address. dp_kill: its
//@ result must be dropped because a redirect happened after it was issued.
    reg        dp_valid;
    reg        dp_kill;
    reg [31:0] dp_pc;
//@ Two-entry instruction queue, organized as a circular buffer. Each 65-bit entry is {fault,
//@ pc, instruction}. hd/tl are the 1-bit head and tail pointers and cnt is the number of
//@ entries.
    reg [1:0]  cnt;
    reg        hd, tl;
    reg [64:0] q0, q1;

//@ Issue policy. A fetch already in flight will deliver an instruction, so a new fetch is issued
//@ only when the queue entries plus the in-flight fetch leave room. This uses registered state
//@ only, so HTRANS never depends combinationally on pipeline stalls, which is good for timing
//@ and for AHB compliance. With a 2-entry queue and decode bypass, the core still fetches one
//@ instruction every cycle in steady state. If an address phase is frozen (fa_hold), it is
//@ always re-issued, as AHB requires.
    wire       inflight = dp_valid & ~dp_kill;
    wire       want     = started & ((cnt + {1'b0, inflight}) < 2'd2);
    wire       issue    = fa_hold | want;
    assign htrans = issue ? 2'b10 : 2'b00;
    assign haddr  = fa_pc;

//@ accept: the address phase completes this cycle. have_new/new_pc: a redirect target is waiting
//@ (arriving now, or pending from earlier). The new redirect wins because it is the most recent.
    wire        accept   = issue & hready;
    wire        have_new = redirect | rd_pend;
    wire [31:0] new_pc   = redirect ? redirect_pc : rd_pc;

//@ An instruction arrives when the data phase completes (HREADY high) and it has not been
//@ killed. HRESP in the final data-phase cycle marks a bus error, so the instruction is
//@ delivered with fault = 1 and becomes an instruction access-fault exception later. "arrive"
//@ deliberately ignores a same-cycle redirect. Decode never issues while it is redirecting, and
//@ the queue is emptied, so the result is identical, and it avoids a combinational loop
//@ (redirect -> valid -> interrupt accept -> redirect).
    wire        arrive   = dp_valid & hready & ~dp_kill;
    wire [64:0] arrive_e = {hresp, dp_pc, hrdata};

//@ Decode-side output. If the queue holds anything its head entry (selected by hd) is presented.
//@ Otherwise an arriving instruction bypasses the queue and goes straight to decode, which keeps
//@ the pipeline at 5 stages instead of adding a queue stage.
    wire        use_q = (cnt != 2'd0);
    wire [64:0] head  = hd ? q1 : q0;
    assign id_valid = use_q | arrive;
    assign {id_fault, id_pc, id_instr} = use_q ? head : arrive_e;
//@ The interrupt logic uses these instead of the full decoder. WFI has exactly one legal encoding
//@ (0x10500073), so a 32-bit compare on the registered head is enough, and a faulted fetch is
//@ never a WFI.
    assign q_valid  = use_q;
    assign q_is_wfi = ~head[64] & (head[31:0] == 32'h1050_0073);

//@ Queue control. pop: decode consumed the queue head. push: the arriving instruction must be
//@ stored, either because older instructions are queued (keeps program order) or because
//@ decode did not take it this cycle (stall).
    wire pop  = use_q & id_ready;
    wire push = arrive & (use_q | ~id_ready);

//@ Control registers (with reset). The reset values give: not started, first address =
//@ RESET_PC, nothing held, pending, in flight or queued.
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
//@ After reset: "started" rises after one cycle, and fa_hold records an address phase that was
//@ presented but not accepted (it must be repeated next cycle).
        end else begin
            started <= 1'b1;
            fa_hold <= issue & ~hready;

//@ Address register. While the address phase is frozen it may not change, so a redirect is only
//@ remembered (rd_pend). Otherwise fa_pc takes the redirect target if there is one, or advances
//@ by 4 after an accepted fetch.
            if (issue & ~hready) begin
                if (redirect) rd_pend <= 1'b1;
            end else begin
                rd_pend <= 1'b0;
                if (have_new)    fa_pc <= new_pc;
                else if (accept) fa_pc <= fa_pc + 32'd4;
            end

//@ Data-phase tracking. When HREADY is high, the old data phase ends and the newly accepted fetch
//@ (if any) begins its data phase, marked "killed" if it belongs to the path being abandoned.
//@ While a data phase is stretched, a redirect kills it.
            if (hready) begin
                dp_valid <= accept;
                dp_kill  <= have_new;
            end else if (redirect) begin
                dp_kill  <= 1'b1;
            end

            //@ Queue bookkeeping. A redirect empties the queue: count and both pointers reset, and every
            //@ queued instruction is from the wrong path. Otherwise a push advances the tail, a pop
            //@ advances the head, and the count follows the difference.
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

//@ Payload registers (no reset: they are only read when the matching valid/count says so).
//@ rd_pc remembers a pending target, and dp_pc the address of the fetch entering its data
//@ phase. Every arriving instruction is written into the tail slot, whether or not decode takes
//@ it directly. If it was taken, the tail pointer simply does not advance and the slot stays
//@ free. So the 65-bit data registers depend only on "arrive", never on the late decode
//@ handshake. That keeps the slow issue logic away from 130 flip-flop enables, a timing
//@ optimization found through place-and-route analysis. Order is preserved because the head
//@ always points at the oldest entry.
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
