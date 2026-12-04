//@ File banner: the UART (universal asynchronous receiver/transmitter). It is the serial console
//@ of the chip, the equivalent of ESP32 UART0 that prints boot messages. AV32 has two of them.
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
//@ APB slave interface.
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
//@ Serial lines (rxd arrives already synchronized by the GPIO matrix) and the interrupt.
    input  wire        rxd,
    output wire        txd,
    output wire        irq
);

//@ Register offsets (word index = offset / 4). DATA 0x00, STATUS 0x04, CONF 0x08, CLKDIV 0x0C,
//@ INT_RAW 0x10, INT_ENA 0x14, INT_ST 0x18, INT_CLR 0x1C, FIFO_THR 0x20.
    localparam [3:0] R_DATA = 4'd0, R_STATUS = 4'd1, R_CONF = 4'd2, R_CLKDIV = 4'd3,
                     R_INTRAW = 4'd4, R_INTENA = 4'd5, R_INTST = 4'd6, R_INTCLR = 4'd7,
                     R_THR = 4'd8;

//@ APB strobes: write and read happen in the ACCESS cycle. "a" is the word index.
    wire       wr = psel & penable & pwrite;
    wire       rd = psel & penable & ~pwrite;
    wire [3:0] a  = paddr[5:2];

//@ Configuration registers. CONF bits: [0] TX enable, [1] RX enable, [2] parity enable,
//@ [3] odd parity, [4] two stop bits, [5] internal loopback. CLKDIV is 12.4 fixed point:
//@ integer part div_int, fraction div_frac in sixteenths. Thresholds set when the FIFO
//@ interrupts fire. int_ena masks interrupts. Sticky error/event flags: overflow, framing
//@ error, parity error, TX done.
    reg        tx_en, rx_en, par_en, par_odd, stop2, loopback;
    reg [11:0] div_int;
    reg [3:0]  div_frac;
    reg [4:0]  rx_thr, tx_thr;
    reg [5:0]  int_ena;
    reg        st_ovf, st_frm, st_par, st_txdone;

    // ------------------------------------------------------------------ FIFOs
//@ Two 16 x 8-bit FIFOs from the common library. The CPU pushes TX bytes by writing DATA and
//@ pops RX bytes by reading DATA. Software can flush either FIFO through CONF bits 6 and 7.
    wire       tx_empty, tx_full, rx_empty, rx_full;
    wire [4:0] tx_cnt, rx_cnt;
    wire [7:0] tx_head, rx_head;
    reg        tx_pop, rx_push;
    reg  [7:0] rx_byte;
    wire       tx_clr = wr & (a == R_CONF) & pwdata[6];
    wire       rx_clr = wr & (a == R_CONF) & pwdata[7];

//@ TX FIFO instance: written by the APB DATA register, read by the transmit shift register.
    av32_sync_fifo #(.WIDTH(8), .DEPTH(16)) u_txf (
        .clk(clk), .rst_n(rst_n), .clr(tx_clr),
        .push(wr & (a == R_DATA)), .wdata(pwdata[7:0]),
        .pop(tx_pop), .rdata(tx_head), .empty(tx_empty), .full(tx_full), .count(tx_cnt)
    );
//@ RX FIFO instance: written by the receiver, read through the APB DATA register.
    av32_sync_fifo #(.WIDTH(8), .DEPTH(16)) u_rxf (
        .clk(clk), .rst_n(rst_n), .clr(rx_clr),
        .push(rx_push), .wdata(rx_byte),
        .pop(rd & (a == R_DATA)), .rdata(rx_head), .empty(rx_empty), .full(rx_full),
        .count(rx_cnt)
    );

    // ------------------------------------------------------------------ baud generator
//@ Fractional baud generator, producing "tick" 16 times per bit (16x oversampling). Each tick
//@ period is div_int clocks, but whenever the 4-bit fraction accumulator overflows the period is
//@ one clock longer. On average the period is div_int + div_frac/16. The same technique as the
//@ ESP32 UART_CLKDIV register makes standard baud rates accurate from any system clock.
//@ Example at 50 MHz and 115200 baud: 50e6 / (16 x 115200) = 27.13, so CLKDIV = 27 + 2/16.
    reg  [11:0] bcnt;
    reg  [3:0]  facc;
    reg         tick;
    wire [4:0]  fsum = {1'b0, facc} + {1'b0, div_frac};
    //@ Baud counter process. When bcnt reaches 0, emit a one-cycle tick, update the fraction
    //@ accumulator and reload with div_int - 1, plus one extra clock if the fraction overflowed.
    //@ Otherwise count down.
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
//@ Transmitter state. tx_sh is the frame shift register, sent LSB first. tx_bits counts the bits
//@ left in the frame. tx_tcnt counts the 16 ticks of each bit. tx_busy marks a frame in
//@ progress. The idle line is high (the UART "mark" state).
    reg [11:0] tx_sh;
    reg [3:0]  tx_bits, tx_tcnt;
    reg        tx_busy;
    assign txd = tx_busy ? tx_sh[0] : 1'b1;

