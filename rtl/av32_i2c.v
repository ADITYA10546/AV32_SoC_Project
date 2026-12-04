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
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output wire        scl_lo,
    output wire        sda_lo,
    input  wire        scl_in,
    input  wire        sda_in,
    output wire        irq
);

    localparam [2:0] R_CLKDIV = 3'd0, R_CTRL = 3'd1, R_TX = 3'd2, R_RX = 3'd3,
                     R_CMD = 3'd4, R_STATUS = 3'd5, R_INTENA = 3'd6, R_INTCLR = 3'd7;
    wire       wr = psel & penable & pwrite;
    wire [2:0] a  = paddr[4:2];

    reg [15:0] clkdiv;
    reg        en, int_ena, done;
    reg [7:0]  txd, rxd;
    reg        c_sta, c_sto, c_wr, c_rd, c_nack;
    reg        nack_rx;

    localparam [1:0] Q_IDLE = 2'd0, Q_START = 2'd1, Q_BIT = 2'd2, Q_STOP = 2'd3;
    reg [1:0]  seq, ph;
    reg [15:0] qcnt;
    reg [3:0]  bitn;
    reg [7:0]  sh;
    reg        scl_l, sda_l;
    assign scl_lo = scl_l;
    assign sda_lo = sda_l;
    assign irq    = done & int_ena;

    wire [15:0] qp    = (clkdiv < 16'd3) ? 16'd3 : clkdiv;
    wire        q_end = (qcnt == 16'd0) & ((ph != 2'd2) | scl_in);
    wire        bit_out = c_wr ? ((bitn == 4'd8) ? 1'b1 : sh[7])
                               : ((bitn == 4'd8) ? c_nack : 1'b1);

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
            end else if (!q_end) begin
                if (qcnt != 16'd0) qcnt <= qcnt - 16'd1;
            end else begin
                qcnt <= qp;
                ph   <= ph + 2'd1;
                case (seq)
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
                    Q_BIT: begin
                        case (ph)
                            2'd0: begin
                                scl_l <= 1'b1;
                                sda_l <= ~bit_out;
                            end
                            2'd1: scl_l <= 1'b0;
                            2'd2: begin
                                if (bitn == 4'd8) begin
                                    if (c_wr) nack_rx <= sda_in;
                                end else begin
                                    sh <= {sh[6:0], sda_in};
                                end
                            end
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
