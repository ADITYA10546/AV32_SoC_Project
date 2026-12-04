// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_ahbl_mem.v
// Desc : Dual-port on-chip memory (ROM or SRAM), two AHB-Lite slave ports
//        Port A: instruction fetch (read only)   Port B: data (read / write)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_ahbl_mem #(
    parameter SIZE_BYTES = 65536,
    parameter WRITABLE   = 1,
    parameter INIT_FILE  = ""
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        a_hsel,
    input  wire [31:0] a_haddr,
    input  wire [1:0]  a_htrans,
    input  wire        a_hready,
    output wire        a_hreadyout,
    output wire        a_hresp,
    output wire [31:0] a_hrdata,
    input  wire        b_hsel,
    input  wire [31:0] b_haddr,
    input  wire [1:0]  b_htrans,
    input  wire        b_hwrite,
    input  wire [2:0]  b_hsize,
    input  wire [31:0] b_hwdata,
    input  wire        b_hready,
    output wire        b_hreadyout,
    output wire        b_hresp,
    output wire [31:0] b_hrdata
);

    localparam DEPTH = SIZE_BYTES / 4;
    localparam AW    = $clog2(DEPTH);

    reg [31:0] mem [0:DEPTH-1];

    initial begin
        if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    end

    // ------------------------------------------------------------------ Port A
    reg  [31:0] a_rdata;
    wire        a_go = a_hsel & a_htrans[1] & a_hready;

    always @(posedge clk) begin
        if (a_go) a_rdata <= mem[a_haddr[AW+1:2]];
    end

    assign a_hrdata    = a_rdata;
    assign a_hreadyout = 1'b1;
    assign a_hresp     = 1'b0;

    // ------------------------------------------------------------------ Port B
    reg          dp_valid, dp_write, dp_err, dp_late, err2;
    reg [AW-1:0] dp_addr;
    reg [3:0]    dp_be;
    reg [31:0]   b_rdata;

    wire b_go    = b_hsel & b_htrans[1] & b_hready;
    wire wr_now  = dp_valid & dp_write & ~dp_err;
    wire rd_now  = b_go & ~b_hwrite & ~wr_now;
    wire rd_late = dp_valid & dp_late;

    reg [3:0] be;
    always @(*) begin
        case (b_hsize[1:0])
            2'b00:   be = 4'b0001 << b_haddr[1:0];
            2'b01:   be = b_haddr[1] ? 4'b1100 : 4'b0011;
            default: be = 4'b1111;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dp_valid <= 1'b0;
            dp_write <= 1'b0;
            dp_err   <= 1'b0;
            dp_late  <= 1'b0;
            err2     <= 1'b0;
            dp_addr  <= {AW{1'b0}};
            dp_be    <= 4'b0000;
        end else begin
            if (b_hready) begin
                dp_valid <= b_hsel & b_htrans[1];
                dp_write <= b_hwrite;
                dp_err   <= b_hwrite & (WRITABLE == 0);
                dp_late  <= b_go & ~b_hwrite & wr_now;
                dp_addr  <= b_haddr[AW+1:2];
                dp_be    <= be;
            end else if (rd_late) begin
                dp_late  <= 1'b0;
            end
            err2 <= dp_valid & dp_err & ~err2;
        end
    end

    wire [AW-1:0] b_addr = (wr_now | rd_late) ? dp_addr : b_haddr[AW+1:2];
    wire          b_en   = wr_now | rd_now | rd_late;
    wire [3:0]    b_we   = wr_now ? dp_be : 4'b0000;
    integer k;
    always @(posedge clk) begin
        if (b_en) begin
            for (k = 0; k < 4; k = k + 1)
                if (b_we[k]) mem[b_addr][8*k +: 8] <= b_hwdata[8*k +: 8];
            b_rdata <= mem[b_addr];
        end
    end

    assign b_hreadyout = ~(dp_valid & dp_late) & ~(dp_valid & dp_err & ~err2);
    assign b_hresp     = dp_valid & dp_err;
    assign b_hrdata    = b_rdata;

endmodule

`default_nettype wire
