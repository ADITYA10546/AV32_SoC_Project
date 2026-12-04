//@ File banner: the CPU top level. It wires fetch, decode, register file, ALU, multiply/divide
//@ and CSR units into a 5-stage in-order pipeline (IF, ID, EX, MEM, WB) with full operand
//@ forwarding, hazard detection, precise exceptions and interrupts.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_core.v
// Desc : AV32 RV32IM_Zicsr_Zifencei 5-stage pipelined core, machine mode,
//        AHB-Lite instruction + data masters, precise traps, WFI
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ RESET_PC: first fetch address. HART_ID: value of mhartid.
module av32_core #(
    parameter [31:0] RESET_PC = 32'h0000_0000,
    parameter [31:0] HART_ID  = 32'd0
) (
    input  wire        clk,
    input  wire        rst_n,
//@ Instruction bus: AHB-Lite master, read-only, word-sized.
    output wire [31:0] i_haddr,
    output wire [1:0]  i_htrans,
    input  wire [31:0] i_hrdata,
    input  wire        i_hready,
    input  wire        i_hresp,
//@ Data bus: full AHB-Lite master for loads and stores. HSIZE: 0 = byte, 1 = half, 2 = word.
//@ HWDATA is driven in the data phase, one cycle after the address phase.
    output wire [31:0] d_haddr,
    output wire [1:0]  d_htrans,
    output wire        d_hwrite,
    output wire [2:0]  d_hsize,
    output wire [31:0] d_hwdata,
    input  wire [31:0] d_hrdata,
    input  wire        d_hready,
    input  wire        d_hresp,
//@ Interrupt inputs (from the interrupt controller and system timer) and the mtime counter
//@ value for the "time" CSR.
    input  wire        irq_external,
    input  wire        irq_timer,
    input  wire        irq_software,
    input  wire [63:0] mtime
);

    // =================================================================
    // Cross-stage control (declared first: Verilog needs declare-before-use)
    // =================================================================
//@ Global control signals used across stages. stall_all: the data bus is in a wait state, so
//@ the back end must freeze. wb_redirect: write-back commits a trap, MRET or FENCE.I.
//@ ex_redirect: execute resolved a taken branch or jump. irq_take: an interrupt is accepted.
//@ ex_hold: the M unit (multiply/divide) is still busy. rf_we: register-file write enable.
    wire        stall_all;
    wire        wb_redirect;
    wire [31:0] wb_redirect_pc;
    wire        ex_redirect;
    wire [31:0] ex_target;
    wire        irq_take;
    wire        ex_hold;
    wire        rf_we;
//@ Outputs of the CSR unit used by several stages: exception and interrupt targets, MRET
//@ target, interrupt status, CSR read data.
    wire [31:0] csr_exc_vector;
    wire [31:0] csr_irq_vector;
    wire [31:0] csr_mepc;
    wire        csr_irq_any;
    wire        csr_irq_req;
    wire [3:0]  csr_irq_code;
    wire [31:0] csr_rdata;

    // =================================================================
    // Pipeline registers
    // =================================================================
//@ ID/EX register. ex_valid says whether a real instruction occupies EX. The rest is its
//@ "payload": PC, immediate, register values read in ID, register numbers, funct3, the ALU
//@ controls, the class flags, and any exception already detected (cause and tval). Carrying
//@ exceptions along with the instruction, instead of acting on them at once, is what makes traps
//@ precise. The last four bits are the forwarding selects for operands A and B, precomputed in ID.
    reg         ex_valid;
    reg  [31:0] ex_pc, ex_imm, ex_rs1v, ex_rs2v;
    reg  [4:0]  ex_rs1, ex_rs2, ex_rd;
    reg  [2:0]  ex_f3;
    reg  [3:0]  ex_alu_op;
    reg         ex_rd_we, ex_a_pc, ex_a_zero, ex_b_imm;
    reg         ex_is_jal, ex_is_jalr, ex_is_branch, ex_is_load, ex_is_store;
    reg         ex_is_md, ex_is_csr, ex_csr_wr, ex_is_mret, ex_is_fencei;
    reg         ex_exc;
    reg  [3:0]  ex_cause;
    reg  [31:0] ex_tval;
    reg         ex_fa_mem, ex_fa_wb, ex_fb_mem, ex_fb_wb;
