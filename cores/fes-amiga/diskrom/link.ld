/* SPDX-License-Identifier: GPL-3.0-or-later */
OUTPUT_ARCH(m68k)
ENTRY(start)
SECTIONS
{
    . = 0;
    .text : { *start.o(.text) *(.text*) *(.rodata*) . = ALIGN(4); image_end = .; }
    .data : { *(.data*) *(.got*) *(.bss*) *(COMMON) }
    ASSERT(SIZEOF(.data) == 0, "variables have no place in ROM")
    ASSERT(image_end <= 0x4000, "the ROM is 16 KiB")
    /DISCARD/ : { *(.note*) *(.comment*) *(.eh_frame*) }
}
