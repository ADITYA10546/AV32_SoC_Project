//@ File banner: the general-purpose SPI master (like the ESP32's GP-SPI2). It talks to sensors,
//@ displays, flash and SD cards in all four SPI modes.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_spi.v
// Desc : SPI master, modes 0-3, MSB/LSB first, 8-deep TX/RX FIFOs, auto/manual CS
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_spi (
    input  wire        clk,
    input  wire        rst_n,
//@ APB slave interface.
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
//@ SPI signals to and from the GPIO matrix. "oe" enables the three outputs only while the
//@ block is enabled, so the pins float when SPI is off. miso arrives already synchronized.
    output wire        sck,
    output wire        mosi,
    output wire        cs_n,
    output wire        oe,
    input  wire        miso,
    output wire        irq
);

//@ Register map: DATA 0x00, STATUS 0x04, CONF 0x08, CLKDIV 0x0C, INT_RAW 0x10, INT_ENA 0x14,
//@ INT_CLR 0x18, INT_ST 0x1C.
    localparam [2:0] R_DATA = 3'd0, R_STATUS = 3'd1, R_CONF = 3'd2, R_CLKDIV = 3'd3,
                     R_INTRAW = 3'd4, R_INTENA = 3'd5, R_INTCLR = 3'd6, R_INTST = 3'd7;
    wire       wr = psel & penable & pwrite;
    wire       rd = psel & penable & ~pwrite;
    wire [2:0] a  = paddr[4:2];

//@ CONF bits: [0] enable, [1] CPOL (clock idle level), [2] CPHA (sample on the second edge),
//@ [3] LSB first, [4] manual chip select, [5] CS level in manual mode. CLKDIV sets the SCK half
//@ period in clocks minus 1.
    reg        en, cpol, cpha, lsb, cs_man, cs_lvl;
    reg [15:0] clkdiv;
    reg [1:0]  int_ena;
    reg        st_done, st_ovf;

//@ The effective half period is at least 4 clocks. MISO passes through the GPIO matrix and a
//@ 2-flop synchronizer (about 3 clocks of delay), so SCK may not run faster than clk/8, or the
//@ sampled bit would be stale. This is the same reason an ESP32 limits SPI speed through its
//@ GPIO matrix.
    wire [15:0] hp = (clkdiv < 16'd3) ? 16'd3 : clkdiv;

//@ TX and RX FIFOs, 8 bytes each. CONF bits 6/7 flush them.
    wire       tx_empty, tx_full, rx_empty, rx_full;
    wire [3:0] tx_cnt, rx_cnt;
    wire [7:0] tx_head, rx_head;
    reg        tx_pop, rx_push;
    reg  [7:0] rx_byte;
    av32_sync_fifo #(.WIDTH(8), .DEPTH(8)) u_txf (
        .clk(clk), .rst_n(rst_n), .clr(wr & (a == R_CONF) & pwdata[6]),
        .push(wr & (a == R_DATA)), .wdata(pwdata[7:0]),
        .pop(tx_pop), .rdata(tx_head), .empty(tx_empty), .full(tx_full), .count(tx_cnt)
    );
    av32_sync_fifo #(.WIDTH(8), .DEPTH(8)) u_rxf (
        .clk(clk), .rst_n(rst_n), .clr(wr & (a == R_CONF) & pwdata[7]),
        .push(rx_push), .wdata(rx_byte),
        .pop(rd & (a == R_DATA)), .rdata(rx_head), .empty(rx_empty), .full(rx_full),
        .count(rx_cnt)
    );

//@ Shifter state. st: IDLE, XFER (shifting) or HOLD (CS hold time after the last byte). hcnt:
//@ half-period timer. edge_n: which of the 16 SCK edges of a byte comes next. ph: SCK phase
//@ relative to CPOL. txsh/rxsh: transmit and receive shift registers. cs_act: automatic CS.
    localparam [1:0] S_IDLE = 2'd0, S_XFER = 2'd1, S_HOLD = 2'd2;
    reg [1:0]  st;
    reg [15:0] hcnt;
    reg [3:0]  edge_n;
    reg        ph, cs_act;
    reg [7:0]  txsh, rxsh;

//@ Pin outputs. SCK is the phase XOR CPOL, so in idle (ph = 0) it sits at the CPOL level. MOSI is
//@ the top or bottom bit of the shift register. CS is the manual level or the inverse of the
//@ automatic "active" flag (CS is active low).
    assign sck  = cpol ^ ph;
    assign mosi = lsb ? txsh[0] : txsh[7];
    assign cs_n = cs_man ? cs_lvl : ~cs_act;
    assign oe   = en;

