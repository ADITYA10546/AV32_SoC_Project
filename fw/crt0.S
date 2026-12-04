/* AV32 start-up code and trap entry (RV32IM, machine mode) */
    .section .text.init, "ax"
    .globl _start
_start:
    /* clear all integer registers (they are undefined after reset) */
    li   x1, 0
    li   x2, 0
    li   x3, 0
    li   x4, 0
    li   x5, 0
    li   x6, 0
    li   x7, 0
    li   x8, 0
    li   x9, 0
    li   x10, 0
    li   x11, 0
    li   x12, 0
    li   x13, 0
    li   x14, 0
    li   x15, 0
    li   x16, 0
    li   x17, 0
    li   x18, 0
    li   x19, 0
    li   x20, 0
    li   x21, 0
    li   x22, 0
    li   x23, 0
    li   x24, 0
    li   x25, 0
    li   x26, 0
    li   x27, 0
    li   x28, 0
    li   x29, 0
    li   x30, 0
    li   x31, 0
    /* stack and global pointer */
    la   sp, _stack_top
    /* trap vector (direct mode) */
    la   t0, trap_entry
    csrw mtvec, t0
    /* copy .data from ROM to SRAM */
    la   t0, _data_load
    la   t1, _data_start
    la   t2, _data_end
1:  bgeu t1, t2, 2f
    lw   t3, 0(t0)
    sw   t3, 0(t1)
    addi t0, t0, 4
    addi t1, t1, 4
    j    1b
    /* zero .bss */
2:  la   t1, _bss_start
    la   t2, _bss_end
3:  bgeu t1, t2, 4f
    sw   zero, 0(t1)
    addi t1, t1, 4
    j    3b
4:  call main
    /* main returned: report its value to the testbench and stop */
    li   t0, 0x60009000
    sw   a0, 0x1C(t0)
5:  wfi
    j    5b

/* ------------------------------------------------------------------ trap entry
 * Saves the caller-saved registers, calls
 *   uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t mtval)
 * and resumes at the address it returns.                                     */
    .align 2
    .globl trap_entry
trap_entry:
    addi sp, sp, -64
    sw   ra,  0(sp)
    sw   t0,  4(sp)
    sw   t1,  8(sp)
    sw   t2, 12(sp)
    sw   a0, 16(sp)
    sw   a1, 20(sp)
    sw   a2, 24(sp)
    sw   a3, 28(sp)
    sw   a4, 32(sp)
    sw   a5, 36(sp)
    sw   a6, 40(sp)
    sw   a7, 44(sp)
    sw   t3, 48(sp)
    sw   t4, 52(sp)
    sw   t5, 56(sp)
    sw   t6, 60(sp)
    csrr a0, mcause
    csrr a1, mepc
    csrr a2, mtval
    call trap_handler
    csrw mepc, a0
    lw   ra,  0(sp)
    lw   t0,  4(sp)
    lw   t1,  8(sp)
    lw   t2, 12(sp)
    lw   a0, 16(sp)
    lw   a1, 20(sp)
    lw   a2, 24(sp)
    lw   a3, 28(sp)
    lw   a4, 32(sp)
    lw   a5, 36(sp)
    lw   a6, 40(sp)
    lw   a7, 44(sp)
    lw   t3, 48(sp)
    lw   t4, 52(sp)
    lw   t5, 56(sp)
    lw   t6, 60(sp)
    addi sp, sp, 64
    mret

/* ------------------------------------------------------------------ fault helpers */
    .text
    .globl test_ifetch_fault
test_ifetch_fault:              /* jump into unmapped space -> instruction access fault */
    la   t0, 1f
    la   t1, recover_pc
    sw   t0, 0(t1)
    li   t1, 0x50000000
    jr   t1
1:  ret

    .globl test_misaligned_jump
test_misaligned_jump:           /* jump to a 2-byte aligned target -> cause 0 */
    la   t0, 1f
    addi t0, t0, 2
    jr   t0
    nop
1:  ret

    .globl test_illegal
test_illegal:
    .word 0x00000000            /* all-zero word is a defined illegal instruction */
    ret

    .globl test_ecall
test_ecall:
    ecall
    ret

    .globl test_ebreak
test_ebreak:
    ebreak
    ret

    .globl test_fence_i
test_fence_i:                   /* a0 = address of a writable code word in SRAM */
    li   t0, 0x00700513         /* addi a0, x0, 7 */
    sw   t0, 0(a0)
    li   t0, 0x00008067         /* ret */
    sw   t0, 4(a0)
    fence.i
    jr   a0                     /* returns 7 in a0 */