//@ EX/MEM register. mem_result holds the ALU result, the memory address, the link address, the
//@ multiply/divide result or the CSR source operand, depending on the instruction class.
//@ mem_sdata: store data already placed on the correct byte lanes.
    reg         mem_valid;
    reg  [31:0] mem_pc, mem_result, mem_sdata, mem_tval;
    reg  [4:0]  mem_rd;
    reg  [2:0]  mem_f3;
    reg  [11:0] mem_csr_addr;
    reg         mem_rd_we, mem_is_load, mem_is_store, mem_is_csr, mem_csr_wr;
    reg         mem_is_mret, mem_is_fencei, mem_exc;
    reg  [3:0]  mem_cause;
//@ MEM/WB register. wb_dphase: this load/store had its AHB address phase accepted, so its data
//@ phase is in progress now. wb_final: the value finally written to rd (and forwarded).
    reg         wb_valid, wb_dphase;
    reg  [31:0] wb_pc, wb_result, wb_sdata, wb_tval;
    reg  [4:0]  wb_rd;
    reg  [2:0]  wb_f3;
    reg  [11:0] wb_csr_addr;
    reg         wb_rd_we, wb_is_load, wb_is_store, wb_is_csr, wb_csr_wr;
    reg         wb_is_mret, wb_is_fencei, wb_exc;
    reg  [3:0]  wb_cause;
    wire [31:0] wb_final;

    // =================================================================
    // IF : instruction fetch
    // =================================================================
//@ Fetch redirect priority. A write-back redirect is the oldest instruction and must win, then
//@ an interrupt (only possible when EX/MEM/WB are empty), then a branch in EX.
    wire        f_valid, f_fault, f_ready, fq_valid, fq_is_wfi;
    wire [31:0] f_pc, f_instr;
    wire        fe_redirect = wb_redirect | irq_take | ex_redirect;
    wire [31:0] fe_target   = wb_redirect ? wb_redirect_pc :
                              (irq_take ? csr_irq_vector : ex_target);

//@ Fetch unit instance (IF stage). It drives the instruction bus and hands instructions to ID.
    av32_fetch #(.RESET_PC(RESET_PC)) u_fetch (
        .clk(clk), .rst_n(rst_n),
        .redirect(fe_redirect), .redirect_pc(fe_target),
        .id_valid(f_valid), .id_pc(f_pc), .id_instr(f_instr), .id_fault(f_fault),
        .id_ready(f_ready), .q_valid(fq_valid), .q_is_wfi(fq_is_wfi),
        .haddr(i_haddr), .htrans(i_htrans), .hrdata(i_hrdata),
        .hready(i_hready), .hresp(i_hresp)
    );

    // =================================================================
    // ID : decode, register read, hazard detection, interrupt drain
    // =================================================================
//@ An instruction whose fetch failed is decoded as a NOP (ADDI x0,x0,0). Its bits are garbage,
//@ so it must not trigger hazards or side effects. It only carries the access-fault exception.
    wire [31:0] id_instr = f_fault ? 32'h0000_0013 : f_instr;

//@ Decoder output wires (dc_ prefix = "decoded").
    wire [31:0] dc_imm;
    wire [4:0]  dc_rs1, dc_rs2, dc_rd;
    wire [2:0]  dc_f3;
    wire [3:0]  dc_alu_op;
    wire        dc_rs1_used, dc_rs2_used, dc_rd_we, dc_a_pc, dc_a_zero, dc_b_imm;
    wire        dc_is_jal, dc_is_jalr, dc_is_branch, dc_is_load, dc_is_store;
    wire        dc_is_md, dc_is_csr, dc_csr_wr;
    wire        dc_is_ecall, dc_is_ebreak, dc_is_mret, dc_is_wfi, dc_is_fencei, dc_illegal;

//@ Decoder instance.
    av32_decoder u_dec (
        .instr(id_instr), .imm(dc_imm), .rs1(dc_rs1), .rs2(dc_rs2), .rd(dc_rd),
        .funct3(dc_f3), .alu_op(dc_alu_op), .rs1_used(dc_rs1_used), .rs2_used(dc_rs2_used),
        .rd_we(dc_rd_we), .a_pc(dc_a_pc), .a_zero(dc_a_zero), .b_imm(dc_b_imm),
        .is_jal(dc_is_jal), .is_jalr(dc_is_jalr), .is_branch(dc_is_branch),
        .is_load(dc_is_load), .is_store(dc_is_store), .is_md(dc_is_md), .is_csr(dc_is_csr),
        .csr_wr(dc_csr_wr), .is_ecall(dc_is_ecall), .is_ebreak(dc_is_ebreak),
        .is_mret(dc_is_mret), .is_wfi(dc_is_wfi), .is_fencei(dc_is_fencei),
        .illegal(dc_illegal)
    );

