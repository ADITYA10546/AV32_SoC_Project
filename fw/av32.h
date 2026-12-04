/* AV32 SoC - register map and low-level helpers (bare metal, RV32IM) */
#ifndef AV32_H
#define AV32_H
#include <stdint.h>

#define REG32(addr) (*(volatile uint32_t *)(addr))

/* ---------------- memory map ---------------- */
#define ROM_BASE      0x40000000u
#define SRAM_BASE     0x3FC80000u
#define UART0_BASE    0x60000000u
#define UART1_BASE    0x60001000u
#define SPI_BASE      0x60002000u
#define I2C_BASE      0x60003000u
#define GPIO_BASE     0x60004000u
#define LEDC_BASE     0x60005000u
#define TIMG_BASE     0x60006000u
#define SYSTIMER_BASE 0x60007000u
#define INTC_BASE     0x60008000u
#define SYSCON_BASE   0x60009000u

/* ---------------- UART ---------------- */
#define UART_DATA(b)     REG32((b) + 0x00)
#define UART_STATUS(b)   REG32((b) + 0x04)
#define UART_CONF(b)     REG32((b) + 0x08)
#define UART_CLKDIV(b)   REG32((b) + 0x0C)
#define UART_INT_RAW(b)  REG32((b) + 0x10)
#define UART_INT_ENA(b)  REG32((b) + 0x14)
#define UART_INT_ST(b)   REG32((b) + 0x18)
#define UART_INT_CLR(b)  REG32((b) + 0x1C)
#define UART_THR(b)      REG32((b) + 0x20)
#define UART_ST_TXFULL   (1u << 0)
#define UART_ST_TXEMPTY  (1u << 1)
#define UART_ST_RXEMPTY  (1u << 2)
#define UART_ST_BUSY     (1u << 4)

/* ---------------- SPI ---------------- */
#define SPI_DATA     REG32(SPI_BASE + 0x00)
#define SPI_STATUS   REG32(SPI_BASE + 0x04)
#define SPI_CONF     REG32(SPI_BASE + 0x08)
#define SPI_CLKDIV   REG32(SPI_BASE + 0x0C)
#define SPI_INT_RAW  REG32(SPI_BASE + 0x10)
#define SPI_INT_CLR  REG32(SPI_BASE + 0x18)

/* ---------------- I2C ---------------- */
#define I2C_CLKDIV   REG32(I2C_BASE + 0x00)
#define I2C_CTRL     REG32(I2C_BASE + 0x04)
#define I2C_TXDATA   REG32(I2C_BASE + 0x08)
#define I2C_RXDATA   REG32(I2C_BASE + 0x0C)
#define I2C_CMD      REG32(I2C_BASE + 0x10)
#define I2C_STATUS   REG32(I2C_BASE + 0x14)
#define I2C_INT_ENA  REG32(I2C_BASE + 0x18)
#define I2C_INT_CLR  REG32(I2C_BASE + 0x1C)
#define I2C_CMD_START (1u << 0)
#define I2C_CMD_STOP  (1u << 1)
#define I2C_CMD_WRITE (1u << 2)
#define I2C_CMD_READ  (1u << 3)
#define I2C_CMD_NACK  (1u << 4)

/* ---------------- GPIO + matrix ---------------- */
#define GPIO_OUT          REG32(GPIO_BASE + 0x00)
#define GPIO_OUT_W1TS     REG32(GPIO_BASE + 0x04)
#define GPIO_OUT_W1TC     REG32(GPIO_BASE + 0x08)
#define GPIO_ENABLE       REG32(GPIO_BASE + 0x0C)
#define GPIO_ENABLE_W1TS  REG32(GPIO_BASE + 0x10)
#define GPIO_ENABLE_W1TC  REG32(GPIO_BASE + 0x14)
#define GPIO_IN           REG32(GPIO_BASE + 0x18)
#define GPIO_STATUS       REG32(GPIO_BASE + 0x1C)
#define GPIO_STATUS_W1TC  REG32(GPIO_BASE + 0x20)
#define GPIO_PIN(n)       REG32(GPIO_BASE + 0x100 + 4u * (n))
#define GPIO_FUNC_OUT(n)  REG32(GPIO_BASE + 0x200 + 4u * (n))
#define GPIO_FUNC_IN(s)   REG32(GPIO_BASE + 0x300 + 4u * (s))
/* output signal numbers */
#define SIG_U0TXD 0
#define SIG_U1TXD 1
#define SIG_SPICLK 2
#define SIG_SPIMOSI 3
#define SIG_SPICS 4
#define SIG_I2CSCL 5
#define SIG_I2CSDA 6
#define SIG_LEDC0 7
/* input signal numbers */
#define SIGI_U0RXD 0
#define SIGI_U1RXD 1
#define SIGI_SPIMISO 2
#define SIGI_I2CSCL 3
#define SIGI_I2CSDA 4
#define GPIO_SEL_GPIO 63u

/* ---------------- LEDC ---------------- */
#define LEDC_TIMER_CONF  REG32(LEDC_BASE + 0x00)
#define LEDC_TIMER_DIV   REG32(LEDC_BASE + 0x04)
#define LEDC_TIMER_CNT   REG32(LEDC_BASE + 0x08)
#define LEDC_CH_CONF(c)  REG32(LEDC_BASE + 0x20 + 0x10u * (c))
#define LEDC_CH_HPOINT(c) REG32(LEDC_BASE + 0x24 + 0x10u * (c))
#define LEDC_CH_DUTY(c)  REG32(LEDC_BASE + 0x28 + 0x10u * (c))

