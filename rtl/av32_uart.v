// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_uart.v
// Desc : UART with 16-byte TX/RX FIFOs, fractional baud divider, 16x oversampling,
//        majority-vote RX, parity, 1/2 stop bits, loopback, maskable interrupts
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_uart (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    input  wire        rxd,
    output wire        txd,
    output wire        irq
);

    localparam [3:0] R_DATA = 4'd0, R_STATUS = 4'd1, R_CONF = 4'd2, R_CLKDIV = 4'd3,
                     R_INTRAW = 4'd4, R_INTENA = 4'd5, R_INTST = 4'd6, R_INTCLR = 4'd7,
                     R_THR = 4'd8;

    wire       wr = psel & penable & pwrite;
    wire       rd = psel & penable & ~pwrite;
    wire [3:0] a  = paddr[5:2];

    reg        tx_en, rx_en, par_en, par_odd, stop2, loopback;
    reg [11:0] div_int;
    reg [3:0]  div_frac;
    reg [4:0]  rx_thr, tx_thr;
    reg [5:0]  int_ena;
    reg        st_ovf, st_frm, st_par, st_txdone;

    // ------------------------------------------------------------------ FIFOs
    wire       tx_empty, tx_full, rx_empty, rx_full;
    wire [4:0] tx_cnt, rx_cnt;
    wire [7:0] tx_head, rx_head;
    reg        tx_pop, rx_push;
    reg  [7:0] rx_byte;
    wire       tx_clr = wr & (a == R_CONF) & pwdata[6];
    wire       rx_clr = wr & (a == R_CONF) & pwdata[7];

    av32_sync_fifo #(.WIDTH(8), .DEPTH(16)) u_txf (
        .clk(clk), .rst_n(rst_n), .clr(tx_clr),
        .push(wr & (a == R_DATA)), .wdata(pwdata[7:0]),
        .pop(tx_pop), .rdata(tx_head), .empty(tx_empty), .full(tx_full), .count(tx_cnt)
    );
    av32_sync_fifo #(.WIDTH(8), .DEPTH(16)) u_rxf (
        .clk(clk), .rst_n(rst_n), .clr(rx_clr),
        .push(rx_push), .wdata(rx_byte),
        .pop(rd & (a == R_DATA)), .rdata(rx_head), .empty(rx_empty), .full(rx_full),
        .count(rx_cnt)
    );

    // ------------------------------------------------------------------ baud generator
    reg  [11:0] bcnt;
    reg  [3:0]  facc;
    reg         tick;
    wire [4:0]  fsum = {1'b0, facc} + {1'b0, div_frac};
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bcnt <= 12'd0;
            facc <= 4'd0;
            tick <= 1'b0;
        end else if (bcnt == 12'd0) begin
            tick <= 1'b1;
            facc <= fsum[3:0];
            bcnt <= div_int - 12'd1 + {11'd0, fsum[4]};
        end else begin
            tick <= 1'b0;
            bcnt <= bcnt - 12'd1;
        end
    end

    // ------------------------------------------------------------------ transmitter
    reg [11:0] tx_sh;
    reg [3:0]  tx_bits, tx_tcnt;
    reg        tx_busy;
    assign txd = tx_busy ? tx_sh[0] : 1'b1;

    wire       par_bit = (^tx_head) ^ par_odd;
    wire [3:0] nbits   = 4'd10 + {3'd0, par_en} + {3'd0, stop2};
    wire [11:0] frame  = {2'b11, (par_en ? par_bit : 1'b1), tx_head, 1'b0};

    reg tx_done_ev;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_sh      <= 12'hFFF;
            tx_bits    <= 4'd0;
            tx_tcnt    <= 4'd0;
            tx_busy    <= 1'b0;
            tx_pop     <= 1'b0;
            tx_done_ev <= 1'b0;
        end else begin
            tx_pop     <= 1'b0;
            tx_done_ev <= 1'b0;
            if (!tx_busy) begin
                if (tx_en && !tx_empty && !tx_pop) begin
                    tx_sh   <= frame;
                    tx_bits <= nbits;
                    tx_tcnt <= 4'd0;
                    tx_busy <= 1'b1;
                    tx_pop  <= 1'b1;
                end
            end else if (tick) begin
                if (tx_tcnt == 4'd15) begin
                    tx_tcnt <= 4'd0;
                    tx_sh   <= {1'b1, tx_sh[11:1]};
                    tx_bits <= tx_bits - 4'd1;
                    if (tx_bits == 4'd1) begin
                        tx_busy    <= 1'b0;
                        tx_done_ev <= tx_empty;
                    end
                end else begin
                    tx_tcnt <= tx_tcnt + 4'd1;
                end
            end
        end
    end

    // ------------------------------------------------------------------ receiver
    wire       rx_in = loopback ? txd : rxd;
    reg        rx_prev, rx_busy;
    reg [3:0]  rx_tcnt, rx_bitn;
    reg [2:0]  rx_smp;
    reg [7:0]  rx_sh;
    reg        rx_ovf_ev, rx_frm_ev, rx_par_ev;
    wire       maj      = (rx_smp[0] & rx_smp[1]) | (rx_smp[1] & rx_smp[2]) |
                          (rx_smp[0] & rx_smp[2]);
    wire [3:0] stop_idx = par_en ? 4'd10 : 4'd9;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_prev   <= 1'b1;
            rx_busy   <= 1'b0;
            rx_tcnt   <= 4'd0;
            rx_bitn   <= 4'd0;
            rx_smp    <= 3'b111;
            rx_sh     <= 8'd0;
            rx_byte   <= 8'd0;
            rx_push   <= 1'b0;
            rx_ovf_ev <= 1'b0;
            rx_frm_ev <= 1'b0;
            rx_par_ev <= 1'b0;
        end else begin
            rx_prev   <= rx_in;
            rx_push   <= 1'b0;
            rx_ovf_ev <= 1'b0;
            rx_frm_ev <= 1'b0;
            rx_par_ev <= 1'b0;
            if (!rx_busy) begin
                if (rx_en && rx_prev && !rx_in) begin
                    rx_busy <= 1'b1;
                    rx_tcnt <= 4'd0;
                    rx_bitn <= 4'd0;
                end
            end else if (tick) begin
                rx_tcnt <= rx_tcnt + 4'd1;
                if (rx_tcnt >= 4'd7 && rx_tcnt <= 4'd9) rx_smp <= {rx_smp[1:0], rx_in};
                if (rx_tcnt == 4'd10) begin
                    if (rx_bitn == 4'd0) begin
                        if (maj) rx_busy <= 1'b0;
                    end else if (rx_bitn <= 4'd8) begin
                        rx_sh <= {maj, rx_sh[7:1]};
                    end else if (rx_bitn < stop_idx) begin
                        rx_par_ev <= ((^rx_sh) ^ maj) != par_odd;
                    end else begin
                        rx_busy   <= 1'b0;
                        rx_frm_ev <= ~maj;
                        rx_byte   <= rx_sh;
                        rx_push   <= ~rx_full;
                        rx_ovf_ev <= rx_full;
                    end
                end
                if (rx_tcnt == 4'd15) rx_bitn <= rx_bitn + 4'd1;
            end
        end
    end

    // ------------------------------------------------------------------ registers / interrupts
    wire [5:0] int_raw = {st_txdone, st_par, st_frm, st_ovf,
                          (tx_cnt <= tx_thr), (rx_cnt >= rx_thr) & ~rx_empty};
    wire [5:0] int_st  = int_raw & int_ena;
    assign irq = |int_st;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_en     <= 1'b1;
            rx_en     <= 1'b1;
            par_en    <= 1'b0;
            par_odd   <= 1'b0;
            stop2     <= 1'b0;
            loopback  <= 1'b0;
            div_int   <= 12'd27;
            div_frac  <= 4'd2;
            rx_thr    <= 5'd1;
            tx_thr    <= 5'd0;
            int_ena   <= 6'd0;
            st_ovf    <= 1'b0;
            st_frm    <= 1'b0;
            st_par    <= 1'b0;
            st_txdone <= 1'b0;
        end else begin
            if (wr && a == R_CONF) begin
                tx_en    <= pwdata[0];
                rx_en    <= pwdata[1];
                par_en   <= pwdata[2];
                par_odd  <= pwdata[3];
                stop2    <= pwdata[4];
                loopback <= pwdata[5];
            end
            if (wr && a == R_CLKDIV) begin
                div_int  <= (pwdata[15:4] == 12'd0) ? 12'd1 : pwdata[15:4];
                div_frac <= pwdata[3:0];
            end
            if (wr && a == R_INTENA) int_ena <= pwdata[5:0];
            if (wr && a == R_THR) begin
                rx_thr <= pwdata[4:0];
                tx_thr <= pwdata[12:8];
            end
            if (wr && a == R_INTCLR) begin
                if (pwdata[2]) st_ovf    <= 1'b0;
                if (pwdata[3]) st_frm    <= 1'b0;
                if (pwdata[4]) st_par    <= 1'b0;
                if (pwdata[5]) st_txdone <= 1'b0;
            end
            if (rx_ovf_ev)  st_ovf    <= 1'b1;
            if (rx_frm_ev)  st_frm    <= 1'b1;
            if (rx_par_ev)  st_par    <= 1'b1;
            if (tx_done_ev) st_txdone <= 1'b1;
        end
    end

    always @(*) begin
        case (a)
            R_DATA:   prdata = {24'd0, rx_head};
            R_STATUS: prdata = {11'd0, rx_cnt, 3'd0, tx_cnt, 3'd0,
                                tx_busy | ~tx_empty, rx_full, rx_empty, tx_empty, tx_full};
            R_CONF:   prdata = {26'd0, loopback, stop2, par_odd, par_en, rx_en, tx_en};
            R_CLKDIV: prdata = {16'd0, div_int, div_frac};
            R_INTRAW: prdata = {26'd0, int_raw};
            R_INTENA: prdata = {26'd0, int_ena};
            R_INTST:  prdata = {26'd0, int_st};
            R_THR:    prdata = {19'd0, tx_thr, 3'd0, rx_thr};
            default:  prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
