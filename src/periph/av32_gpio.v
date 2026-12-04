//@ File banner: GPIO controller with an ESP32-style "GPIO matrix". As on an ESP32, any
//@ peripheral signal (UART TX, SPI clock, PWM channel...) can be routed to any pin, and any pin
//@ can feed any peripheral input. This is the feature that makes ESP32 boards so flexible to
//@ lay out.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_gpio.v
// Desc : GPIO (W1TS/W1TC registers, per-pin interrupts, open-drain) + GPIO matrix
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ NPIN: number of pads (22, like the ESP32-C3's GPIO0-21). NOUT: number of peripheral output
//@ signals the matrix can route to pins. NIN: number of peripheral input signals the matrix can
//@ feed from pins.
module av32_gpio #(
    parameter NPIN = 22,
    parameter NOUT = 16,
    parameter NIN  = 8
) (
    input  wire            clk,
    input  wire            rst_n,
//@ APB slave interface (zero wait states). paddr is the offset inside the 4 KB window.
    input  wire            psel,
    input  wire            penable,
    input  wire            pwrite,
    input  wire [11:0]     paddr,
    input  wire [31:0]     pwdata,
    output reg  [31:0]     prdata,
//@ Pad side: raw (asynchronous) pin inputs, and the output value plus output enable per pin.
//@ Tri-state buffers live in the pad ring (av32_chip), never inside the core logic. That is
//@ standard ASIC practice and keeps the core fully synchronous.
    input  wire [NPIN-1:0] pad_in,
    output wire [NPIN-1:0] pad_out,
    output wire [NPIN-1:0] pad_oe,
//@ Matrix, peripheral side: output values and output enables from the peripherals, routed
//@ inputs to them, and the GPIO interrupt line.
    input  wire [NOUT-1:0] sig_out,
    input  wire [NOUT-1:0] sig_oe,
    output wire [NIN-1:0]  sig_in,
    output wire            irq
);

//@ Register state. out_r: GPIO_OUT, the output levels for pins in plain GPIO mode. ena_r:
//@ GPIO_ENABLE, the output enables. status_r: latched per-pin interrupt flags. pin_q: last
//@ cycle's synchronized input, used for edge detection.
    reg  [NPIN-1:0] out_r, ena_r, status_r, pin_q;
//@ Per-pin and per-signal configuration arrays. int_type: interrupt type, using ESP32 encoding
//@ (0 off, 1 rising, 2 falling, 3 any edge, 4 low level, 5 high level). pad_drv: 1 = open drain.
//@ out_sel/out_inv/oe_sel: what drives each pin (FUNCn_OUT_SEL). in_sel/in_inv: which pin feeds
//@ each peripheral input (FUNCy_IN_SEL).
    reg  [2:0]      int_type [0:NPIN-1];
    reg             pad_drv  [0:NPIN-1];
    reg  [5:0]      out_sel  [0:NPIN-1];
    reg             out_inv  [0:NPIN-1];
    reg             oe_sel   [0:NPIN-1];
    reg  [5:0]      in_sel   [0:NIN-1];
    reg             in_inv   [0:NIN-1];

//@ All pad inputs pass through the 2-flip-flop synchronizer once, here. Every user (IN register,
//@ interrupt logic, peripherals behind the matrix) therefore sees clean, synchronous signals.
    wire [NPIN-1:0] pin_in;
    av32_sync2 #(.WIDTH(NPIN)) u_sync (.clk(clk), .rst_n(rst_n), .d(pad_in), .q(pin_in));

//@ APB decode. Writes happen in the ACCESS cycle (PSEL & PENABLE & PWRITE). The address is split
//@ into a bank (paddr[11:8]: 0 = main registers, 1 = PIN config, 2 = output matrix, 3 = input
//@ matrix) and a word index inside the bank (paddr[7:2]).
    wire       wr   = psel & penable & pwrite;
    wire [3:0] bank = paddr[11:8];
    wire [5:0] idx  = paddr[7:2];
//@ Exact-width array indexes. PW and IW are the index widths of the pin and input-signal arrays.
//@ Using pidx/sidx (already range-checked against NPIN/NIN) keeps the code lint-clean, with no
//@ silent truncation.
    localparam PW = $clog2(NPIN);
    localparam IW = $clog2(NIN);
    wire [PW-1:0] pidx = idx[PW-1:0];
    wire [IW-1:0] sidx = idx[IW-1:0];

    // ------------------------------------------------------------------ output matrix
//@ Output matrix, one copy per pin (generate loop). If OUT_SEL holds a valid signal number, the
//@ pin is driven by that peripheral signal, otherwise (value 63) by GPIO_OUT. The output can be
//@ inverted. The enable comes either from GPIO_ENABLE (OE_SEL = 1, or GPIO mode) or from the
//@ peripheral itself. That lets I2C open-drain drivers control their own enable. With
//@ PAD_DRIVER = 1 (open drain) the pad drives only a low level and floats for a high level.
    genvar n;
    generate
        for (n = 0; n < NPIN; n = n + 1) begin : g_out
            wire [5:0] sel    = out_sel[n];
            wire       periph = (sel < NOUT);
            wire       val    = (periph ? sig_out[sel[3:0]] : out_r[n]) ^ out_inv[n];
            wire       oe     = (oe_sel[n] | ~periph) ? ena_r[n] : sig_oe[sel[3:0]];
            assign pad_out[n] = val;
            assign pad_oe[n]  = pad_drv[n] ? (oe & ~val) : oe;
        end
    endgenerate

    // ------------------------------------------------------------------ input matrix
