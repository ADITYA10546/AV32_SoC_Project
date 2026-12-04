/* Minimal libc for AV32 bare-metal tests: memset, memcpy, UART console printf */
#include <stdarg.h>
#include "av32.h"

void *memset(void *d, int c, unsigned n) {
    unsigned char *p = (unsigned char *)d;
    while (n--) *p++ = (unsigned char)c;
    return d;
}

void *memcpy(void *d, const void *s, unsigned n) {
    unsigned char *p = (unsigned char *)d;
    const unsigned char *q = (const unsigned char *)s;
    while (n--) *p++ = *q++;
    return d;
}

void uart_init(uint32_t base, uint32_t clkdiv) {
    UART_CLKDIV(base) = clkdiv;
    UART_CONF(base) = 0x3u;            /* TX + RX enabled, 8N1 */
}

void uart_putc(uint32_t base, char c) {
    while (UART_STATUS(base) & UART_ST_TXFULL) { }
    UART_DATA(base) = (uint32_t)(unsigned char)c;
}

static void put_num(uint32_t v, int base, int width, char pad, int neg) {
    char buf[12];
    int i = 0;
    do {
        uint32_t d = v % (uint32_t)base;
        buf[i++] = (char)(d < 10 ? '0' + d : 'a' + d - 10);
        v /= (uint32_t)base;
    } while (v);
    if (neg) buf[i++] = '-';
    while (i < width) { uart_putc(UART0_BASE, pad); width--; }
    while (i) uart_putc(UART0_BASE, buf[--i]);
}

int printf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    for (; *fmt; fmt++) {
        if (*fmt != '%') {
            if (*fmt == '\n') uart_putc(UART0_BASE, '\r');
            uart_putc(UART0_BASE, *fmt);
            continue;
        }
        fmt++;
        char pad = ' ';
        int width = 0;
        if (*fmt == '0') { pad = '0'; fmt++; }
        while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
        switch (*fmt) {
        case 'd': { int v = va_arg(ap, int);
                    put_num(v < 0 ? (uint32_t)(-v) : (uint32_t)v, 10, width, pad, v < 0); break; }
        case 'u': put_num(va_arg(ap, uint32_t), 10, width, pad, 0); break;
        case 'x': put_num(va_arg(ap, uint32_t), 16, width, pad, 0); break;
        case 'c': uart_putc(UART0_BASE, (char)va_arg(ap, int)); break;
        case 's': { const char *s = va_arg(ap, const char *);
                    while (*s) uart_putc(UART0_BASE, *s++); break; }
        default:  uart_putc(UART0_BASE, *fmt); break;
        }
    }
    va_end(ap);
    return 0;
}
