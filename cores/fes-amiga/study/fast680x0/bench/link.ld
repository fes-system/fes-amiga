SECTIONS { . = 0x07000000; .text : { start.o(.text) *(.text*) *(.rodata*) } .data : { *(.data*) } .bss : { *(.bss*) *(COMMON) } }
