// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_csr.v
// Desc : Machine-mode CSRs, trap entry/exit, interrupt pending/enable/priority
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_csr #(
    parameter [31:0] HART_ID = 32'd0,
    parameter [31:0] MIMPID  = 32'h0001_0000
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [11:0] addr,
    output reg  [31:0] rdata,
    input  wire        wen,
    input  wire [1:0]  op,
    input  wire [31:0] wsrc,
    input  wire        trap,
    input  wire        trap_irq,
    input  wire [3:0]  trap_cause,
    input  wire [31:0] trap_pc,
    input  wire [31:0] trap_tval,
    output wire [31:0] exc_vector,
    output wire [31:0] irq_vector,
    input  wire        mret,
    output wire [31:0] mepc_o,
    input  wire        retire,
    input  wire        irq_ext,
    input  wire        irq_timer,
    input  wire        irq_sw,
    input  wire [63:0] mtime,
    output wire        irq_any,
    output wire        irq_req,
    output wire [3:0]  irq_code
);

    reg        st_mie, st_mpie;
    reg        ie_mei, ie_mti, ie_msi;
    reg [31:2] tvec_base;
    reg        tvec_mode;
    reg [31:0] scratch;
    reg [31:2] epc;
    reg        cause_int;
    reg [3:0]  cause_code;
    reg [31:0] tval;
    reg [63:0] cycle, instret;

    wire [31:0] mstatus = {19'd0, 2'b11, 3'd0, st_mpie, 3'd0, st_mie, 3'd0};
    wire [31:0] mie_r   = {20'd0, ie_mei, 3'd0, ie_mti, 3'd0, ie_msi, 3'd0};
    wire [31:0] mip_r   = {20'd0, irq_ext, 3'd0, irq_timer, 3'd0, irq_sw, 3'd0};

    always @(*) begin
        case (addr)
            12'h300:          rdata = mstatus;
            12'h301:          rdata = 32'h4000_1100;
            12'h304:          rdata = mie_r;
            12'h305:          rdata = {tvec_base, 1'b0, tvec_mode};
            12'h340:          rdata = scratch;
            12'h341:          rdata = {epc, 2'b00};
            12'h342:          rdata = {cause_int, 27'd0, cause_code};
            12'h343:          rdata = tval;
            12'h344:          rdata = mip_r;
            12'hB00, 12'hC00: rdata = cycle[31:0];
            12'hB80, 12'hC80: rdata = cycle[63:32];
            12'hB02, 12'hC02: rdata = instret[31:0];
            12'hB82, 12'hC82: rdata = instret[63:32];
            12'hC01:          rdata = mtime[31:0];
            12'hC81:          rdata = mtime[63:32];
            12'hF13:          rdata = MIMPID;
            12'hF14:          rdata = HART_ID;
            default:          rdata = 32'd0;
        endcase
    end

    wire [31:0] wval = (op == 2'b01) ? wsrc :
                       (op == 2'b10) ? (rdata | wsrc) : (rdata & ~wsrc);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st_mie     <= 1'b0;
            st_mpie    <= 1'b0;
            ie_mei     <= 1'b0;
            ie_mti     <= 1'b0;
            ie_msi     <= 1'b0;
            tvec_base  <= 30'd0;
            tvec_mode  <= 1'b0;
            scratch    <= 32'd0;
            epc        <= 30'd0;
            cause_int  <= 1'b0;
            cause_code <= 4'd0;
            tval       <= 32'd0;
            cycle      <= 64'd0;
            instret    <= 64'd0;
        end else begin
            cycle <= cycle + 64'd1;
            if (retire) instret <= instret + 64'd1;

            if (trap) begin
                epc        <= trap_pc[31:2];
                cause_int  <= trap_irq;
                cause_code <= trap_cause;
                tval       <= trap_tval;
                st_mpie    <= st_mie;
                st_mie     <= 1'b0;
            end else if (mret) begin
                st_mie  <= st_mpie;
                st_mpie <= 1'b1;
            end else if (wen) begin
                case (addr)
                    12'h300: begin st_mie <= wval[3]; st_mpie <= wval[7]; end
                    12'h304: begin ie_mei <= wval[11]; ie_mti <= wval[7]; ie_msi <= wval[3]; end
                    12'h305: begin
                        tvec_base <= {wval[31:6], (wval[0] ? 4'd0 : wval[5:2])};
                        tvec_mode <= wval[0];
                    end
                    12'h340: scratch <= wval;
                    12'h341: epc <= wval[31:2];
                    12'h342: begin cause_int <= wval[31]; cause_code <= wval[3:0]; end
                    12'h343: tval <= wval;
                    12'hB00: cycle[31:0]    <= wval;
                    12'hB80: cycle[63:32]   <= wval;
                    12'hB02: instret[31:0]  <= wval;
                    12'hB82: instret[63:32] <= wval;
                    default: ;
                endcase
            end
        end
    end

    assign exc_vector = {tvec_base, 2'b00};
    assign irq_vector = tvec_mode ? {tvec_base[31:6], irq_code, 2'b00} : {tvec_base, 2'b00};
    assign mepc_o     = {epc, 2'b00};

    wire p_mei = irq_ext   & ie_mei;
    wire p_msi = irq_sw    & ie_msi;
    wire p_mti = irq_timer & ie_mti;
    assign irq_any  = p_mei | p_msi | p_mti;
    assign irq_req  = st_mie & irq_any;
    assign irq_code = p_mei ? 4'd11 : (p_msi ? 4'd3 : 4'd7);

endmodule

`default_nettype wire
