// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_gpio.v
// Desc : GPIO (W1TS/W1TC registers, per-pin interrupts, open-drain) + GPIO matrix
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module av32_gpio #(
    parameter NPIN = 22,
    parameter NOUT = 16,
    parameter NIN  = 8
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire            psel,
    input  wire            penable,
    input  wire            pwrite,
    input  wire [11:0]     paddr,
    input  wire [31:0]     pwdata,
    output reg  [31:0]     prdata,
    input  wire [NPIN-1:0] pad_in,
    output wire [NPIN-1:0] pad_out,
    output wire [NPIN-1:0] pad_oe,
    input  wire [NOUT-1:0] sig_out,
    input  wire [NOUT-1:0] sig_oe,
    output wire [NIN-1:0]  sig_in,
    output wire            irq
);

    reg  [NPIN-1:0] out_r, ena_r, status_r, pin_q;
    reg  [2:0]      int_type [0:NPIN-1];
    reg             pad_drv  [0:NPIN-1];
    reg  [5:0]      out_sel  [0:NPIN-1];
    reg             out_inv  [0:NPIN-1];
    reg             oe_sel   [0:NPIN-1];
    reg  [5:0]      in_sel   [0:NIN-1];
    reg             in_inv   [0:NIN-1];

    wire [NPIN-1:0] pin_in;
    av32_sync2 #(.WIDTH(NPIN)) u_sync (.clk(clk), .rst_n(rst_n), .d(pad_in), .q(pin_in));

    wire       wr   = psel & penable & pwrite;
    wire [3:0] bank = paddr[11:8];
    wire [5:0] idx  = paddr[7:2];
    localparam PW = $clog2(NPIN);
    localparam IW = $clog2(NIN);
    wire [PW-1:0] pidx = idx[PW-1:0];
    wire [IW-1:0] sidx = idx[IW-1:0];

    // ------------------------------------------------------------------ output matrix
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
    genvar k;
    generate
        for (k = 0; k < NIN; k = k + 1) begin : g_in
            wire [5:0] s = in_sel[k];
            wire       v = (s == 6'd63) ? 1'b1 : ((s < NPIN) ? pin_in[s[PW-1:0]] : 1'b0);
            assign sig_in[k] = v ^ in_inv[k];
        end
    endgenerate

    // ------------------------------------------------------------------ pin interrupts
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

    assign irq = |status_r;

    // ------------------------------------------------------------------ registers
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
        end else begin
            pin_q    <= pin_in;
            status_r <= (status_r & ~((wr && bank == 4'h0 && idx == 6'd8) ? pwdata[NPIN-1:0]
                                                                          : {NPIN{1'b0}})) | ev;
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
