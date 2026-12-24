/* SPDX-License-Identifier: GPL-3.0-or-later */
OUTPUT_ARCH(m68k)
ENTRY(start)
SECTIONS
{
    . = 0xfc0000;
    .text : { *(.reset) *(.text*) *(.rodata*) . = ALIGN(4); image_end = .; }
    .data : { *(.data*) }
    . = 0x800;
    .bss (NOLOAD) : { *(.bss*) *(COMMON) }
    ASSERT(SIZEOF(.data) == 0, "initialised variables have no place in ROM")
    /DISCARD/ : { *(.note*) *(.comment*) *(.eh_frame*) }
}
