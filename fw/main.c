/* AV32 SoC system test: CPU, traps, interrupts and every peripheral.
 * Pin plan (testbench wiring): GPIO21 U0TXD, GPIO20 U0RXD, GPIO2->GPIO3 wire,
 * GPIO4 LEDC0 (measured by TB), GPIO5 SCK, GPIO6 MOSI/MISO loopback, GPIO7 CS,
 * GPIO8 SDA, GPIO9 SCL (I2C EEPROM model @0x50, pull-ups), GPIO10 UART1 TX->RX loopback. */
#include "av32.h"

static int fails, checks;
#define CHECK(cond, ...) do { checks++; if (!(cond)) { fails++; printf("  FAIL line %d: ", __LINE__); \
                              printf(__VA_ARGS__); printf("\n"); } } while (0)

/* ---------------- trap bookkeeping ---------------- */
volatile uint32_t recover_pc;
volatile uint32_t exc_count, last_cause, last_tval;
volatile uint32_t tick_count, soft_count, gpio_irq_count, timg_irq_count, wdt_irq_count;
volatile uint32_t last_gpio_status;
static uint32_t tick_period = 200;
uint32_t boot_stage __attribute__((section(".noinit")));
uint32_t wdt_seen   __attribute__((section(".noinit")));
uint32_t code_ram[4] __attribute__((section(".code_ram")));

static void schedule_tick(void) {
    uint32_t lo = SYSTIMER_MTIME_LO + tick_period;
    SYSTIMER_MTIMECMP_HI = 0xFFFFFFFFu;     /* avoid a spurious match while updating */
    SYSTIMER_MTIMECMP_LO = lo;
    SYSTIMER_MTIMECMP_HI = SYSTIMER_MTIME_HI + (lo < tick_period ? 1u : 0u);
}

uint32_t trap_handler(uint32_t cause, uint32_t epc, uint32_t tval) {
    if (cause & 0x80000000u) {
        switch (cause & 0xFu) {
        case 7:  tick_count++; schedule_tick(); break;            /* machine timer */
        case 3:  soft_count++; SYSTIMER_MSIP = 0; break;          /* machine software */
        case 11: {                                                 /* external (INTC) */
            uint32_t id = INTC_CLAIM;
            if (id == IRQ_GPIO) { last_gpio_status = GPIO_STATUS;
                                  GPIO_STATUS_W1TC = last_gpio_status; gpio_irq_count++; }
            else if (id == IRQ_TIMG_T0)  { TIMG_INT_CLR = 1; timg_irq_count++; }
            else if (id == IRQ_TIMG_WDT) { TIMG_INT_CLR = 2; wdt_irq_count++; wdt_seen++; }
            INTC_CLAIM = id;                                        /* complete */
            break; }
        default: break;
        }
        return epc;
    }
    exc_count++;
    last_cause = cause;
    last_tval  = tval;
    if (cause == 1) return recover_pc;      /* instruction access fault: mepc is the bad target */
    return epc + 4;                          /* skip the faulting instruction */
}

/* assembly helpers in crt0.S */
void test_ifetch_fault(void);
void test_misaligned_jump(void);
void test_illegal(void);
void test_ecall(void);
void test_ebreak(void);
int  test_fence_i(uint32_t *code);

static void delay(uint32_t n) { while (n--) __asm__ volatile("nop"); }

/* ------------------------------------------------------------------ tests */
static void test_cpu(void) {
    printf("[CPU] RV32IM arithmetic and CSRs\n");
    volatile int32_t a = -7, b = 3, z = 0, mn = (int32_t)0x80000000, m1 = -1;
    volatile uint32_t ua = 0xFFFFFFF0u, ub = 7;
    CHECK(a * b == -21, "mul");
    CHECK(a / b == -2 && a % b == -1, "div/rem signed");
    CHECK(ua / ub == 0x24924922u && ua % ub == 2, "divu/remu");
    CHECK((uint32_t)(a / z) == 0xFFFFFFFFu && a % z == -7, "div by zero");
    CHECK(mn / m1 == mn && mn % m1 == 0, "div overflow");
    CHECK((uint32_t)(((uint64_t)ua * ub) >> 32) == 6, "mulhu");
    CHECK((int32_t)(((int64_t)a * (int64_t)mn) >> 32) == 3, "mulh");
    uint32_t misa = csr_read(misa);
    CHECK(misa == 0x40001100u, "misa=%08x", misa);
    uint32_t c0 = csr_read(mcycle), i0 = csr_read(minstret);
    delay(10);
    uint32_t c1 = csr_read(mcycle), i1 = csr_read(minstret);
    CHECK(c1 - c0 >= i1 - i0 && i1 - i0 >= 10, "counters c=%u i=%u", c1 - c0, i1 - i0);
    csr_write(mscratch, 0x12345678u);
    CHECK(csr_read(mscratch) == 0x12345678u, "mscratch");
    CHECK(test_fence_i(code_ram) == 7, "fence.i self-modifying code");
}

