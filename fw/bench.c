/* AV32 CPI micro-benchmark: compiled C kernels, measured with mcycle/minstret */
#include "av32.h"
volatile uint32_t recover_pc;
uint32_t trap_handler(uint32_t c, uint32_t e, uint32_t t) { (void)c; (void)t; return e + 4; }
static uint32_t crc32(const uint8_t *p, int n) {
    uint32_t c = 0xFFFFFFFFu;
    while (n--) { c ^= *p++; for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & -(c & 1u)); }
    return ~c;
}
static void sort(int32_t *a, int n) {
    for (int i = 0; i < n; i++) for (int j = 0; j < n - 1 - i; j++)
        if (a[j] > a[j + 1]) { int32_t t = a[j]; a[j] = a[j + 1]; a[j + 1] = t; }
}
static int32_t matmul(void) {
    static int32_t A[8][8], B[8][8], C[8][8];
    for (int i = 0; i < 8; i++) for (int j = 0; j < 8; j++) { A[i][j] = i + j; B[i][j] = i - j; }
    for (int i = 0; i < 8; i++) for (int j = 0; j < 8; j++) {
        int32_t s = 0; for (int k = 0; k < 8; k++) s += A[i][k] * B[k][j]; C[i][j] = s; }
    return C[3][5];
}
static uint8_t buf[256];
static int32_t arr[64];
int main(void) {
    uart_init(UART0_BASE, (2u << 4));
    GPIO_FUNC_OUT(21) = SIG_U0TXD;
    for (int i = 0; i < 256; i++) buf[i] = (uint8_t)(i * 7 + 3);
    for (int i = 0; i < 64; i++) arr[i] = (int32_t)((i * 2654435761u) >> 8);
    const char *name[3] = {"crc32(256B)", "bubble sort(64)", "matmul 8x8"};
    uint32_t chk = 0;
    for (int t = 0; t < 3; t++) {
        uint32_t c0 = csr_read(mcycle), i0 = csr_read(minstret);
        if (t == 0) chk ^= crc32(buf, 256);
        if (t == 1) { sort(arr, 64); chk ^= (uint32_t)arr[10]; }
        if (t == 2) chk ^= (uint32_t)matmul();
        uint32_t c = csr_read(mcycle) - c0, n = csr_read(minstret) - i0;
        printf("BENCH %s cycles=%u instret=%u CPI_x1000=%u\n", name[t], c, n, (c * 1000u) / n);
    }
    printf("BENCH checksum %08x\n", chk);
    while (UART_STATUS(UART0_BASE) & UART_ST_BUSY) { }
    return (int)STATUS_PASS(0);
}