//@ Frame builder. Bit 0 = start (0), bits 1-8 = data LSB first, bit 9 = parity (or a 1, which
//@ simply acts as the first stop bit when parity is off), then stop bits (1). The frame length is
//@ 10 bits, plus 1 with parity and plus 1 with two stop bits. Even parity makes the total
//@ number of ones even, and odd parity inverts that.
    wire       par_bit = (^tx_head) ^ par_odd;
    wire [3:0] nbits   = 4'd10 + {3'd0, par_en} + {3'd0, stop2};
    wire [11:0] frame  = {2'b11, (par_en ? par_bit : 1'b1), tx_head, 1'b0};

//@ Transmit FSM, overview: when idle with data waiting, load a frame and pop the FIFO. While
//@ busy, every 16th tick shifts to the next bit, and after the last bit the line returns to idle
//@ (TX_DONE if the FIFO is empty). These lines declare the one-cycle done event and give the
//@ reset values: line idle-high (all ones), counters cleared, not busy.
    reg tx_done_ev;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_sh      <= 12'hFFF;
            tx_bits    <= 4'd0;
            tx_tcnt    <= 4'd0;
            tx_busy    <= 1'b0;
            tx_pop     <= 1'b0;
            tx_done_ev <= 1'b0;
        //@ Normal operation. tx_pop and tx_done_ev are one-cycle pulses, so they default to 0 every
        //@ cycle. When idle, a waiting byte is framed into tx_sh, the bit counter is loaded, the line
        //@ goes busy, and the FIFO is popped (the !tx_pop guard prevents a double load in the pop
        //@ cycle).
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
            //@ While busy: count 16 ticks per bit. On the 16th, shift the frame right (a 1 enters at the
            //@ top, so the line idles high afterwards) and count the bit down. When the last bit is done,
            //@ release the line and raise TX_DONE if nothing else is queued.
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
//@ Receiver input: the RX pin, or our own TX line in loopback mode (handy for self-test).
//@ rx_prev detects the falling edge of a start bit.
    wire       rx_in = loopback ? txd : rxd;
    reg        rx_prev, rx_busy;
    reg [3:0]  rx_tcnt, rx_bitn;
    reg [2:0]  rx_smp;
    reg [7:0]  rx_sh;
    reg        rx_ovf_ev, rx_frm_ev, rx_par_ev;
//@ Majority vote of the three samples taken around mid-bit (ticks 7, 8, 9). A single noise
//@ spike cannot corrupt a bit, which is the noise filtering industrial UARTs use. The stop bit
//@ position depends on whether a parity bit is present.
    wire       maj      = (rx_smp[0] & rx_smp[1]) | (rx_smp[1] & rx_smp[2]) |
                          (rx_smp[0] & rx_smp[2]);
    wire [3:0] stop_idx = par_en ? 4'd10 : 4'd9;

//@ Receive FSM, part 1: reset, plus the start-bit detector. A high-to-low transition while
//@ idle begins a frame. The tick counter is cleared so that the samples fall near the middle
//@ of each bit.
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
        //@ Normal operation. Remember the previous line level and clear the one-cycle event pulses.
        //@ While idle, a falling edge (previous = 1, now = 0) with RX enabled is a possible start bit:
        //@ become busy and restart the tick and bit counters.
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
//@ Part 2: on each tick, count, and collect samples at ticks 7-9. At tick 10 the voted bit is
//@ known. Start bit: if it reads 1, it was a glitch, so abort (false-start rejection). Data
//@ bits: shift in LSB first. Parity bit: compare it with the received data. Stop bit: finish at
//@ mid-bit (half a bit early, so the next start edge can never be missed). Check the framing,
//@ then push the byte, or flag overflow if the FIFO is full. Every 16 ticks the bit index
//@ advances.
            end else if (tick) begin
                rx_tcnt <= rx_tcnt + 4'd1;
                if (rx_tcnt >= 4'd7 && rx_tcnt <= 4'd9) rx_smp <= {rx_smp[1:0], rx_in};
                //@ Tick 10: the three samples are in, so the majority-voted bit is final. Bit 0: start bit,
                //@ abort if it reads 1 (noise). Bits 1-8: data, shifted in from the top (LSB arrives first).
                //@ Bit 9 with parity enabled: parity check. Stop bit: framing check, then deliver the byte.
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
                //@ Every 16th tick the next bit begins.
                if (rx_tcnt == 4'd15) rx_bitn <= rx_bitn + 4'd1;
            end
        end
    end

    // ------------------------------------------------------------------ registers / interrupts
//@ Interrupt sources. RAW[0]: the RX FIFO holds at least rx_thr bytes (data available).
//@ RAW[1]: the TX FIFO holds at most tx_thr bytes (room to refill). RAW[2..5]: sticky RX
//@ overflow, framing error, parity error and TX done. Software sees RAW & ENA in INT_ST, and the
//@ irq output is their OR.
    wire [5:0] int_raw = {st_txdone, st_par, st_frm, st_ovf,
                          (tx_cnt <= tx_thr), (rx_cnt >= rx_thr) & ~rx_empty};
    wire [5:0] int_st  = int_raw & int_ena;
    assign irq = |int_st;

//@ Configuration register reset values: TX/RX enabled, 8N1, CLKDIV = 27 + 2/16 (115200 baud at
//@ 50 MHz), RX threshold 1 and TX threshold 0. A freshly reset UART can print immediately,
//@ just like an ESP32 ROM console.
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
//@ Register writes. A CLKDIV integer part of 0 is forced to 1 so the baud generator can never
//@ stop. Sticky flags are set by their event pulses and cleared by writing 1 to INT_CLR. The
//@ event is listed after the clear, so it wins if both happen in the same cycle.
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
            //@ Interrupt enables, FIFO thresholds, and INT_CLR (write 1 to clear a sticky flag).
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
            //@ Event pulses set the sticky flags. They come after the clear, so an event in the same
            //@ cycle as a clear is not lost.
            if (rx_ovf_ev)  st_ovf    <= 1'b1;
            if (rx_frm_ev)  st_frm    <= 1'b1;
            if (rx_par_ev)  st_par    <= 1'b1;
            if (tx_done_ev) st_txdone <= 1'b1;
        end
    end

//@ Read multiplexer. DATA returns the RX FIFO head (the read also pops it). STATUS packs
//@ TX full/empty, RX empty/full, busy and both FIFO counts, so a driver can poll in one read.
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