static void test_exceptions(void) {
    printf("[TRAP] synchronous exceptions\n");
    uint32_t n = exc_count;
    test_illegal();          CHECK(last_cause == 2 && last_tval == 0, "illegal %u", last_cause);
    test_ecall();            CHECK(last_cause == 11, "ecall %u", last_cause);
    test_ebreak();           CHECK(last_cause == 3, "ebreak %u", last_cause);
    volatile uint32_t *p = (volatile uint32_t *)(SRAM_BASE + 0x8001);
    (void)*p;                CHECK(last_cause == 4 && last_tval == SRAM_BASE + 0x8001, "lw misaligned");
    *(volatile uint16_t *)(SRAM_BASE + 0x8003) = 1;
                             CHECK(last_cause == 6, "sh misaligned %u", last_cause);
    (void)REG32(0x50000000u); CHECK(last_cause == 5 && last_tval == 0x50000000u, "load fault");
    REG32(ROM_BASE + 0x100) = 1; CHECK(last_cause == 7, "store to ROM fault %u", last_cause);
    (void)REG32(0x6000F000u); CHECK(last_cause == 5, "empty APB slot fault %u", last_cause);
    test_misaligned_jump();  CHECK(last_cause == 0, "misaligned jump %u", last_cause);
    test_ifetch_fault();     CHECK(last_cause == 1 && last_tval == 0x50000000u, "ifetch fault");
    CHECK(exc_count - n == 10, "exception count %u", exc_count - n);
}

static void test_timer_irq(void) {
    printf("[IRQ] machine timer + software interrupt + WFI\n");
    SYSTIMER_PRESCALE = 0;
    schedule_tick();
    csr_set(mie, MIE_MTIE | MIE_MSIE);
    csr_set(mstatus, MSTATUS_MIE);
    while (tick_count < 3) wfi();
    CHECK(tick_count >= 3, "ticks %u", tick_count);
    csr_clear(mie, MIE_MTIE);
    SYSTIMER_MSIP = 1;                       /* software interrupt */
    delay(4);
    CHECK(soft_count == 1, "software irq %u", soft_count);
    uint32_t t = csr_read(time);
    uint32_t m = SYSTIMER_MTIME_LO;
    CHECK(m - t < 40, "time csr %u vs mtime %u", t, m);
}

static void test_gpio(void) {
    printf("[GPIO] W1TS/W1TC, matrix, edge interrupt via INTC\n");
    GPIO_ENABLE_W1TS = 1u << 2;               /* GPIO2 output, GPIO3 input (wired in TB) */
    GPIO_OUT_W1TC = 1u << 2;
    delay(4);
    CHECK((GPIO_IN & (1u << 3)) == 0, "pin3 low");
    GPIO_PIN(3) = 1;                          /* rising-edge interrupt on GPIO3 */
    INTC_PRIORITY(IRQ_GPIO) = 3;
    INTC_ENABLE = 1u << IRQ_GPIO;
    INTC_THRESHOLD = 0;
    csr_set(mie, MIE_MEIE);
    GPIO_OUT_W1TS = 1u << 2;
    delay(10);
    CHECK((GPIO_IN & (1u << 3)) != 0, "pin3 high");
    CHECK(gpio_irq_count == 1 && last_gpio_status == (1u << 3), "gpio irq %u", gpio_irq_count);
    GPIO_OUT_W1TC = 1u << 2;                  /* falling edge must NOT interrupt */
    delay(10);
    CHECK(gpio_irq_count == 1, "no irq on falling edge");
    GPIO_PIN(3) = 0;
}

static void test_uart(void) {
    printf("[UART] RX from testbench, UART1 external loopback\n");
    SYSCON_SW_STATUS = STATUS_CMD_UARTRX;     /* testbench sends "AV32!" on U0RXD */
    char buf[8];
    for (int i = 0; i < 5; i++) {
        while (UART_STATUS(UART0_BASE) & UART_ST_RXEMPTY) { }
        buf[i] = (char)UART_DATA(UART0_BASE);
    }
    buf[5] = 0;
    CHECK(buf[0] == 'A' && buf[1] == 'V' && buf[2] == '3' && buf[3] == '2' && buf[4] == '!',
          "uart rx");
    printf("  received: %s\n", buf);
    /* UART1: TX on GPIO10, RX matrix-routed back from GPIO10, parity on, 2 stop bits */
    GPIO_FUNC_OUT(10) = SIG_U1TXD;
    GPIO_FUNC_IN(SIGI_U1RXD) = 10;
    UART_CLKDIV(UART1_BASE) = (3u << 4) | 4u;   /* 3.25 */
    UART_CONF(UART1_BASE) = 0x17;              /* tx, rx, parity even, 2 stop */
    const char *msg = "Loop";
    for (int i = 0; i < 4; i++) UART_DATA(UART1_BASE) = (uint32_t)msg[i];
    for (int i = 0; i < 4; i++) {
        while (UART_STATUS(UART1_BASE) & UART_ST_RXEMPTY) { }
        CHECK(UART_DATA(UART1_BASE) == (uint32_t)msg[i], "uart1 byte %d", i);
    }
    CHECK((UART_INT_RAW(UART1_BASE) & 0x1C) == 0, "uart1 no errors");
}

