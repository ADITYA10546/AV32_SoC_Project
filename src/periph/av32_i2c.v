//@ File banner: the I2C master, the two-wire bus used by most sensors (IMUs, barometers, EEPROMs).
//@ It works one byte-command at a time, in the style of the widely used OpenCores I2C master,
//@ and supports repeated START, ACK/NACK control and clock stretching.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_i2c.v
// Desc : I2C master: START / WRITE / READ / STOP commands, clock stretching,
//        open-drain outputs (drive-low enables), completion interrupt
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_i2c (
    input  wire        clk,
    input  wire        rst_n,
//@ APB slave interface.
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
//@ Bus pins. I2C is open-drain: devices only ever pull a line low, and an external resistor
//@ pulls it high. So the outputs are "pull low" enables: the GPIO matrix drives 0 when enabled
//@ and floats otherwise. The inputs read the real line levels, which also reveals a slave that
//@ stretches the clock.
    output wire        scl_lo,
    output wire        sda_lo,
    input  wire        scl_in,
    input  wire        sda_in,
    output wire        irq
);

//@ Register map: CLKDIV 0x00, CTRL 0x04, TXDATA 0x08, RXDATA 0x0C, CMD 0x10, STATUS 0x14,
//@ INT_ENA 0x18, INT_CLR 0x1C.
    localparam [2:0] R_CLKDIV = 3'd0, R_CTRL = 3'd1, R_TX = 3'd2, R_RX = 3'd3,
                     R_CMD = 3'd4, R_STATUS = 3'd5, R_INTENA = 3'd6, R_INTCLR = 3'd7;
    wire       wr = psel & penable & pwrite;
    wire [2:0] a  = paddr[4:2];

//@ Configuration and data registers. clkdiv: quarter SCL period in clocks minus 1, so for
//@ 100 kHz at 50 MHz use 124. en: block enable. txd/rxd: data bytes. Latched command bits: do a
//@ START, a STOP, a WRITE, a READ, and send NACK after the read. nack_rx: the slave did not
//@ acknowledge. done: the command finished (interrupt source).
    reg [15:0] clkdiv;
    reg        en, int_ena, done;
    reg [7:0]  txd, rxd;
    reg        c_sta, c_sto, c_wr, c_rd, c_nack;
    reg        nack_rx;

//@ Sequencer state. seq: what is being generated. ph: phase within it (each bit or condition is
//@ four quarter-periods). qcnt: quarter-period timer. bitn: bit 0..8 of a byte (8 = ACK slot).
//@ sh: shift register. scl_l/sda_l: registered pull-low outputs, so the pins never glitch.
    localparam [1:0] Q_IDLE = 2'd0, Q_START = 2'd1, Q_BIT = 2'd2, Q_STOP = 2'd3;
    reg [1:0]  seq, ph;
    reg [15:0] qcnt;
    reg [3:0]  bitn;
    reg [7:0]  sh;
    reg        scl_l, sda_l;
    assign scl_lo = scl_l;
    assign sda_lo = sda_l;
    assign irq    = done & int_ena;

//@ Minimum quarter period of 4 clocks, because the input synchronizers add about 3 clocks of
//@ delay. Each phase is a wait followed by an action at its end. Phase 2 is the time right after
//@ SCL has been released at the end of phase 1. It also waits until SCL really reads high.
//@ That is clock stretching: a slow slave holds SCL low, and the master waits.
    wire [15:0] qp    = (clkdiv < 16'd3) ? 16'd3 : clkdiv;
    wire        q_end = (qcnt == 16'd0) & ((ph != 2'd2) | scl_in);
