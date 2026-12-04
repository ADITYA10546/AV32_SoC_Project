//@ File banner: the AV32 system-on-chip top level. This file is the chip's block diagram written
//@ as code. It instantiates the CPU, the two AHB-Lite buses, ROM, SRAM, the APB bridge, all
//@ peripherals, the GPIO matrix, the interrupt controller and the reset logic, and wires them
//@ together.
// =============================================================================
// AV32 : ESP32-C3-class RISC-V SoC
// File : av32_soc.v
// Desc : SoC top: RV32IM core, I/D AHB-Lite buses, 16 KB ROM, 64 KB SRAM, APB
//        peripherals (2x UART, SPI, I2C, GPIO matrix, LEDC, TIMG, SYSTIMER, INTC, SYSCON)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

//@ Chip-level parameters. CLK_HZ is the system clock (reported to software by SYSCON). ROM_FILE
//@ is the boot image loaded into the ROM. SRAM_FILE optionally pre-loads the SRAM (used by tests).
//@ NGPIO is the number of GPIO pads.
module av32_soc #(
    parameter CLK_HZ    = 50000000,
    parameter ROM_FILE  = "av32_rom.hex",
    parameter SRAM_FILE = "",
    parameter NGPIO     = 22
) (
//@ The chip's external interface: one clock, one active-low power-on reset, and 22 GPIO pads
//@ (split into input, output and output-enable; the tri-state pads are in av32_chip). Every
//@ peripheral reaches the outside world through the GPIO matrix, exactly as on an ESP32.
    input  wire             clk,
    input  wire             por_n,
    input  wire [NGPIO-1:0] gpio_in,
    output wire [NGPIO-1:0] gpio_out,
    output wire [NGPIO-1:0] gpio_oe
);

    // =================================================================
    // Memory map (ESP32-C3 style addresses)
    // =================================================================
//@ The memory map. The ROM sits at 0x4000_0000, which is also the reset vector, as in the
//@ ESP32-C3. The 64 KB SRAM sits at 0x3FC8_0000, the ESP32-C3's internal data-RAM address, and
//@ here one SRAM is visible at that same address on both buses. The peripherals sit at
//@ 0x6000_0000 in 4 KB slots. Each MASK keeps the address bits that identify the region.
    localparam [31:0] ROM_BASE = 32'h4000_0000;
    localparam [31:0] ROM_MASK = 32'hFFFF_C000;
    localparam [31:0] RAM_BASE = 32'h3FC8_0000;
    localparam [31:0] RAM_MASK = 32'hFFFF_0000;
    localparam [31:0] APB_BASE = 32'h6000_0000;
    localparam [31:0] APB_MASK = 32'hFFFF_0000;

    // =================================================================
    // Reset generation
    // =================================================================
//@ Reset generator. The external POR, watchdog and software requests produce the synchronized
//@ system reset sys_rst_n, and the reset cause is recorded.
    wire       por_rst_n, sys_rst_n, wdt_rst_req, sw_rst_req;
    wire [2:0] rst_cause;
    wire [7:0] periph_rst;
    av32_rstgen u_rstgen (
        .clk(clk), .por_n(por_n), .wdt_req(wdt_rst_req), .sw_req(sw_rst_req),
        .por_rst_n(por_rst_n), .sys_rst_n(sys_rst_n), .cause(rst_cause)
    );

//@ Per-peripheral resets: the system reset AND-ed with a SYSCON PERIPH_RST bit. Both inputs are
//@ flop outputs in this clock domain, so the reset asserts and releases on clock edges.
    wire rst_uart0_n = sys_rst_n & ~periph_rst[0];
    wire rst_uart1_n = sys_rst_n & ~periph_rst[1];
    wire rst_spi_n   = sys_rst_n & ~periph_rst[2];
    wire rst_i2c_n   = sys_rst_n & ~periph_rst[3];
    wire rst_ledc_n  = sys_rst_n & ~periph_rst[4];
    wire rst_timg_n  = sys_rst_n & ~periph_rst[5];

    // =================================================================
    // CPU core
    // =================================================================
//@ Bus and interrupt wires between the core and the rest of the SoC.
    wire [31:0] i_haddr, i_hrdata;
    wire [1:0]  i_htrans;
    wire        i_hready, i_hresp;
    wire [31:0] d_haddr, d_hwdata, d_hrdata;
    wire [1:0]  d_htrans;
    wire [2:0]  d_hsize;
    wire        d_hwrite, d_hready, d_hresp;
    wire        irq_meip, irq_mtip, irq_msip;
    wire [63:0] mtime;