static void test_spi(void) {
    printf("[SPI] 4 modes, MSB/LSB, MOSI->MISO through one pad\n");
    GPIO_FUNC_OUT(5) = SIG_SPICLK;
    GPIO_FUNC_OUT(6) = SIG_SPIMOSI;
    GPIO_FUNC_OUT(7) = SIG_SPICS;
    GPIO_FUNC_IN(SIGI_SPIMISO) = 6;
    SPI_CLKDIV = 3;
    static const uint8_t pat[4] = {0xA5, 0x3C, 0x01, 0xFE};
    for (uint32_t mode = 0; mode < 8; mode++) {
        SPI_CONF = 1u | ((mode & 3u) << 1) | ((mode >> 2) << 3);  /* en, cpol, cpha, lsb */
        for (int i = 0; i < 4; i++) SPI_DATA = pat[i];
        for (int i = 0; i < 4; i++) {
            while (SPI_STATUS & (1u << 3)) { }               /* wait RX not empty */
            uint32_t r = SPI_DATA;
            CHECK(r == pat[i], "spi mode %u byte %d got %x", mode & 3u, i, r);
        }
        while (SPI_STATUS & 1u) { }
    }
    CHECK(SPI_INT_RAW & 1u, "spi done flag");
    SPI_CONF = 0;
}

static int i2c_cmd(uint32_t cmd) {
    I2C_INT_CLR = 1;
    I2C_CMD = cmd;
    while (!(I2C_STATUS & 4u)) { }
    return (I2C_STATUS >> 1) & 1u;          /* 1 = NACK received */
}

static void test_i2c(void) {
    printf("[I2C] EEPROM @0x50: page write + random read (repeated START)\n");
    GPIO_FUNC_OUT(8) = SIG_I2CSDA;            /* OE from peripheral => open drain */
    GPIO_FUNC_OUT(9) = SIG_I2CSCL;
    GPIO_FUNC_IN(SIGI_I2CSDA) = 8;
    GPIO_FUNC_IN(SIGI_I2CSCL) = 9;
    I2C_CLKDIV = 7;
    I2C_CTRL = 1;
    static const uint8_t data[4] = {0xDE, 0xAD, 0xBE, 0xEF};
    I2C_TXDATA = 0x50 << 1;   CHECK(i2c_cmd(I2C_CMD_START | I2C_CMD_WRITE) == 0, "addr ack");
    I2C_TXDATA = 0x10;        CHECK(i2c_cmd(I2C_CMD_WRITE) == 0, "offset ack");
    for (int i = 0; i < 4; i++) {
        I2C_TXDATA = data[i];
        CHECK(i2c_cmd(I2C_CMD_WRITE | (i == 3 ? I2C_CMD_STOP : 0)) == 0, "data ack %d", i);
    }
    I2C_TXDATA = 0x50 << 1;   i2c_cmd(I2C_CMD_START | I2C_CMD_WRITE);
    I2C_TXDATA = 0x10;        i2c_cmd(I2C_CMD_WRITE);
    I2C_TXDATA = (0x50 << 1) | 1;
    CHECK(i2c_cmd(I2C_CMD_START | I2C_CMD_WRITE) == 0, "repeated start ack");
    for (int i = 0; i < 4; i++) {
        uint32_t last = (i == 3);
        i2c_cmd(I2C_CMD_READ | (last ? (I2C_CMD_NACK | I2C_CMD_STOP) : 0));
        CHECK(I2C_RXDATA == data[i], "i2c read %d = %x", i, I2C_RXDATA);
    }
    I2C_TXDATA = 0x51 << 1;   /* nobody at 0x51 */
    CHECK(i2c_cmd(I2C_CMD_START | I2C_CMD_WRITE | I2C_CMD_STOP) == 1, "nack from 0x51");
}

