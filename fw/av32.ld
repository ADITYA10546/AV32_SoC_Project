/* AV32 linker script: code/rodata in ROM, data/bss/stack in SRAM */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY {
  ROM  (rx)  : ORIGIN = 0x40000000, LENGTH = 16K
  SRAM (rwx) : ORIGIN = 0x3FC80000, LENGTH = 64K
}
SECTIONS {
  .text : {
    *(.text.init)
    *(.text .text.*)
    *(.rodata .rodata.* .srodata .srodata.*)
    . = ALIGN(4);
  } > ROM
  _data_load = LOADADDR(.data);
  .data : ALIGN(4) {
    _data_start = .;
    *(.data .data.* .sdata .sdata.*)
    . = ALIGN(4);
    _data_end = .;
  } > SRAM AT > ROM
  .bss (NOLOAD) : ALIGN(4) {
    _bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(4);
    _bss_end = .;
  } > SRAM
  .noinit (NOLOAD) : ALIGN(4) { *(.noinit) } > SRAM
  .code_ram (NOLOAD) : ALIGN(16) { *(.code_ram) } > SRAM
  _stack_top = ORIGIN(SRAM) + LENGTH(SRAM);
  /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) *(.eh_frame*) }
}