//@ The RISC-V core instance. Its reset vector is the ROM base.
    av32_core #(.RESET_PC(ROM_BASE), .HART_ID(32'd0)) u_core (
        .clk(clk), .rst_n(sys_rst_n),
        .i_haddr(i_haddr), .i_htrans(i_htrans), .i_hrdata(i_hrdata),
        .i_hready(i_hready), .i_hresp(i_hresp),
        .d_haddr(d_haddr), .d_htrans(d_htrans), .d_hwrite(d_hwrite), .d_hsize(d_hsize),
        .d_hwdata(d_hwdata), .d_hrdata(d_hrdata), .d_hready(d_hready), .d_hresp(d_hresp),
        .irq_external(irq_meip), .irq_timer(irq_mtip), .irq_software(irq_msip),
        .mtime(mtime)
    );

    // =================================================================
    // Instruction bus: ROM port A, SRAM port A
    // =================================================================
//@ Instruction-bus interconnect with two slaves: 0 = ROM and 1 = SRAM (code can run from either).
//@ Anything else gives an instruction access fault through the default slave.
    wire [1:0]  ib_hsel, ib_ready, ib_resp;
    wire [63:0] ib_rdata;
    av32_ahbl_ic #(.NS(2), .BASE({RAM_BASE, ROM_BASE}), .MASK({RAM_MASK, ROM_MASK})) u_ibus (
        .clk(clk), .rst_n(sys_rst_n), .haddr(i_haddr), .htrans(i_htrans),
        .hready(i_hready), .hresp(i_hresp), .hrdata(i_hrdata),
        .hsel(ib_hsel), .s_hrdata(ib_rdata), .s_hreadyout(ib_ready), .s_hresp(ib_resp)
    );

    // =================================================================
    // Data bus: ROM port B, SRAM port B, APB bridge
    // =================================================================
//@ Data-bus interconnect with three slaves: 0 = ROM (read-only constants), 1 = SRAM, 2 = the APB
//@ bridge (all peripherals). The data-bus write signals (HWRITE, HSIZE, HWDATA) go directly from
//@ the core to every slave, because only the selected one acts on them.
    wire [2:0]  db_hsel, db_ready, db_resp;
    wire [95:0] db_rdata;
    av32_ahbl_ic #(.NS(3), .BASE({APB_BASE, RAM_BASE, ROM_BASE}),
                   .MASK({APB_MASK, RAM_MASK, ROM_MASK})) u_dbus (
        .clk(clk), .rst_n(sys_rst_n), .haddr(d_haddr), .htrans(d_htrans),
        .hready(d_hready), .hresp(d_hresp), .hrdata(d_hrdata),
        .hsel(db_hsel), .s_hrdata(db_rdata), .s_hreadyout(db_ready), .s_hresp(db_resp)
    );

    // =================================================================
    // On-chip memories
    // =================================================================
//@ 16 KB boot ROM (WRITABLE = 0) holding the firmware image. Port A goes on the instruction bus
//@ as slave 0 and port B on the data bus as slave 0.
    av32_ahbl_mem #(.SIZE_BYTES(16384), .WRITABLE(0), .INIT_FILE(ROM_FILE)) u_rom (
        .clk(clk), .rst_n(sys_rst_n),
        .a_hsel(ib_hsel[0]), .a_haddr(i_haddr), .a_htrans(i_htrans), .a_hready(i_hready),
        .a_hreadyout(ib_ready[0]), .a_hresp(ib_resp[0]), .a_hrdata(ib_rdata[31:0]),
        .b_hsel(db_hsel[0]), .b_haddr(d_haddr), .b_htrans(d_htrans), .b_hwrite(d_hwrite),
        .b_hsize(d_hsize), .b_hwdata(d_hwdata), .b_hready(d_hready),
        .b_hreadyout(db_ready[0]), .b_hresp(db_resp[0]), .b_hrdata(db_rdata[31:0])
    );

