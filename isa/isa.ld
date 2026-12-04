OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
  . = 0x3FC80000;
  .text : { *(.text.init) *(.text .text.*) }
  .data : ALIGN(16) { *(.data .data.* .sdata .sdata.* .rodata .rodata.*) }
  .bss  : ALIGN(16) { *(.bss .bss.* .sbss .sbss.*) }
  /DISCARD/ : { *(.riscv.attributes) *(.comment) }
}