//@ Bit to send in the current slot. For a write: data bits MSB first, then release SDA (1) so the
//@ slave can ACK. For a read: release SDA for the data bits, then drive the ACK (0) or NACK (1).
    wire        bit_out = c_wr ? ((bitn == 4'd8) ? 1'b1 : sh[7])
                               : ((bitn == 4'd8) ? c_nack : 1'b1);

//@ Command sequencer, reset branch: idle bus (both lines released), nothing pending.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            seq     <= Q_IDLE;
            ph      <= 2'd0;
            qcnt    <= 16'd0;
            bitn    <= 4'd0;
            sh      <= 8'd0;
            scl_l   <= 1'b0;
            sda_l   <= 1'b0;
            rxd     <= 8'd0;
            nack_rx <= 1'b0;
            done    <= 1'b0;
            c_sta   <= 1'b0;
            c_sto   <= 1'b0;
            c_wr    <= 1'b0;
            c_rd    <= 1'b0;
            c_nack  <= 1'b0;
//@ Accepting a command (only while idle and enabled). Latch the requested actions and start with
//@ START, or with the data byte, or with STOP. A write to INT_CLR clears the done flag.
        end else begin
            if (wr && a == R_INTCLR && pwdata[0]) done <= 1'b0;
            if (seq == Q_IDLE) begin
                if (wr && a == R_CMD && en && (pwdata[3:0] != 4'd0)) begin
                    c_sta  <= pwdata[0];
                    c_sto  <= pwdata[1];
                    c_wr   <= pwdata[2];
                    c_rd   <= pwdata[3];
                    c_nack <= pwdata[4];
                    done   <= 1'b0;
                    sh     <= txd;
                    bitn   <= 4'd0;
                    ph     <= 2'd0;
                    qcnt   <= qp;
                    seq    <= pwdata[0] ? Q_START : ((pwdata[2] | pwdata[3]) ? Q_BIT : Q_STOP);
                end
//@ Running: count down the quarter period, and at its end advance the phase.
            end else if (!q_end) begin
                if (qcnt != 16'd0) qcnt <= qcnt - 16'd1;
            end else begin
                qcnt <= qp;
                ph   <= ph + 2'd1;
                case (seq)
//@ START (also a repeated START). End of ph0: release SDA. End of ph1: release SCL (bus
//@ high-high). End of ph2: pull SDA low while SCL is high, which is the START condition. End of
//@ ph3: pull SCL low, ready for the first bit. Then go to the byte transfer if one was requested, else to STOP or finish.
                    Q_START: begin
                        case (ph)
                            2'd0: sda_l <= 1'b0;
                            2'd1: scl_l <= 1'b0;
                            2'd2: sda_l <= 1'b1;
                            default: begin
                                scl_l <= 1'b1;
                                ph    <= 2'd0;
                                seq   <= (c_wr | c_rd) ? Q_BIT : (c_sto ? Q_STOP : Q_IDLE);
                                if (!(c_wr | c_rd | c_sto)) done <= 1'b1;
                            end
                        endcase
                    end
//@ One bit = four phases. End of ph0: SCL low, put the bit on SDA (data may only change while
//@ SCL is low). End of ph1: release SCL. End of ph2 (SCL confirmed high for a quarter period):
//@ sample SDA, which is the ACK bit (slot 8) for writes or a data bit for reads. End of ph3: pull
//@ SCL low. After nine bits the byte is
//@ done: store the read data, then STOP or finish while still holding SCL low.
                    Q_BIT: begin
                        case (ph)
                            2'd0: begin
                                scl_l <= 1'b1;
                                sda_l <= ~bit_out;
                            end
                            2'd1: scl_l <= 1'b0;
                            //@ End of ph2: SCL has been high for a full quarter period (after any stretching), so SDA is
                            //@ stable. For a write, slot 8 is the slave's ACK (0) or NACK (1). For a read, slots 0-7 shift
                            //@ the data bit in, MSB first. During a write, shifting in our own bit is harmless.
                            2'd2: begin
                                if (bitn == 4'd8) begin
                                    if (c_wr) nack_rx <= sda_in;
                                end else begin
                                    sh <= {sh[6:0], sda_in};
                                end
                            end
                            //@ End of ph3: pull SCL low, ending this bit. After slot 8 the byte is complete: latch the
                            //@ received byte (read), then continue with STOP or report done, keeping SCL low so the bus
                            //@ stays owned. Otherwise move on to the next bit slot.
                            default: begin
                                scl_l <= 1'b1;
                                ph    <= 2'd0;
                                if (bitn == 4'd8) begin
                                    if (c_rd) rxd <= sh;
                                    bitn <= 4'd0;
                                    seq  <= c_sto ? Q_STOP : Q_IDLE;
                                    if (!c_sto) done <= 1'b1;
                                end else begin
                                    bitn <= bitn + 4'd1;
                                end
                            end
                        endcase
                    end
//@ STOP. End of ph0: SCL low, SDA low. End of ph1: release SCL. End of ph2: release SDA while
//@ SCL is high, which is the STOP condition and frees the bus. End of ph3: bus-free time
//@ over, finish.
                    default: begin
                        case (ph)
                            2'd0: begin
                                scl_l <= 1'b1;
                                sda_l <= 1'b1;
                            end
                            2'd1: scl_l <= 1'b0;
                            2'd2: sda_l <= 1'b0;
                            default: begin
                                ph   <= 2'd0;
                                seq  <= Q_IDLE;
                                done <= 1'b1;
                            end
                        endcase
                    end
                endcase
            end
        end
    end

//@ Plain configuration registers: clock divider (reset 124 = 100 kHz at 50 MHz), enable,
//@ interrupt enable and transmit byte.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clkdiv  <= 16'd124;
            en      <= 1'b0;
            int_ena <= 1'b0;
            txd     <= 8'd0;
        end else if (wr) begin
            case (a)
                R_CLKDIV: clkdiv  <= pwdata[15:0];
                R_CTRL:   en      <= pwdata[0];
                R_TX:     txd     <= pwdata[7:0];
                R_INTENA: int_ena <= pwdata[0];
                default:  ;
            endcase
        end
    end

//@ Read multiplexer. STATUS: [0] busy, [1] NACK received, [2] done, [3] SCL level, [4] SDA level.
//@ The line levels let firmware detect a stuck bus.
    always @(*) begin
        case (a)
            R_CLKDIV: prdata = {16'd0, clkdiv};
            R_CTRL:   prdata = {31'd0, en};
            R_TX:     prdata = {24'd0, txd};
            R_RX:     prdata = {24'd0, rxd};
            R_STATUS: prdata = {27'd0, sda_in, scl_in, done, nack_rx, (seq != Q_IDLE)};
            R_INTENA: prdata = {31'd0, int_ena};
            default:  prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