//@ Input matrix, one copy per peripheral input. IN_SEL picks a pin (0..NPIN-1), or a constant:
//@ 63 = always 1 (the reset default, so idle-high inputs like UART RX and I2C see an idle bus)
//@ and any other value = 0. The result can be inverted.
    genvar k;
    generate
        for (k = 0; k < NIN; k = k + 1) begin : g_in
            wire [5:0] s = in_sel[k];
            wire       v = (s == 6'd63) ? 1'b1 : ((s < NPIN) ? pin_in[s[PW-1:0]] : 1'b0);
            assign sig_in[k] = v ^ in_inv[k];
        end
    endgenerate

    // ------------------------------------------------------------------ pin interrupts
//@ Interrupt event detection per pin, using the selected type. Edges compare this cycle's
//@ synchronized value with last cycle's. Level types assert continuously while the level is
//@ present.
    reg [NPIN-1:0] ev;
    integer i;
    always @(*) begin
        for (i = 0; i < NPIN; i = i + 1) begin
            case (int_type[i])
                3'd1:    ev[i] = pin_in[i] & ~pin_q[i];
                3'd2:    ev[i] = ~pin_in[i] & pin_q[i];
                3'd3:    ev[i] = pin_in[i] ^ pin_q[i];
                3'd4:    ev[i] = ~pin_in[i];
                3'd5:    ev[i] = pin_in[i];
                default: ev[i] = 1'b0;
            endcase
        end
    end

//@ One interrupt line goes to the interrupt controller when any pin flag is set. Software reads
//@ GPIO_STATUS to find which pins.
    assign irq = |status_r;

    // ------------------------------------------------------------------ registers
//@ Register block reset values: outputs low and disabled, no interrupts, every pin in plain
//@ GPIO mode (OUT_SEL = 63), and every peripheral input tied to constant 1 (IN_SEL = 63).
    integer r;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_r    <= {NPIN{1'b0}};
            ena_r    <= {NPIN{1'b0}};
            status_r <= {NPIN{1'b0}};
            pin_q    <= {NPIN{1'b0}};
            for (r = 0; r < NPIN; r = r + 1) begin
                int_type[r] <= 3'd0;
                pad_drv[r]  <= 1'b0;
                out_sel[r]  <= 6'd63;
                out_inv[r]  <= 1'b0;
                oe_sel[r]   <= 1'b0;
            end
            for (r = 0; r < NIN; r = r + 1) begin
                in_sel[r] <= 6'd63;
                in_inv[r] <= 1'b0;
            end
//@ Every cycle: remember the input for edge detection and OR new events into the status. When
//@ software clears a flag in the same cycle as a new event, the event wins (the clear is written
//@ in the same assignment, before the OR), so no interrupt can ever be lost.
        end else begin
            pin_q    <= pin_in;
            status_r <= (status_r & ~((wr && bank == 4'h0 && idx == 6'd8) ? pwdata[NPIN-1:0]
                                                                          : {NPIN{1'b0}})) | ev;
//@ Main-bank writes. W1TS/W1TC (write-1-to-set / write-1-to-clear) change only the bits written
//@ as 1, exactly like the ESP32's GPIO_OUT_W1TS_REG. Different tasks or interrupt handlers can
//@ therefore flip their own pins without a read-modify-write race.
            if (wr && bank == 4'h0) begin
                case (idx)
                    6'd0: out_r <= pwdata[NPIN-1:0];
                    6'd1: out_r <= out_r | pwdata[NPIN-1:0];
                    6'd2: out_r <= out_r & ~pwdata[NPIN-1:0];
                    6'd3: ena_r <= pwdata[NPIN-1:0];
                    6'd4: ena_r <= ena_r | pwdata[NPIN-1:0];
                    6'd5: ena_r <= ena_r & ~pwdata[NPIN-1:0];
                    default: ;
                endcase
            end
//@ Configuration-bank writes: PIN_n (interrupt type, open drain), FUNCn_OUT_SEL (signal, invert,
//@ OE source) and FUNCy_IN_SEL (pin, invert). Out-of-range indexes are ignored.
            if (wr && bank == 4'h1 && idx < NPIN) begin
                int_type[pidx] <= pwdata[2:0];
                pad_drv[pidx]  <= pwdata[3];
            end
            if (wr && bank == 4'h2 && idx < NPIN) begin
                out_sel[pidx] <= pwdata[5:0];
                out_inv[pidx] <= pwdata[6];
                oe_sel[pidx]  <= pwdata[7];
            end
            if (wr && bank == 4'h3 && idx < NIN) begin
                in_sel[sidx] <= pwdata[5:0];
                in_inv[sidx] <= pwdata[6];
            end
        end
    end

//@ APB read multiplexer (combinational, valid during the ACCESS cycle). Bank 0: OUT (0x00),
//@ ENABLE (0x0C), IN (0x18), STATUS (0x1C). Banks 1-3 read back the configuration word of the
//@ addressed pin or signal. Unused addresses read as zero.
    always @(*) begin
        prdata = 32'd0;
        case (bank)
            4'h0: begin
                case (idx)
                    6'd0:    prdata[NPIN-1:0] = out_r;
                    6'd3:    prdata[NPIN-1:0] = ena_r;
                    6'd6:    prdata[NPIN-1:0] = pin_in;
                    6'd7:    prdata[NPIN-1:0] = status_r;
                    default: prdata = 32'd0;
                endcase
            end
            4'h1: if (idx < NPIN) prdata = {28'd0, pad_drv[pidx], int_type[pidx]};
            4'h2: if (idx < NPIN) prdata = {24'd0, oe_sel[pidx], out_inv[pidx], out_sel[pidx]};
            4'h3: if (idx < NIN)  prdata = {25'd0, in_inv[sidx], in_sel[sidx]};
            default: prdata = 32'd0;
        endcase
    end

endmodule

`default_nettype wire