//@ 64 KB SRAM holding data, stack, heap and optionally code. Slave 1 on both buses.
    av32_ahbl_mem #(.SIZE_BYTES(65536), .WRITABLE(1), .INIT_FILE(SRAM_FILE)) u_sram (
        .clk(clk), .rst_n(sys_rst_n),
        .a_hsel(ib_hsel[1]), .a_haddr(i_haddr), .a_htrans(i_htrans), .a_hready(i_hready),
        .a_hreadyout(ib_ready[1]), .a_hresp(ib_resp[1]), .a_hrdata(ib_rdata[63:32]),
        .b_hsel(db_hsel[1]), .b_haddr(d_haddr), .b_htrans(d_htrans), .b_hwrite(d_hwrite),
        .b_hsize(d_hsize), .b_hwdata(d_hwdata), .b_hready(d_hready),
        .b_hreadyout(db_ready[1]), .b_hresp(db_resp[1]), .b_hrdata(db_rdata[63:32])
    );

    // =================================================================
    // AHB -> APB bridge and APB decoder
    // =================================================================
//@ The APB bus wires and the bridge (data-bus slave 2).
    wire [31:0] paddr, pwdata, prdata;
    wire        pwrite, psel, penable, pready, pslverr;
    av32_ahb2apb u_bridge (
        .clk(clk), .rst_n(sys_rst_n),
        .hsel(db_hsel[2]), .haddr(d_haddr), .htrans(d_htrans), .hwrite(d_hwrite),
        .hwdata(d_hwdata), .hready(d_hready),
        .hreadyout(db_ready[2]), .hresp(db_resp[2]), .hrdata(db_rdata[95:64]),
        .paddr(paddr), .pwrite(pwrite), .pwdata(pwdata), .psel(psel), .penable(penable),
        .prdata(prdata), .pready(pready), .pslverr(pslverr)
    );

//@ APB slot decoder with ten peripherals. All AV32 peripherals answer in zero wait states and
//@ never signal errors, so their PREADY/PSLVERR inputs are tied to 1/0 here. Empty slots still
//@ return PSLVERR from inside the decoder.
    localparam NAPB = 10;
    wire [NAPB-1:0]      psel_s;
    wire [32*NAPB-1:0]   prdata_s;
    av32_apb_mux #(.NS(NAPB)) u_apbmux (
        .paddr(paddr), .psel(psel), .psel_s(psel_s), .prdata_s(prdata_s),
        .pready_s({NAPB{1'b1}}), .pslverr_s({NAPB{1'b0}}),
        .prdata(prdata), .pready(pready), .pslverr(pslverr)
    );

    // =================================================================
    // Peripheral interconnect signals
    // =================================================================
//@ Peripheral-side wires: serial lines, SPI and I2C signals, PWM outputs, and every interrupt.
    wire       uart0_txd, uart1_txd, spi_sck, spi_mosi, spi_cs_n, spi_oe;
    wire       i2c_scl_lo, i2c_sda_lo;
    wire [5:0] ledc_pwm;
    wire       irq_uart0, irq_uart1, irq_spi, irq_i2c, irq_gpio, irq_ledc, irq_t0, irq_wdt;

//@ GPIO-matrix signal tables. Output signal numbers: 0 UART0_TXD, 1 UART1_TXD, 2 SPI_SCK,
//@ 3 SPI_MOSI, 4 SPI_CS, 5 I2C_SCL, 6 I2C_SDA, 7-12 LEDC_CH0-5. For I2C the value is always 0 and
//@ the "pull low" signal is used as output enable, which gives true open-drain behaviour on any
//@ pin. Input signal numbers: 0 UART0_RXD, 1 UART1_RXD, 2 SPI_MISO, 3 I2C_SCL, 4 I2C_SDA.
    localparam NOUT = 16;
    localparam NIN  = 8;
    wire [NOUT-1:0] sig_out = {3'b000, ledc_pwm, 1'b0, 1'b0,
                               spi_cs_n, spi_mosi, spi_sck, uart1_txd, uart0_txd};
    wire [NOUT-1:0] sig_oe  = {3'b000, 6'b111111, i2c_sda_lo, i2c_scl_lo,
                               spi_oe, spi_oe, spi_oe, 1'b1, 1'b1};
    wire [NIN-1:0]  sig_in;

    // =================================================================
    // Peripherals (APB slots: base 0x6000_0000 + slot * 0x1000)
    // =================================================================