static void test_ledc(void) {
    printf("[LEDC] 8-bit PWM, 25%% duty on GPIO4 (testbench measures)\n");
    GPIO_FUNC_OUT(4) = SIG_LEDC0;
    GPIO_ENABLE_W1TS = 1u << 4;
    LEDC_TIMER_DIV = 0;
    LEDC_TIMER_CONF = 8;                      /* 8-bit resolution: 256 clocks / period */
    LEDC_CH_DUTY(0) = 64;
    LEDC_CH_HPOINT(0) = 16;
    LEDC_CH_CONF(0) = 1;
    delay(300);
    SYSCON_SW_STATUS = STATUS_CMD_PWM;        /* testbench measures duty on GPIO4 */
    delay(400);
    CHECK(LEDC_TIMER_CNT < 256, "ledc counter");
}

static void test_timg(void) {
    printf("[TIMG] 64-bit timer alarm interrupt, snapshot read\n");
    INTC_PRIORITY(IRQ_TIMG_T0) = 2;
    INTC_ENABLE = (1u << IRQ_TIMG_T0) | (1u << IRQ_TIMG_WDT);
    TIMG_INT_ENA = 3;
    TIMG_T0_LOADLO = 0; TIMG_T0_LOADHI = 0; TIMG_T0_LOAD = 1;
    TIMG_T0_ALARMLO = 1000; TIMG_T0_ALARMHI = 0;
    TIMG_T0_CONFIG = (1u << 16) | 0xF;       /* div 1, alarm en, autoreload, up, enable */
    while (timg_irq_count == 0) { }
    TIMG_T0_UPDATE = 1;
    uint32_t lo = TIMG_T0_LO;
    CHECK(timg_irq_count == 1 && lo < 1000, "timg alarm (cnt after reload %u)", lo);
    TIMG_T0_CONFIG = 0;
}

static void watchdog_start(void) {
    printf("[WDT] stage0 interrupt, then stage1 system reset\n");
    while (UART_STATUS(UART0_BASE) & UART_ST_BUSY) { }   /* let the console drain first */
    INTC_PRIORITY(IRQ_TIMG_WDT) = 5;
    INTC_ENABLE = 1u << IRQ_TIMG_WDT;         /* everything was reset by the software reset */
    TIMG_INT_ENA = 2;
    TIMG_WDT_CONFIG = 1;                      /* locked: must be ignored */
    TIMG_WDT_WPROTECT = TIMG_WDT_WKEY;
    TIMG_WDT_PRESCALE = 0;
    TIMG_WDT_STG0 = 400;
    TIMG_WDT_STG1 = 400;
    TIMG_WDT_CONFIG = 1u | (1u << 1) | (2u << 3);   /* en, stg0=irq, stg1=reset */
    TIMG_WDT_WPROTECT = 0;
    while (1) { }                             /* never feed: expect irq then reset */
}

int main(void) {
    uint32_t cause = SYSCON_RESET_CAUSE;
    uint32_t stage = (cause & RST_CAUSE_POR) ? 0 : boot_stage;
    uart_init(UART0_BASE, (2u << 4));         /* 50 MHz / 32 = 1.5625 Mbaud (fast simulation) */
    GPIO_FUNC_OUT(21) = SIG_U0TXD;            /* ESP32-C3 default console pins */
    GPIO_ENABLE_W1TS = 1u << 21;
    GPIO_FUNC_IN(SIGI_U0RXD) = 20;
    printf("\nAV32 boot: chip id %08x, %u Hz, reset cause %x, stage %u\n",
           SYSCON_CHIP_ID, SYSCON_CLK_HZ, cause, stage);

    if (stage == 0) {
        test_cpu();
        test_exceptions();
        test_timer_irq();
        test_gpio();
        test_uart();
        test_spi();
        test_i2c();
        test_ledc();
        test_timg();
        printf("checks %d, fails %d\n", checks, fails);
        if (fails) return (int)STATUS_FAIL(fails);
        printf("[SYS] software reset\n");
        boot_stage = 1;
        while (UART_STATUS(UART0_BASE) & UART_ST_BUSY) { }
        SYSCON_SW_RESET = 0xA5000001u;
        while (1) { }
    }
    if (stage == 1) {
        CHECK(cause == RST_CAUSE_SW, "reset cause SW (%x)", cause);
        boot_stage = 2;
        wdt_seen = 0;
        if (fails) return (int)STATUS_FAIL(fails);
        csr_set(mie, MIE_MEIE);
        csr_set(mstatus, MSTATUS_MIE);
        watchdog_start();
    }
    CHECK(cause == RST_CAUSE_WDT, "reset cause WDT (%x)", cause);
    CHECK(wdt_seen == 1, "wdt stage-0 interrupt seen before reset (%u)", wdt_seen);
    printf("watchdog reset observed - all system tests done\n");
    while (UART_STATUS(UART0_BASE) & UART_ST_BUSY) { }
    return fails ? (int)STATUS_FAIL(fails) : (int)STATUS_PASS(0);
}
