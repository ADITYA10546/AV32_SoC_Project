// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_systimer.v
// Desc : CLINT-compatible machine timer (mtime / mtimecmp) + software interrupt (msip)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_systimer (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output reg  [63:0] mtime,
    output wire        irq_timer,
    output wire        irq_soft
);

    wire       wr = psel & penable & pwrite;
    wire [2:0] a  = paddr[4:2];

    reg        msip;
    reg [15:0] pre, pcnt;
    reg [63:0] mtimecmp;

    assign irq_timer = (mtime >= mtimecmp);
    assign irq_soft  = msip;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            msip     <= 1'b0;
            pre      <= 16'd0;
            pcnt     <= 16'd0;
            mtime    <= 64'd0;
            mtimecmp <= {64{1'b1}};
        end else begin
            pcnt <= (pcnt == pre) ? 16'd0 : pcnt + 16'd1;
            if (pcnt == pre) mtime <= mtime + 64'd1;
            if (wr) begin
                case (a)
                    3'd0: msip            <= pwdata[0];
                    3'd1: pre             <= pwdata[15:0];
                    3'd2: mtime[31:0]     <= pwdata;
                    3'd3: mtime[63:32]    <= pwdata;
                    3'd4: mtimecmp[31:0]  <= pwdata;
                    3'd5: mtimecmp[63:32] <= pwdata;
                    default: ;
                endcase
            end
        end
    end

    always @(*) begin
        case (a)
            3'd0:    prdata = {31'd0, msip};
            3'd1:    prdata = {16'd0, pre};
            3'd2:    prdata = mtime[31:0];
            3'd3:    prdata = mtime[63:32];
            3'd4:    prdata = mtimecmp[31:0];
            3'd5:    prdata = mtimecmp[63:32];
            default: prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
