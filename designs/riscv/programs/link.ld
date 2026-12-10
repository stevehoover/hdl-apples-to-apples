/* One 16 KiB image at address 0, loaded into both the instruction and data memories. */
MEMORY { mem : ORIGIN = 0, LENGTH = 16K }
SECTIONS {
  .text : { *(.text.start) *(.text*) } > mem
  .rodata : { *(.rodata*) *(.srodata*) } > mem
  .data : { *(.data*) *(.sdata*) } > mem
  .bss : { *(.bss*) *(.sbss*) *(COMMON) } > mem
}