/* ---------------- TIMG ---------------- */
#define TIMG_T0_CONFIG   REG32(TIMG_BASE + 0x00)
#define TIMG_T0_LO       REG32(TIMG_BASE + 0x04)
#define TIMG_T0_HI       REG32(TIMG_BASE + 0x08)
#define TIMG_T0_UPDATE   REG32(TIMG_BASE + 0x0C)
#define TIMG_T0_ALARMLO  REG32(TIMG_BASE + 0x10)
#define TIMG_T0_ALARMHI  REG32(TIMG_BASE + 0x14)
#define TIMG_T0_LOADLO   REG32(TIMG_BASE + 0x18)
#define TIMG_T0_LOADHI   REG32(TIMG_BASE + 0x1C)
#define TIMG_T0_LOAD     REG32(TIMG_BASE + 0x20)
#define TIMG_WDT_CONFIG  REG32(TIMG_BASE + 0x40)
#define TIMG_WDT_PRESCALE REG32(TIMG_BASE + 0x44)
#define TIMG_WDT_STG0    REG32(TIMG_BASE + 0x48)
#define TIMG_WDT_STG1    REG32(TIMG_BASE + 0x4C)
#define TIMG_WDT_FEED    REG32(TIMG_BASE + 0x50)
#define TIMG_WDT_WPROTECT REG32(TIMG_BASE + 0x54)
#define TIMG_INT_ENA     REG32(TIMG_BASE + 0x60)
#define TIMG_INT_CLR     REG32(TIMG_BASE + 0x64)
#define TIMG_INT_RAW     REG32(TIMG_BASE + 0x68)
#define TIMG_WDT_WKEY    0x50D83AA1u

/* ---------------- SYSTIMER (CLINT) ---------------- */
#define SYSTIMER_MSIP        REG32(SYSTIMER_BASE + 0x00)
#define SYSTIMER_PRESCALE    REG32(SYSTIMER_BASE + 0x04)
#define SYSTIMER_MTIME_LO    REG32(SYSTIMER_BASE + 0x08)
#define SYSTIMER_MTIME_HI    REG32(SYSTIMER_BASE + 0x0C)
#define SYSTIMER_MTIMECMP_LO REG32(SYSTIMER_BASE + 0x10)
#define SYSTIMER_MTIMECMP_HI REG32(SYSTIMER_BASE + 0x14)

/* ---------------- INTC (PLIC-lite) ---------------- */
#define INTC_PRIORITY(id) REG32(INTC_BASE + 4u * (id))
#define INTC_PENDING      REG32(INTC_BASE + 0x080)
#define INTC_ENABLE       REG32(INTC_BASE + 0x100)
#define INTC_THRESHOLD    REG32(INTC_BASE + 0x200)
#define INTC_CLAIM        REG32(INTC_BASE + 0x204)
#define IRQ_UART0 1
#define IRQ_UART1 2
#define IRQ_GPIO  3
#define IRQ_SPI   4
#define IRQ_I2C   5
#define IRQ_LEDC  6
#define IRQ_TIMG_T0  7
#define IRQ_TIMG_WDT 8

/* ---------------- SYSCON ---------------- */
#define SYSCON_CHIP_ID     REG32(SYSCON_BASE + 0x00)
#define SYSCON_RESET_CAUSE REG32(SYSCON_BASE + 0x04)
#define SYSCON_SW_RESET    REG32(SYSCON_BASE + 0x08)
#define SYSCON_PERIPH_RST  REG32(SYSCON_BASE + 0x0C)
#define SYSCON_SCRATCH0    REG32(SYSCON_BASE + 0x10)
#define SYSCON_CLK_HZ      REG32(SYSCON_BASE + 0x18)
#define SYSCON_SW_STATUS   REG32(SYSCON_BASE + 0x1C)
#define RST_CAUSE_POR 1u
#define RST_CAUSE_WDT 2u
#define RST_CAUSE_SW  4u

/* software status words understood by the simulation testbench */
#define STATUS_PASS(n)    (0x600D0000u | (n))
#define STATUS_FAIL(n)    (0xBAD00000u | (n))
#define STATUS_CMD_UARTRX 0x5E4D0001u
#define STATUS_CMD_PWM    0x5E4D0002u

/* ---------------- CSR helpers ---------------- */
#define csr_read(csr) ({ uint32_t __v; __asm__ volatile("csrr %0, " #csr : "=r"(__v)); __v; })
#define csr_write(csr, v) __asm__ volatile("csrw " #csr ", %0" :: "rK"(v))
#define csr_set(csr, v)   __asm__ volatile("csrs " #csr ", %0" :: "rK"(v))
#define csr_clear(csr, v) __asm__ volatile("csrc " #csr ", %0" :: "rK"(v))
#define MSTATUS_MIE (1u << 3)
#define MIE_MSIE (1u << 3)
#define MIE_MTIE (1u << 7)
#define MIE_MEIE (1u << 11)

static inline void wfi(void) { __asm__ volatile("wfi"); }

/* libc-lite (libc_min.c) */
void *memset(void *d, int c, unsigned n);
void *memcpy(void *d, const void *s, unsigned n);
void uart_init(uint32_t base, uint32_t clkdiv);
void uart_putc(uint32_t base, char c);
int  printf(const char *fmt, ...);
#endif
