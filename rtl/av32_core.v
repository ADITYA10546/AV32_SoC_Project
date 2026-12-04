// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_core.v
// Desc : AV32 RV32IM_Zicsr_Zifencei 5-stage pipelined core, machine mode,
//        AHB-Lite instruction + data masters, precise traps, WFI
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_core #(
    parameter [31:0] RESET_PC = 32'h0000_0000,
    parameter [31:0] HART_ID  = 32'd0
) (
    input  wire        clk,
    input  wire        rst_n,
    output wire [31:0] i_haddr,
    output wire [1:0]  i_htrans,
    input  wire [31:0] i_hrdata,
    input  wire        i_hready,
    input  wire        i_hresp,
    output wire [31:0] d_haddr,
    output wire [1:0]  d_htrans,
    output wire        d_hwrite,
    output wire [2:0]  d_hsize,
    output wire [31:0] d_hwdata,
    input  wire [31:0] d_hrdata,
    input  wire        d_hready,
    input  wire        d_hresp,
    input  wire        irq_external,
    input  wire        irq_timer,
    input  wire        irq_software,
    input  wire [63:0] mtime
);

    // =================================================================
    // Cross-stage control (declared first: Verilog needs declare-before-use)
    // =================================================================
    wire        stall_all;
    wire        wb_redirect;
    wire [31:0] wb_redirect_pc;
    wire        ex_redirect;
    wire [31:0] ex_target;
    wire        irq_take;
    wire        ex_hold;
    wire        rf_we;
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
    reg         mem_valid;
    reg  [31:0] mem_pc, mem_result, mem_sdata, mem_tval;
    reg  [4:0]  mem_rd;
    reg  [2:0]  mem_f3;
    reg  [11:0] mem_csr_addr;
    reg         mem_rd_we, mem_is_load, mem_is_store, mem_is_csr, mem_csr_wr;
    reg         mem_is_mret, mem_is_fencei, mem_exc;
    reg  [3:0]  mem_cause;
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
    wire        f_valid, f_fault, f_ready, fq_valid, fq_is_wfi;
    wire [31:0] f_pc, f_instr;
    wire        fe_redirect = wb_redirect | irq_take | ex_redirect;
    wire [31:0] fe_target   = wb_redirect ? wb_redirect_pc :
                              (irq_take ? csr_irq_vector : ex_target);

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
    wire [31:0] id_instr = f_fault ? 32'h0000_0013 : f_instr;

    wire [31:0] dc_imm;
    wire [4:0]  dc_rs1, dc_rs2, dc_rd;
    wire [2:0]  dc_f3;
    wire [3:0]  dc_alu_op;
    wire        dc_rs1_used, dc_rs2_used, dc_rd_we, dc_a_pc, dc_a_zero, dc_b_imm;
    wire        dc_is_jal, dc_is_jalr, dc_is_branch, dc_is_load, dc_is_store;
    wire        dc_is_md, dc_is_csr, dc_csr_wr;
    wire        dc_is_ecall, dc_is_ebreak, dc_is_mret, dc_is_wfi, dc_is_fencei, dc_illegal;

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

    wire [31:0] rf_rd1, rf_rd2;
    av32_regfile u_rf (
        .clk(clk), .ra1(dc_rs1), .ra2(dc_rs2), .rd1(rf_rd1), .rd2(rf_rd2),
        .we(rf_we), .wa(wb_rd), .wd(wb_final)
    );

    wire        id_exc   = f_fault | dc_illegal | dc_is_ebreak | dc_is_ecall;
    wire [3:0]  id_cause = f_fault ? 4'd1 : (dc_illegal ? 4'd2 : (dc_is_ebreak ? 4'd3 : 4'd11));
    wire [31:0] id_tval  = f_fault ? f_pc : (dc_illegal ? f_instr :
                                             (dc_is_ebreak ? f_pc : 32'd0));

    wire ex_late  = ex_valid & ex_rd_we & (ex_is_load | ex_is_csr);
    wire mem_late = mem_valid & mem_rd_we & (mem_is_load | mem_is_csr);
    wire hz_use   = (ex_late  & ((dc_rs1_used & (dc_rs1 == ex_rd)) |
                                 (dc_rs2_used & (dc_rs2 == ex_rd)))) |
                    (mem_late & ((dc_rs1_used & (dc_rs1 == mem_rd)) |
                                 (dc_rs2_used & (dc_rs2 == mem_rd))));

    wire wfi_wait  = dc_is_wfi & ~csr_irq_any;
    wire irq_block = csr_irq_req & ~dc_is_wfi;

    wire pipe_empty = ~ex_valid & ~mem_valid & ~wb_valid;
    assign irq_take = fq_valid & csr_irq_req & ~fq_is_wfi & pipe_empty & ~stall_all;

    wire nx_mem_ok = ex_valid & ex_rd_we & ~ex_is_load & ~ex_is_csr;
    wire nx_wb_ok  = mem_valid & mem_rd_we & ~mem_is_load & ~mem_is_csr;
    wire id_fa_mem = nx_mem_ok & (ex_rd == dc_rs1);
    wire id_fa_wb  = nx_wb_ok & (mem_rd == dc_rs1);
    wire id_fb_mem = nx_mem_ok & (ex_rd == dc_rs2);
    wire id_fb_wb  = nx_wb_ok & (mem_rd == dc_rs2);

    wire flush_id = wb_redirect | ex_redirect | irq_take;
    wire id_go    = f_valid & ~stall_all & ~ex_hold & ~hz_use & ~wfi_wait & ~irq_block;
    wire id_issue = id_go & ~flush_id;
    assign f_ready = id_go;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                    ex_valid <= 1'b0;
        else if (wb_redirect)          ex_valid <= 1'b0;
        else if (~stall_all & ~ex_hold) ex_valid <= id_issue;
    end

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
    wire [31:0] ex_a = ex_fa_mem ? mem_result : (ex_fa_wb ? wb_result : ex_rs1v);
    wire [31:0] ex_b = ex_fb_mem ? mem_result : (ex_fb_wb ? wb_result : ex_rs2v);

    wire [31:0] alu_a = ex_a_zero ? 32'd0 : (ex_a_pc ? ex_pc : ex_a);
    wire [31:0] alu_b = ex_b_imm ? ex_imm : ex_b;
    wire [31:0] alu_y;
    av32_alu u_alu (.op(ex_alu_op), .a(alu_a), .b(alu_b), .y(alu_y));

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

    wire ex_taken    = ex_is_jal | ex_is_jalr | (ex_is_branch & br_cond);
    assign ex_target = {alu_y[31:1], 1'b0};
    wire ex_misfetch = ex_taken & alu_y[1];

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

    wire [31:0] ex_link    = ex_pc + 32'd4;
    wire [31:0] ex_csr_src = ex_f3[2] ? {27'd0, ex_rs1} : ex_a;
    wire [31:0] ex_result  = (ex_is_jal | ex_is_jalr) ? ex_link :
                             (ex_is_md ? md_y : (ex_is_csr ? ex_csr_src : alu_y));

    wire ex_mem      = ex_is_load | ex_is_store;
    wire ex_misalign = ex_mem & ((ex_f3[1:0] == 2'b01) ? alu_y[0] :
                                 ((ex_f3[1:0] == 2'b10) ? (alu_y[1:0] != 2'b00) : 1'b0));

    wire        ex_exc_all   = ex_exc | ex_misfetch | ex_misalign;
    wire [3:0]  ex_cause_all = ex_exc ? ex_cause :
                               (ex_misfetch ? 4'd0 : (ex_is_store ? 4'd6 : 4'd4));
    wire [31:0] ex_tval_all  = ex_exc ? ex_tval : (ex_misfetch ? ex_target : alu_y);

    wire [31:0] ex_sdata = (ex_f3[1:0] == 2'b00) ? {4{ex_b[7:0]}} :
                           ((ex_f3[1:0] == 2'b01) ? {2{ex_b[15:0]}} : ex_b);

    assign ex_redirect = ex_valid & ex_taken & ~ex_exc & ~ex_misfetch & ~stall_all &
                         ~wb_redirect;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)           mem_valid <= 1'b0;
        else if (wb_redirect) mem_valid <= 1'b0;
        else if (~stall_all)  mem_valid <= ex_valid & ~ex_hold;
    end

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
    wire wb_kills  = wb_valid & (wb_exc | wb_is_mret | wb_is_fencei);
    wire wb_buserr = wb_valid & wb_dphase & d_hresp;
    wire mem_issue = mem_valid & (mem_is_load | mem_is_store) & ~mem_exc & ~wb_kills & ~wb_buserr;

    assign d_htrans = mem_issue ? 2'b10 : 2'b00;
    assign d_haddr  = mem_result;
    assign d_hwrite = mem_is_store;
    assign d_hsize  = {1'b0, mem_f3[1:0]};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wb_valid  <= 1'b0;
            wb_dphase <= 1'b0;
        end else if (~stall_all) begin
            wb_valid  <= mem_valid & ~wb_redirect;
            wb_dphase <= mem_issue;
        end
    end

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
    assign stall_all = ~d_hready;
    assign d_hwdata  = wb_sdata;

    wire        wb_go        = wb_valid & ~stall_all;
    wire        wb_exc_all   = wb_exc | wb_buserr;
    wire [3:0]  wb_cause_all = wb_exc ? wb_cause : (wb_is_store ? 4'd7 : 4'd5);
    wire [31:0] wb_tval_all  = wb_exc ? wb_tval : wb_result;
    wire        wb_trap      = wb_go & wb_exc_all;
    wire        wb_do_mret   = wb_go & ~wb_exc_all & wb_is_mret;
    wire        wb_do_fencei = wb_go & ~wb_exc_all & wb_is_fencei;

    assign wb_redirect    = wb_trap | wb_do_mret | wb_do_fencei;
    assign wb_redirect_pc = wb_trap ? csr_exc_vector :
                            (wb_do_mret ? csr_mepc : (wb_pc + 32'd4));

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

    assign wb_final = wb_is_load ? ld_val : (wb_is_csr ? csr_rdata : wb_result);
    assign rf_we    = wb_go & wb_rd_we & ~wb_exc_all;
    wire   retire   = wb_go & ~wb_exc_all;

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
