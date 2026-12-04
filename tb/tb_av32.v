// =============================================================================
// AV32 : chip-level testbench
//  - loads ROM / SRAM images from plusargs (+rom=<hex> +sram=<hex>)
//  - pull-ups on every pad, GPIO2 -> GPIO3 wire
//  - UART0 console monitor (GPIO21) and UART0 RX driver (GPIO20)
//  - I2C EEPROM slave model @0x50 on GPIO8 (SDA) / GPIO9 (SCL), with clock stretching
//  - PWM duty measurement on GPIO4
//  - SW_STATUS protocol: 0x600Dxxxx pass, 0xBAD0xxxx fail, 0x5E4D000n commands
//  - optional retire trace (+trace=<file>) and VCD (+vcd=<file>)
// =============================================================================
`timescale 1ns / 1ps
`default_nettype none

module tb_av32;
    localparam integer CLK_NS = 20;           // 50 MHz
    localparam integer BIT_NS = 32 * CLK_NS;  // UART0 bit time used by the firmware (CLKDIV 2.0)

    reg clk = 1'b0;
    always #(CLK_NS / 2) clk = ~clk;
    reg rst_n = 1'b0;

    wire [21:0] gpio;
    genvar gi;
    generate
        for (gi = 0; gi < 22; gi = gi + 1) begin : g_pu
            pullup pu (gpio[gi]);
        end
    endgenerate

    av32_chip #(.CLK_HZ(50000000), .ROM_FILE(""), .SRAM_FILE("")) dut (
        .clk(clk), .rst_n(rst_n), .gpio(gpio)
    );

    // ---------------------------------------------------------------- board wiring
    assign gpio[3] = gpio[2];                  // GPIO2 -> GPIO3 loopback wire
    reg rx_drv = 1'b1;
    assign gpio[20] = rx_drv;                  // UART0 RX driven by the testbench

    // ---------------------------------------------------------------- bookkeeping
    integer cycles = 0, tb_errors = 0, max_cycles = 20000000, trace_fd = 0;
    reg [1023:0] str;
    always @(posedge clk) cycles <= cycles + 1;

    initial begin
        if ($value$plusargs("rom=%s", str))  $readmemh(str, dut.u_soc.u_rom.mem);
        if ($value$plusargs("sram=%s", str)) $readmemh(str, dut.u_soc.u_sram.mem);
        if ($value$plusargs("trace=%s", str)) trace_fd = $fopen(str, "w");
        if ($value$plusargs("vcd=%s", str)) begin
            $dumpfile(str);
            $dumpvars(0, tb_av32);
        end
        if ($value$plusargs("wave=%s", str)) begin          // pads only (whole run)
            $dumpfile(str);
            $dumpvars(1, tb_av32.gpio);
        end
        if ($value$plusargs("wavecore=%s", str)) begin      // pipeline view (short runs)
            $dumpfile(str);
            $dumpvars(1, tb_av32.clk, tb_av32.dut.u_soc.u_core.f_valid, tb_av32.dut.u_soc.u_core.f_pc,
                      tb_av32.dut.u_soc.u_core.ex_valid, tb_av32.dut.u_soc.u_core.ex_pc,
                      tb_av32.dut.u_soc.u_core.mem_valid, tb_av32.dut.u_soc.u_core.mem_pc,
                      tb_av32.dut.u_soc.u_core.wb_valid, tb_av32.dut.u_soc.u_core.wb_pc,
                      tb_av32.dut.u_soc.u_core.hz_use, tb_av32.dut.u_soc.u_core.ex_redirect,
                      tb_av32.dut.u_soc.u_core.stall_all, tb_av32.dut.u_soc.u_core.ex_hold,
                      tb_av32.dut.u_soc.u_core.d_htrans, tb_av32.dut.u_soc.u_core.d_haddr,
                      tb_av32.dut.u_soc.u_core.d_hready, tb_av32.dut.u_soc.u_core.i_haddr);
        end
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 20000000;
        repeat (10) @(posedge clk);
        rst_n = 1'b1;
    end

    // retire trace for co-simulation against the ISS
    always @(posedge clk) begin
        if (trace_fd != 0 && dut.u_soc.u_core.retire) begin
            if (dut.u_soc.u_core.rf_we)
                $fwrite(trace_fd, "%08x x%0d=%08x\n", dut.u_soc.u_core.wb_pc,
                        dut.u_soc.u_core.wb_rd, dut.u_soc.u_core.wb_final);
            else
                $fwrite(trace_fd, "%08x\n", dut.u_soc.u_core.wb_pc);
        end
    end

    // ---------------------------------------------------------------- UART0 console monitor
    reg [7:0]   ch;
    reg [8*200-1:0] line;
    integer     k;
    initial line = 0;
    always begin
        @(negedge gpio[21]);
        #(BIT_NS / 2);
        if (gpio[21] == 1'b0) begin
            for (k = 0; k < 8; k = k + 1) begin
                #(BIT_NS);
                ch[k] = gpio[21];
            end
            #(BIT_NS);
            if (gpio[21] != 1'b1) begin
                $display("[TB] UART0 framing error");
                tb_errors = tb_errors + 1;
            end
            if (ch == 8'h0A) begin
                $display("[UART0] %0s", line);
                line = 0;
            end else if (ch != 8'h0D) begin
                line = {line[8*199-1:0], ch};
            end
        end
    end

    task uart_send(input [7:0] b);
        integer i;
        begin
            rx_drv = 1'b0;
            #(BIT_NS);
            for (i = 0; i < 8; i = i + 1) begin
                rx_drv = b[i];
                #(BIT_NS);
            end
            rx_drv = 1'b1;
            #(BIT_NS);
        end
    endtask

    // ---------------------------------------------------------------- I2C EEPROM model
    reg  sda_lo = 1'b0, scl_hold = 1'b0;
    assign gpio[8] = sda_lo   ? 1'b0 : 1'bz;
    assign gpio[9] = scl_hold ? 1'b0 : 1'bz;
    wire sda = gpio[8], scl = gpio[9];
    reg  scl_q = 1'b1, sda_q = 1'b1;
    reg  [7:0] ee [0:255];
    reg  [7:0] sh, ptr;
    reg  [3:0] bitcnt;
    reg  [2:0] ist;
    reg  is_addr, rd_mode, ptr_set, mack;
    integer stretch = 0;
    localparam I_IDLE = 0, I_RX = 1, I_RXACK = 2, I_TX = 3, I_TXACK = 4;
    initial ist = I_IDLE;
    wire i_start = scl & scl_q & sda_q & ~sda;
    wire i_stop  = scl & scl_q & ~sda_q & sda;
    wire i_rise  = scl & ~scl_q;
    wire i_fall  = ~scl & scl_q;
    always @(posedge clk) begin
        scl_q <= scl;
        sda_q <= sda;
        if (stretch > 0) begin
            stretch <= stretch - 1;
            if (stretch == 1) scl_hold <= 1'b0;
        end
        if (i_start) begin
            ist <= I_RX; bitcnt <= 0; is_addr <= 1'b1; ptr_set <= 1'b0; sda_lo <= 1'b0;
        end else if (i_stop) begin
            ist <= I_IDLE; sda_lo <= 1'b0;
        end else begin
            case (ist)
                I_RX: begin
                    if (i_rise) begin sh <= {sh[6:0], sda}; bitcnt <= bitcnt + 1; end
                    if (i_fall && bitcnt == 8) begin
                        if (is_addr) begin
                            if (sh[7:1] == 7'h50) begin
                                sda_lo <= 1'b1; rd_mode <= sh[0]; ist <= I_RXACK;
                            end else ist <= I_IDLE;
                        end else begin
                            if (!ptr_set) begin ptr <= sh; ptr_set <= 1'b1; end
                            else begin ee[ptr] <= sh; ptr <= ptr + 1; end
                            sda_lo <= 1'b1; ist <= I_RXACK;
                        end
                    end
                end
                I_RXACK: if (i_fall) begin                  // end of ACK clock
                    scl_hold <= 1'b1; stretch <= 40;        // clock stretching
                    if (is_addr && rd_mode) begin
                        sh <= ee[ptr]; sda_lo <= ~ee[ptr][7]; ptr <= ptr + 1;
                        bitcnt <= 1; ist <= I_TX;
                    end else begin
                        sda_lo <= 1'b0; bitcnt <= 0; ist <= I_RX;
                    end
                    is_addr <= 1'b0;
                end
                I_TX: if (i_fall) begin
                    if (bitcnt < 8) begin
                        sda_lo <= ~sh[6]; sh <= {sh[6:0], 1'b0}; bitcnt <= bitcnt + 1;
                    end else begin
                        sda_lo <= 1'b0; ist <= I_TXACK;
                    end
                end
                I_TXACK: begin
                    if (i_rise) mack <= ~sda;
                    if (i_fall) begin
                        if (mack) begin
                            sh <= ee[ptr]; sda_lo <= ~ee[ptr][7]; ptr <= ptr + 1;
                            bitcnt <= 1; ist <= I_TX;
                        end else ist <= I_IDLE;
                    end
                end
                default: ;
            endcase
        end
    end

    // ---------------------------------------------------------------- PWM measurement
    task measure_pwm;
        realtime t0, t1, t2;
        integer duty;
        begin
            @(posedge gpio[4]); t0 = $realtime;
            @(negedge gpio[4]); t1 = $realtime;
            @(posedge gpio[4]); t2 = $realtime;
            duty = ((t1 - t0) * 1000.0) / (t2 - t0);
            $display("[TB] LEDC CH0 on GPIO4: high %0.0f ns, period %0.0f ns, duty %0d.%0d %%",
                     t1 - t0, t2 - t0, duty / 10, duty % 10);
            if (duty != 250) begin
                $display("[TB] ERROR: expected 25.0 %% duty");
                tb_errors = tb_errors + 1;
            end
        end
    endtask

    // ---------------------------------------------------------------- SW_STATUS protocol
    reg [31:0] st_q = 32'd0;
    wire [31:0] sw_status = dut.u_soc.u_syscon.sw_status;
    always @(posedge clk) begin
        if (sw_status !== st_q) begin
            st_q <= sw_status;
            if (sw_status == 32'h5E4D_0001) begin
                fork
                    begin : snd
                        #(BIT_NS * 4);
                        uart_send("A"); uart_send("V"); uart_send("3"); uart_send("2");
                        uart_send("!");
                    end
                join_none
            end else if (sw_status == 32'h5E4D_0002) begin
                fork measure_pwm; join_none
            end else if (sw_status[31:16] == 16'h600D || sw_status[31:16] == 16'hBAD0) begin
                finish_sim(sw_status);
            end
        end
        if (cycles >= max_cycles) begin
            $display("[TB] TIMEOUT after %0d cycles (pc=%08x)", cycles, dut.u_soc.u_core.wb_pc);
            finish_sim(32'hBAD0_FFFF);
        end
    end

    task finish_sim(input [31:0] code);
        begin
            #(BIT_NS * 2);
            $display("[TB] cycles=%0d instret=%0d", cycles, dut.u_soc.u_core.u_csr.instret);
            if (code[31:16] == 16'h600D && tb_errors == 0)
                $display("[TB] *** PASS *** (status %08x)", code);
            else
                $display("[TB] *** FAIL *** (status %08x, tb_errors %0d)", code, tb_errors);
            if (trace_fd != 0) $fclose(trace_fd);
            if ($value$plusargs("dump=%s", str)) $writememh(str, dut.u_soc.u_sram.mem);
            $finish;
        end
    endtask
endmodule

`default_nettype wire