//@ Edge classification. Even-numbered edges are "leading" (away from idle), odd ones "trailing".
//@ CPHA = 0 samples on leading edges and shifts on trailing ones. CPHA = 1 is the reverse, but
//@ skips the very first shift, because the first bit is already on MOSI. rx_next is the
//@ receive register after this edge's sample, which is needed on edge 15 in mode CPHA = 1.
    wire       leading  = ~edge_n[0];
    wire       smp_edge = cpha ? ~leading : leading;
    wire       sft_edge = ~smp_edge & ~(cpha & (edge_n == 4'd0));
    wire [7:0] rx_next  = smp_edge ? (lsb ? {miso, rxsh[7:1]} : {rxsh[6:0], miso}) : rxsh;

//@ Shifter FSM, part 1: reset, and default values for the one-cycle pulses (FIFO pop/push
//@ strobes and the done/overflow events).
    reg done_ev, ovf_ev;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st      <= S_IDLE;
            hcnt    <= 16'd0;
            edge_n  <= 4'd0;
            ph      <= 1'b0;
            cs_act  <= 1'b0;
            txsh    <= 8'd0;
            rxsh    <= 8'd0;
            tx_pop  <= 1'b0;
            rx_push <= 1'b0;
            rx_byte <= 8'd0;
            done_ev <= 1'b0;
            ovf_ev  <= 1'b0;
        end else begin
            tx_pop  <= 1'b0;
            rx_push <= 1'b0;
            done_ev <= 1'b0;
            ovf_ev  <= 1'b0;
            case (st)
//@ IDLE: when enabled and a byte is waiting, load it, assert CS and wait one half period (the CS
//@ setup time) before the first edge.
                S_IDLE: begin
                    ph <= 1'b0;
                    if (en && !tx_empty && !tx_pop) begin
                        txsh   <= tx_head;
                        tx_pop <= 1'b1;
                        cs_act <= 1'b1;
                        edge_n <= 4'd0;
                        hcnt   <= hp;
                        st     <= S_XFER;
                    end
                end
//@ XFER: each time the half-period timer expires, toggle SCK and sample and/or shift according
//@ to the mode. On the 16th edge the byte is complete. Push it to the RX FIFO (or flag
//@ overflow), then either load the next byte without a gap (continuous transfer) or go to HOLD.
                S_XFER: begin
                    if (hcnt != 16'd0) begin
                        hcnt <= hcnt - 16'd1;
                    end else begin
                        hcnt   <= hp;
                        ph     <= ~ph;
                        rxsh   <= rx_next;
                        if (sft_edge) txsh <= lsb ? {1'b0, txsh[7:1]} : {txsh[6:0], 1'b0};
                        edge_n <= edge_n + 4'd1;
                        //@ Byte boundary (edge 15 just happened). Push the completed byte, or flag overflow if the RX
                        //@ FIFO is full. If another byte is waiting, load it at once, so SCK keeps its rhythm and the
                        //@ transfer is continuous. Otherwise go to HOLD to end the transaction.
                        if (edge_n == 4'd15) begin
                            rx_byte <= rx_next;
                            rx_push <= ~rx_full;
                            ovf_ev  <= rx_full;
                            if (!tx_empty && !tx_pop) begin
                                txsh   <= tx_head;
                                tx_pop <= 1'b1;
                            end else begin
                                st <= S_HOLD;
                            end
                        end
                    end
                end
//@ HOLD: keep CS asserted for one more half period (hold time), then release it, return to IDLE
//@ and raise the "transfer done" event.
                default: begin
                    if (hcnt != 16'd0) begin
                        hcnt <= hcnt - 16'd1;
                    end else begin
                        cs_act  <= 1'b0;
                        done_ev <= 1'b1;
                        st      <= S_IDLE;
                    end
                end
            endcase
        end
    end

//@ Interrupt flags. done: a transfer finished. ovf: a received byte was lost because the RX FIFO
//@ was full.
    wire [1:0] int_raw = {st_ovf, st_done};
    wire [1:0] int_st  = int_raw & int_ena;
    assign irq = |int_st;

//@ Configuration registers. Reset: disabled, mode 0, MSB first, automatic CS, divider 3. Sticky
//@ flags clear on INT_CLR and are set by their events (the event wins over a simultaneous clear).
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            en      <= 1'b0;
            cpol    <= 1'b0;
            cpha    <= 1'b0;
            lsb     <= 1'b0;
            cs_man  <= 1'b0;
            cs_lvl  <= 1'b1;
            clkdiv  <= 16'd3;
            int_ena <= 2'd0;
            st_done <= 1'b0;
            st_ovf  <= 1'b0;
        //@ Register writes: CONF fields, CLKDIV, INT_ENA, and write-1-to-clear INT_CLR. Event pulses
        //@ from the shifter (done, overflow) then set the sticky flags. Being last, they win over a
        //@ simultaneous clear.
        end else begin
            if (wr && a == R_CONF) begin
                en     <= pwdata[0];
                cpol   <= pwdata[1];
                cpha   <= pwdata[2];
                lsb    <= pwdata[3];
                cs_man <= pwdata[4];
                cs_lvl <= pwdata[5];
            end
            if (wr && a == R_CLKDIV) clkdiv  <= pwdata[15:0];
            if (wr && a == R_INTENA) int_ena <= pwdata[1:0];
            if (wr && a == R_INTCLR) begin
                if (pwdata[0]) st_done <= 1'b0;
                if (pwdata[1]) st_ovf  <= 1'b0;
            end
            if (done_ev) st_done <= 1'b1;
            if (ovf_ev)  st_ovf  <= 1'b1;
        end
    end

//@ Read multiplexer. STATUS [0] = busy (a transfer is active or bytes are waiting), plus FIFO
//@ flags and counts.
    always @(*) begin
        case (a)
            R_DATA:   prdata = {24'd0, rx_head};
            R_STATUS: prdata = {12'd0, rx_cnt, 4'd0, tx_cnt, 3'd0,
                                rx_full, rx_empty, tx_empty, tx_full, (st != S_IDLE) | ~tx_empty};
            R_CONF:   prdata = {26'd0, cs_lvl, cs_man, lsb, cpha, cpol, en};
            R_CLKDIV: prdata = {16'd0, clkdiv};
            R_INTRAW: prdata = {30'd0, int_raw};
            R_INTENA: prdata = {30'd0, int_ena};
            R_INTST:  prdata = {30'd0, int_st};
            default:  prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
