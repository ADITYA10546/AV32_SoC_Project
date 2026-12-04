//@ File banner: on-chip memory with two AHB-Lite slave ports. It is used twice, once as the
//@ 16 KB boot ROM and once as the 64 KB SRAM, similar to the internal ROM and SRAM of an ESP32.
//@ Port A serves the instruction bus and port B the data bus, so the CPU can fetch code and
//@ access data in the same cycle (a "Harvard" connection to a dual-ported memory).
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_ahbl_mem.v
// Desc : Dual-port on-chip memory (ROM or SRAM), two AHB-Lite slave ports
//        Port A: instruction fetch (read only)   Port B: data (read / write)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ SIZE_BYTES must be a power of two. WRITABLE = 0 builds a ROM, where data-side writes get an
//@ AHB ERROR response, and WRITABLE = 1 builds an SRAM. INIT_FILE names a $readmemh hex file
//@ that pre-loads the contents: the boot firmware for the ROM. It is empty for the SRAM.
module av32_ahbl_mem #(
    parameter SIZE_BYTES = 65536,
    parameter WRITABLE   = 1,
    parameter INIT_FILE  = ""
) (
    input  wire        clk,
    input  wire        rst_n,
//@ Port A (instruction side) signals. Only the subset needed for reads is present: select,
//@ address, transfer type and the bus HREADY in; ready, response and read data out.
    input  wire        a_hsel,
    input  wire [31:0] a_haddr,
    input  wire [1:0]  a_htrans,
    input  wire        a_hready,
    output wire        a_hreadyout,
    output wire        a_hresp,
    output wire [31:0] a_hrdata,
//@ Port B (data side) has the full AHB-Lite slave interface. HWRITE gives the direction and
//@ HSIZE the access size (byte, halfword or word). HWDATA carries store data during the data
//@ phase, one cycle after the address.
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

//@ Derived constants: number of 32-bit words and the word-address width. Byte address bits
//@ [1:0] pick a byte inside a word, so the word index is HADDR[AW+1:2].
    localparam DEPTH = SIZE_BYTES / 4;
    localparam AW    = $clog2(DEPTH);

//@ The storage array, one 32-bit word per entry. Both ports below access this same array,
//@ which FPGA tools infer as a true dual-port block RAM.
    reg [31:0] mem [0:DEPTH-1];

//@ Optional pre-load at time zero from a hex file (one 32-bit word per line). Synthesis tools
//@ use the same statement to set the initial block-RAM contents, so the ROM image is built
//@ into the FPGA bitstream.
    initial begin
        if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    end

    // ------------------------------------------------------------------ Port A
//@ Port A: a read happens when the port is selected, the transfer is NONSEQ/SEQ (HTRANS[1])
//@ and the bus is ready, which is exactly when AHB accepts an address phase. The word is
//@ registered at the end of the address phase, so it is on a_rdata during the data phase, one
//@ cycle later. That matches synchronous block RAM, so instruction fetch has zero wait states.
    reg  [31:0] a_rdata;
    wire        a_go = a_hsel & a_htrans[1] & a_hready;

    always @(posedge clk) begin
        if (a_go) a_rdata <= mem[a_haddr[AW+1:2]];
    end

//@ Port A always answers immediately with an OKAY response.
    assign a_hrdata    = a_rdata;
    assign a_hreadyout = 1'b1;
    assign a_hresp     = 1'b0;

    // ------------------------------------------------------------------ Port B
//@ Port B data-phase registers capture the address phase. dp_valid: a transfer is in its data
//@ phase. dp_write: direction. dp_err: write to ROM, so answer with ERROR. dp_late: a read that
//@ had to wait one cycle (explained below). err2: second cycle of the ERROR response.
//@ dp_addr/dp_be: word address and byte enables of the access.
    reg          dp_valid, dp_write, dp_err, dp_late, err2;
    reg [AW-1:0] dp_addr;
    reg [3:0]    dp_be;
    reg [31:0]   b_rdata;

//@ A block RAM port can do one access per clock: a read OR a write. AHB writes arrive one cycle
//@ after their address phase, so a write's data phase can collide with the address phase of a
//@ following read. wr_now: a write is using the port this cycle. rd_now: a read can start now
//@ because the port is free. rd_late: a read that was blocked starts now, in its own data
//@ phase, and costs exactly one wait state. This "store-then-load" penalty is the classic
//@ cost of keeping single-port, area-efficient memory.
    wire b_go    = b_hsel & b_htrans[1] & b_hready;
    wire wr_now  = dp_valid & dp_write & ~dp_err;
    wire rd_now  = b_go & ~b_hwrite & ~wr_now;
    wire rd_late = dp_valid & dp_late;

//@ Byte-enable generator. AHB puts each byte on its natural lane: a byte store to address
//@ ...2 uses HWDATA[23:16]. HSIZE = 0 is a byte (one enable shifted by the address), 1 is a
//@ halfword (lower or upper pair), and 2 is a full word. The CPU never issues misaligned
//@ accesses (it traps first), so these patterns are complete.
    reg [3:0] be;
    always @(*) begin
        case (b_hsize[1:0])
            2'b00:   be = 4'b0001 << b_haddr[1:0];
            2'b01:   be = b_haddr[1] ? 4'b1100 : 4'b0011;
            default: be = 4'b1111;
        endcase
    end

//@ Port B control state, reset branch: no data phase in progress, no delayed read, no error.
//@ Note that (WRITABLE == 0), used below, is a constant, so the whole error path disappears from
//@ the SRAM instance at synthesis.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dp_valid <= 1'b0;
            dp_write <= 1'b0;
            dp_err   <= 1'b0;
            dp_late  <= 1'b0;
            err2     <= 1'b0;
            dp_addr  <= {AW{1'b0}};
            dp_be    <= 4'b0000;
        //@ Normal operation. In every cycle where HREADY is high, the address phase on the bus is
        //@ accepted (if selected), so all data-phase information is registered, including dp_late,
        //@ which marks a read that must wait one cycle because a write occupies the port. The cycle
        //@ after the delayed read has executed, dp_late clears. err2 counts the two-cycle ERROR
        //@ response.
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

//@ The single memory port B, written in the standard block-RAM template: ONE address (b_addr),
//@ one enable, per-byte write enables, and a registered read in the same always block. A pending
//@ write uses the registered data-phase address. Otherwise a new read uses HADDR, or a delayed
//@ read uses the registered address. Having a single address per port is what lets synthesis
//@ map the array onto a true dual-port block RAM (with separate read and write addresses it
//@ would need a third port and fall back to thousands of logic cells). The for loop over the
//@ four bytes is the byte-write-enable template that Vivado and Yosys recognize. The read is
//@ "read-first", which is harmless: during a write cycle nobody is waiting for read data.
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

//@ Port B responses. HREADYOUT goes low for the one wait state of a delayed read and for the
//@ first cycle of an ERROR. HRESP is high for the whole data phase of a failing ROM write.
//@ Read data always comes from the registered RAM output.
    assign b_hreadyout = ~(dp_valid & dp_late) & ~(dp_valid & dp_err & ~err2);
    assign b_hresp     = dp_valid & dp_err;
    assign b_hrdata    = b_rdata;

endmodule

`default_nettype wire
