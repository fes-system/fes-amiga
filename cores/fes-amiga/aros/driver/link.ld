SECTIONS { . = 0; .text : { *(.text*) *(.rodata*) *(.data*) *(.bss*) *(COMMON) . = ALIGN(4); end = .; } /DISCARD/ : { *(*) } }