//@ Register file: read in ID with the decoded register numbers, written from WB.
    wire [31:0] rf_rd1, rf_rd2;
    av32_regfile u_rf (
        .clk(clk), .ra1(dc_rs1), .ra2(dc_rs2), .rd1(rf_rd1), .rd2(rf_rd2),
        .we(rf_we), .wa(wb_rd), .wd(wb_final)
    );

//@ Exceptions known at decode, in the specification's priority order: instruction access
//@ fault (cause 1, tval = PC), illegal instruction (2, tval = the instruction bits), breakpoint
//@ (3, tval = PC), environment call from M-mode (11, tval = 0).
    wire        id_exc   = f_fault | dc_illegal | dc_is_ebreak | dc_is_ecall;
    wire [3:0]  id_cause = f_fault ? 4'd1 : (dc_illegal ? 4'd2 : (dc_is_ebreak ? 4'd3 : 4'd11));
    wire [31:0] id_tval  = f_fault ? f_pc : (dc_illegal ? f_instr :
                                             (dc_is_ebreak ? f_pc : 32'd0));

//@ Load-use hazard. Loads and CSR reads produce their value only in WB (the bus data phase or
//@ the CSR read), and for timing that value is NOT forwarded into EX: block-RAM read data plus
//@ alignment plus the ALU or branch compare would be too long a path for one clock. A consumer
//@ therefore waits in ID while the producer is in EX or MEM. When the producer reaches WB, the
//@ register file's write-through bypass hands the value straight to ID. Cost: 2 stall cycles
//@ for an immediately dependent instruction, 1 if one instruction is in between, which a
//@ compiler's instruction scheduling usually hides.
    wire ex_late  = ex_valid & ex_rd_we & (ex_is_load | ex_is_csr);
    wire mem_late = mem_valid & mem_rd_we & (mem_is_load | mem_is_csr);
    wire hz_use   = (ex_late  & ((dc_rs1_used & (dc_rs1 == ex_rd)) |
                                 (dc_rs2_used & (dc_rs2 == ex_rd)))) |
                    (mem_late & ((dc_rs1_used & (dc_rs1 == mem_rd)) |
                                 (dc_rs2_used & (dc_rs2 == mem_rd))));

//@ WFI waits in ID until some interrupt is pending and enabled in mie (even with MIE = 0), then
//@ continues as a NOP. irq_block stops new instructions from issuing once an interrupt must be
//@ taken. A waiting WFI is allowed through, so that mepc points after it.
    wire wfi_wait  = dc_is_wfi & ~csr_irq_any;
    wire irq_block = csr_irq_req & ~dc_is_wfi;

//@ Interrupt acceptance, "drain then trap": once EX, MEM and WB are empty, no older instruction
//@ can still fault or change CSRs. The interrupt is then taken on the instruction waiting in
//@ ID: mepc = its PC, and it is discarded and re-executed after MRET. This never cancels a bus
//@ transfer in flight, so the AHB rules are always respected. While draining, the blocked
//@ instruction is pushed into the fetch queue, so the decision can use the queue's registered
//@ head (fq_valid, fq_is_wfi) instead of the full decoder on freshly fetched bus data. That
//@ keeps the instruction-RAM read path out of the redirect logic (a timing optimization).
    wire pipe_empty = ~ex_valid & ~mem_valid & ~wb_valid;
    assign irq_take = fq_valid & csr_irq_req & ~fq_is_wfi & pipe_empty & ~stall_all;

//@ Forwarding selects, precomputed in ID one cycle early (a standard timing optimization). When
//@ this instruction reaches EX next cycle, the instruction now in EX will be in MEM and the one
//@ now in MEM will be in WB. So comparing our source registers against THEIR destinations now
//@ tells us exactly which bypass to use, and EX gets the answer from flip-flops. This removes the
//@ register-number comparators from EX's critical path (forward, then ALU/branch compare, then
//@ fetch redirect). Only early results qualify. Late ones (loads, CSR) are covered by the hazard
//@ stall plus the register-file bypass. The selects stay valid while EX is frozen, because then
//@ MEM and WB are frozen too. While an M instruction holds EX, its operands were already
//@ captured on its first cycle.
    wire nx_mem_ok = ex_valid & ex_rd_we & ~ex_is_load & ~ex_is_csr;
    wire nx_wb_ok  = mem_valid & mem_rd_we & ~mem_is_load & ~mem_is_csr;
    wire id_fa_mem = nx_mem_ok & (ex_rd == dc_rs1);
    wire id_fa_wb  = nx_wb_ok & (mem_rd == dc_rs1);
    wire id_fb_mem = nx_mem_ok & (ex_rd == dc_rs2);
    wire id_fb_wb  = nx_wb_ok & (mem_rd == dc_rs2);

//@ Issue decision. The ID instruction can move to EX (id_go) unless the back end is frozen, the
//@ M unit occupies EX, there is a load-use hazard, WFI is waiting, or an interrupt is draining.
//@ It actually issues only if no redirect is flushing ID in this cycle. f_ready, which pops the
//@ fetch queue, deliberately uses id_go without the flush term. On a redirect the fetch unit
//@ empties its queue anyway, so the result is identical, and the late branch decision stays off
//@ the queue's 65-bit enable path (a place-and-route critical path).
    wire flush_id = wb_redirect | ex_redirect | irq_take;
    wire id_go    = f_valid & ~stall_all & ~ex_hold & ~hz_use & ~wfi_wait & ~irq_block;
    wire id_issue = id_go & ~flush_id;
    assign f_ready = id_go;

//@ ID/EX valid bit (reset). A write-back redirect empties EX. Otherwise EX loads a new
//@ instruction or a bubble whenever it is allowed to advance (not frozen, M unit not busy).
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                    ex_valid <= 1'b0;
        else if (wb_redirect)          ex_valid <= 1'b0;
        else if (~stall_all & ~ex_hold) ex_valid <= id_issue;
    end

//@ ID/EX payload (no reset, which saves area: datapath flops do not need one because ex_valid
//@ qualifies them). Exceptions from ID ride along.
    always @(posedge clk) begin
        if (~stall_all & ~ex_hold) begin
            ex_pc        <= f_pc;
            ex_imm       <= dc_imm;
            ex_rs1v      <= rf_rd1;
            ex_rs2v      <= rf_rd2;
            ex_rs1       <= dc_rs1;
            ex_rs2       <= dc_rs2;
            ex_rd        <= dc_rd;
            ex_f3        <= dc_f3;
            ex_alu_op    <= dc_alu_op;
            ex_rd_we     <= dc_rd_we;
            ex_a_pc      <= dc_a_pc;
            ex_a_zero    <= dc_a_zero;
            ex_b_imm     <= dc_b_imm;
            ex_is_jal    <= dc_is_jal;
            ex_is_jalr   <= dc_is_jalr;
            ex_is_branch <= dc_is_branch;
            ex_is_load   <= dc_is_load;
            ex_is_store  <= dc_is_store;
            ex_is_md     <= dc_is_md;
            ex_is_csr    <= dc_is_csr;
            ex_csr_wr    <= dc_csr_wr;
            ex_is_mret   <= dc_is_mret;
            ex_is_fencei <= dc_is_fencei;
            ex_exc       <= id_exc;
            ex_cause     <= id_cause;
            ex_tval      <= id_tval;
            ex_fa_mem    <= id_fa_mem;
            ex_fa_wb     <= id_fa_wb;
            ex_fb_mem    <= id_fb_mem;
            ex_fb_wb     <= id_fb_wb;
        end
    end

    // =================================================================
    // EX : forwarding, ALU, branches, mul/div, address generation
    // =================================================================
//@ Operand forwarding (bypassing). If an older instruction in MEM or WB writes a register this
//@ EX instruction reads, its fresh value replaces the stale value read in ID. MEM has priority
//@ because it is the younger producer. The selects come straight from flip-flops (precomputed
//@ in ID) and the data comes from pipeline registers (mem_result, wb_result), so this is just
//@ two levels of 2:1 multiplexers.
    wire [31:0] ex_a = ex_fa_mem ? mem_result : (ex_fa_wb ? wb_result : ex_rs1v);
    wire [31:0] ex_b = ex_fb_mem ? mem_result : (ex_fb_wb ? wb_result : ex_rs2v);

//@ ALU operand selection and ALU instance. A = 0 (LUI), the PC (AUIPC, JAL, branches) or rs1.
//@ B = immediate or rs2.
    wire [31:0] alu_a = ex_a_zero ? 32'd0 : (ex_a_pc ? ex_pc : ex_a);
    wire [31:0] alu_b = ex_b_imm ? ex_imm : ex_b;
    wire [31:0] alu_y;
    av32_alu u_alu (.op(ex_alu_op), .a(alu_a), .b(alu_b), .y(alu_y));

//@ Branch comparator: equal, signed less-than and unsigned less-than. funct3 selects the
//@ condition or its complement (BNE, BGE, BGEU).
    wire br_eq  = (ex_a == ex_b);
    wire br_lt  = ($signed(ex_a) < $signed(ex_b));
    wire br_ltu = (ex_a < ex_b);
    reg  br_cond;
    always @(*) begin
        case (ex_f3)
            3'b000:  br_cond = br_eq;
            3'b001:  br_cond = ~br_eq;
            3'b100:  br_cond = br_lt;
            3'b101:  br_cond = ~br_lt;
            3'b110:  br_cond = br_ltu;
            default: br_cond = ~br_ltu;
        endcase
    end

//@ Branch resolution. The core statically predicts "not taken" and keeps fetching sequentially.
//@ A taken branch or jump redirects fetch to the ALU's target (PC + offset, or rs1 + offset for
//@ JALR, with bit 0 cleared). If the target is not 4-byte aligned, the jump raises an
//@ instruction-address-misaligned exception instead of redirecting.
    wire ex_taken    = ex_is_jal | ex_is_jalr | (ex_is_branch & br_cond);
    assign ex_target = {alu_y[31:1], 1'b0};
    wire ex_misfetch = ex_taken & alu_y[1];

//@ Multiply/divide unit. Every M instruction starts the unit when it reaches EX (operands are
//@ captured) and holds EX (ex_hold) until "done": one extra cycle for a multiply, 33 for a
//@ divide. md_ack releases the result when the instruction moves to MEM. A write-back redirect
//@ kills an unfinished operation.
    wire        md_busy, md_done;
    wire [31:0] md_y;
    assign ex_hold = ex_valid & ex_is_md & ~md_done;
    wire md_start  = ex_valid & ex_is_md & ~md_busy & ~md_done & ~stall_all;
    wire md_ack    = ex_valid & ex_is_md & md_done & ~stall_all;
    av32_muldiv u_md (
        .clk(clk), .rst_n(rst_n), .op(ex_f3), .a(ex_a), .b(ex_b),
        .start(md_start), .kill(wb_redirect), .ack(md_ack),
        .y(md_y), .busy(md_busy), .done(md_done)
    );

//@ EX result selection. Jumps write the return address PC + 4, M-extension instructions write
//@ their result, and CSR instructions carry their source operand (rs1 or the 5-bit immediate)
//@ to WB, where the CSR is read and written. Everything else uses the ALU output, which for
//@ loads and stores is the memory address.
    wire [31:0] ex_link    = ex_pc + 32'd4;
    wire [31:0] ex_csr_src = ex_f3[2] ? {27'd0, ex_rs1} : ex_a;
    wire [31:0] ex_result  = (ex_is_jal | ex_is_jalr) ? ex_link :
                             (ex_is_md ? md_y : (ex_is_csr ? ex_csr_src : alu_y));

//@ Misaligned data access check. A halfword must be 2-byte aligned and a word 4-byte aligned.
//@ This core raises the misaligned exception (causes 4 and 6), as the specification allows,
//@ so software or a trap handler can emulate the access.
    wire ex_mem      = ex_is_load | ex_is_store;
    wire ex_misalign = ex_mem & ((ex_f3[1:0] == 2'b01) ? alu_y[0] :
                                 ((ex_f3[1:0] == 2'b10) ? (alu_y[1:0] != 2'b00) : 1'b0));

//@ Merging exceptions: an exception from ID keeps priority, then a misaligned jump target
//@ (cause 0), then a misaligned load (4) or store (6). tval is the bad target or address.
    wire        ex_exc_all   = ex_exc | ex_misfetch | ex_misalign;
    wire [3:0]  ex_cause_all = ex_exc ? ex_cause :
                               (ex_misfetch ? 4'd0 : (ex_is_store ? 4'd6 : 4'd4));
    wire [31:0] ex_tval_all  = ex_exc ? ex_tval : (ex_misfetch ? ex_target : alu_y);

//@ Store data lane replication. AHB slaves take each byte from its own lane, so a byte is copied
//@ to all four lanes and a halfword to both halves. Whatever the address, the right lane then
//@ holds the data.
    wire [31:0] ex_sdata = (ex_f3[1:0] == 2'b00) ? {4{ex_b[7:0]}} :
                           ((ex_f3[1:0] == 2'b01) ? {2{ex_b[15:0]}} : ex_b);

//@ Branch redirect. It fires only for a valid, non-faulting taken jump, not during a freeze, and
//@ never when write-back is redirecting (an older instruction has priority).
    assign ex_redirect = ex_valid & ex_taken & ~ex_exc & ~ex_misfetch & ~stall_all &
                         ~wb_redirect;

//@ EX/MEM valid bit. Cleared by a write-back redirect. An M instruction still computing sends
//@ a bubble.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)           mem_valid <= 1'b0;
        else if (wb_redirect) mem_valid <= 1'b0;
        else if (~stall_all)  mem_valid <= ex_valid & ~ex_hold;
    end

//@ EX/MEM payload (no reset). The CSR address is simply the I-type immediate's low 12 bits.
    always @(posedge clk) begin
        if (~stall_all) begin
            mem_pc        <= ex_pc;
            mem_result    <= ex_result;
            mem_sdata     <= ex_sdata;
            mem_tval      <= ex_tval_all;
            mem_rd        <= ex_rd;
            mem_f3        <= ex_f3;
            mem_csr_addr  <= ex_imm[11:0];
            mem_rd_we     <= ex_rd_we;
            mem_is_load   <= ex_is_load;
            mem_is_store  <= ex_is_store;
            mem_is_csr    <= ex_is_csr;
            mem_csr_wr    <= ex_csr_wr;
            mem_is_mret   <= ex_is_mret;
            mem_is_fencei <= ex_is_fencei;
            mem_exc       <= ex_exc_all;
            mem_cause     <= ex_cause_all;
        end
    end

    // =================================================================
    // MEM : AHB-Lite address phase for loads / stores
    // =================================================================
//@ Transfer gating. A load/store issues its address phase only if it has no exception and the
//@ older instruction in WB is not about to flush it: a trap, MRET or FENCE.I (wb_kills, from
//@ registers), or a bus error arriving now (wb_buserr). AHB's two-cycle ERROR response exists
//@ so that a master can cancel the transfer behind a failed one, exactly as done here.
    wire wb_kills  = wb_valid & (wb_exc | wb_is_mret | wb_is_fencei);
    wire wb_buserr = wb_valid & wb_dphase & d_hresp;
    wire mem_issue = mem_valid & (mem_is_load | mem_is_store) & ~mem_exc & ~wb_kills & ~wb_buserr;

//@ Data-bus address phase: NONSEQ (10) for a transfer, IDLE (00) otherwise. The size comes from
//@ funct3[1:0], which already uses the AHB encoding (0 = byte, 1 = half, 2 = word).
    assign d_htrans = mem_issue ? 2'b10 : 2'b00;
    assign d_haddr  = mem_result;
    assign d_hwrite = mem_is_store;
    assign d_hsize  = {1'b0, mem_f3[1:0]};

//@ MEM/WB valid bits. While the data bus waits (stall_all), MEM and WB stay put, which also
//@ holds the AHB address and data phases stable, as the protocol requires. wb_dphase is set
//@ when the address phase was accepted (any non-stalled cycle with HTRANS = NONSEQ).
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wb_valid  <= 1'b0;
            wb_dphase <= 1'b0;
        end else if (~stall_all) begin
            wb_valid  <= mem_valid & ~wb_redirect;
            wb_dphase <= mem_issue;
        end
    end

//@ MEM/WB payload (no reset).
    always @(posedge clk) begin
        if (~stall_all) begin
            wb_pc        <= mem_pc;
            wb_result    <= mem_result;
            wb_sdata     <= mem_sdata;
            wb_tval      <= mem_tval;
            wb_rd        <= mem_rd;
            wb_f3        <= mem_f3;
            wb_csr_addr  <= mem_csr_addr;
            wb_rd_we     <= mem_rd_we;
            wb_is_load   <= mem_is_load;
            wb_is_store  <= mem_is_store;
            wb_is_csr    <= mem_is_csr;
            wb_csr_wr    <= mem_csr_wr;
            wb_is_mret   <= mem_is_mret;
            wb_is_fencei <= mem_is_fencei;
            wb_exc       <= mem_exc;
            wb_cause     <= mem_cause;
        end
    end

    // =================================================================
    // WB : AHB data phase, load alignment, CSR access, traps, write-back
    // =================================================================
//@ The pipeline back end freezes whenever the data bus inserts a wait state. HWDATA is the
//@ store data held in MEM/WB, stable for the whole data phase.
    assign stall_all = ~d_hready;
    assign d_hwdata  = wb_sdata;

//@ Commit logic. wb_go: the WB instruction completes this cycle. A bus error (HRESP = ERROR)
//@ becomes a load access fault (5) or store access fault (7) with tval = the address. trap:
//@ any exception. MRET and FENCE.I commit only when the instruction did not fault.
    wire        wb_go        = wb_valid & ~stall_all;
    wire        wb_exc_all   = wb_exc | wb_buserr;
    wire [3:0]  wb_cause_all = wb_exc ? wb_cause : (wb_is_store ? 4'd7 : 4'd5);
    wire [31:0] wb_tval_all  = wb_exc ? wb_tval : wb_result;
    wire        wb_trap      = wb_go & wb_exc_all;
    wire        wb_do_mret   = wb_go & ~wb_exc_all & wb_is_mret;
    wire        wb_do_fencei = wb_go & ~wb_exc_all & wb_is_fencei;

//@ Write-back redirect: trap to the mtvec target, MRET to mepc, or FENCE.I to the next
//@ instruction (re-fetching anything that may have been modified).
    assign wb_redirect    = wb_trap | wb_do_mret | wb_do_fencei;
    assign wb_redirect_pc = wb_trap ? csr_exc_vector :
                            (wb_do_mret ? csr_mepc : (wb_pc + 32'd4));

//@ Load data alignment. Shift the bus word right by 8 x address[1:0] to bring the addressed byte
//@ or halfword down to bit 0, then sign-extend (LB, LH) or zero-extend (LBU, LHU). LW uses the
//@ word unchanged.
    wire [31:0] ld_shift = d_hrdata >> {wb_result[1:0], 3'b000};
    reg  [31:0] ld_val;
    always @(*) begin
        case (wb_f3)
            3'b000:  ld_val = {{24{ld_shift[7]}}, ld_shift[7:0]};
            3'b001:  ld_val = {{16{ld_shift[15]}}, ld_shift[15:0]};
            3'b100:  ld_val = {24'd0, ld_shift[7:0]};
            3'b101:  ld_val = {16'd0, ld_shift[15:0]};
            default: ld_val = ld_shift;
        endcase
    end

//@ Final write-back value: load data, CSR old value, or the EX result. The register file is
//@ written only by a committing, non-faulting instruction. "retire" counts instructions for
//@ minstret.
    assign wb_final = wb_is_load ? ld_val : (wb_is_csr ? csr_rdata : wb_result);
    assign rf_we    = wb_go & wb_rd_we & ~wb_exc_all;
    wire   retire   = wb_go & ~wb_exc_all;

//@ CSR unit instance. CSR reads and writes happen in WB, the single in-order commit point, so a
//@ CSR write can never be undone by an older instruction faulting later. Trap inputs come from
//@ either an interrupt (cause from the interrupt arbiter, mepc = the ID instruction's PC) or a
//@ WB exception (its cause, PC and tval).
    av32_csr #(.HART_ID(HART_ID)) u_csr (
        .clk(clk), .rst_n(rst_n),
        .addr(wb_csr_addr), .rdata(csr_rdata),
        .wen(wb_go & wb_is_csr & wb_csr_wr & ~wb_exc_all),
        .op(wb_f3[1:0]), .wsrc(wb_result),
        .trap(wb_trap | irq_take), .trap_irq(irq_take),
        .trap_cause(irq_take ? csr_irq_code : wb_cause_all),
        .trap_pc(irq_take ? f_pc : wb_pc),
        .trap_tval(irq_take ? 32'd0 : wb_tval_all),
        .exc_vector(csr_exc_vector), .irq_vector(csr_irq_vector),
        .mret(wb_do_mret), .mepc_o(csr_mepc), .retire(retire),
        .irq_ext(irq_external), .irq_timer(irq_timer), .irq_sw(irq_software),
        .mtime(mtime),
        .irq_any(csr_irq_any), .irq_req(csr_irq_req), .irq_code(csr_irq_code)
    );

endmodule

`default_nettype wire