//@ Slot 0 (0x6000_0000): UART0, the console, at the same address as on the ESP32-C3.
    av32_uart u_uart0 (
        .clk(clk), .rst_n(rst_uart0_n), .psel(psel_s[0]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[0*32 +: 32]),
        .rxd(sig_in[0]), .txd(uart0_txd), .irq(irq_uart0)
    );

//@ Slot 1 (0x6000_1000): UART1.
    av32_uart u_uart1 (
        .clk(clk), .rst_n(rst_uart1_n), .psel(psel_s[1]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[1*32 +: 32]),
        .rxd(sig_in[1]), .txd(uart1_txd), .irq(irq_uart1)
    );

//@ Slot 2 (0x6000_2000): SPI master.
    av32_spi u_spi (
        .clk(clk), .rst_n(rst_spi_n), .psel(psel_s[2]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[2*32 +: 32]),
        .sck(spi_sck), .mosi(spi_mosi), .cs_n(spi_cs_n), .oe(spi_oe), .miso(sig_in[2]),
        .irq(irq_spi)
    );

//@ Slot 3 (0x6000_3000): I2C master.
    av32_i2c u_i2c (
        .clk(clk), .rst_n(rst_i2c_n), .psel(psel_s[3]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[3*32 +: 32]),
        .scl_lo(i2c_scl_lo), .sda_lo(i2c_sda_lo), .scl_in(sig_in[3]), .sda_in(sig_in[4]),
        .irq(irq_i2c)
    );

//@ Slot 4 (0x6000_4000): GPIO and GPIO matrix, at the same address as on the ESP32-C3. It sits
//@ between all the peripherals and the pads.
    av32_gpio #(.NPIN(NGPIO), .NOUT(NOUT), .NIN(NIN)) u_gpio (
        .clk(clk), .rst_n(sys_rst_n), .psel(psel_s[4]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[4*32 +: 32]),
        .pad_in(gpio_in), .pad_out(gpio_out), .pad_oe(gpio_oe),
        .sig_out(sig_out), .sig_oe(sig_oe), .sig_in(sig_in), .irq(irq_gpio)
    );

//@ Slot 5 (0x6000_5000): LEDC PWM controller.
    av32_ledc #(.NCH(6)) u_ledc (
        .clk(clk), .rst_n(rst_ledc_n), .psel(psel_s[5]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[5*32 +: 32]),
        .pwm(ledc_pwm), .irq(irq_ledc)
    );

//@ Slot 6 (0x6000_6000): timer group 0 (64-bit timer and watchdog). Its reset request goes to
//@ the reset generator.
    av32_timg u_timg0 (
        .clk(clk), .rst_n(rst_timg_n), .psel(psel_s[6]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[6*32 +: 32]),
        .irq_t0(irq_t0), .irq_wdt(irq_wdt), .wdt_rst(wdt_rst_req)
    );

//@ Slot 7 (0x6000_7000): system timer (mtime/mtimecmp). Its interrupts go directly to the core.
    av32_systimer u_systimer (
        .clk(clk), .rst_n(sys_rst_n), .psel(psel_s[7]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[7*32 +: 32]),
        .mtime(mtime), .irq_timer(irq_mtip), .irq_soft(irq_msip)
    );

//@ Slot 8 (0x6000_8000): interrupt controller. Source IDs: 1 UART0, 2 UART1, 3 GPIO, 4 SPI,
//@ 5 I2C, 6 LEDC, 7 TIMG0 timer, 8 TIMG0 watchdog. IDs 9-15 are spare for future peripherals.
    av32_intc #(.NSRC(15)) u_intc (
        .clk(clk), .rst_n(sys_rst_n), .psel(psel_s[8]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[8*32 +: 32]),
        .src({7'd0, irq_wdt, irq_t0, irq_ledc, irq_i2c, irq_spi, irq_gpio,
              irq_uart1, irq_uart0, 1'b0}),
        .irq(irq_meip)
    );

//@ Slot 9 (0x6000_9000): system controller.
    av32_syscon #(.CLK_HZ(CLK_HZ)) u_syscon (
        .clk(clk), .rst_n(sys_rst_n), .psel(psel_s[9]), .penable(penable), .pwrite(pwrite),
        .paddr(paddr[11:0]), .pwdata(pwdata), .prdata(prdata_s[9*32 +: 32]),
        .rst_cause(rst_cause), .sw_rst(sw_rst_req), .periph_rst(periph_rst)
    );

endmodule

`default_nettype wire
