# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the disk controller's boot ROM: make -C <this directory> rom
# The result, ../rtl/disk_rom.sv, is committed, so that nothing else needs a 68000 compiler.
CROSS ?= m68k-linux-gnu-
PYTHON ?= python3
BUILD ?= build
CFLAGS := -m68000 -Os -std=gnu11 -fomit-frame-pointer -ffreestanding -fno-builtin -mpcrel -fpic -nostdlib \
	-fno-tree-loop-distribute-patterns -fno-toplevel-reorder -Wall -Wextra -Wno-parentheses -Wno-implicit-fallthrough \
	-Wno-unused-value -Wl,-T,link.ld -Wl,--build-id=none -Wl,--no-warn-rwx-segments -Wl,-z,noexecstack -Wl,--emit-relocs

.PHONY: rom clean
rom: ../rtl/disk_rom.sv

# It runs at an address that is only known when the machine starts: no absolute ones allowed.
# With -mpcrel the compiler doesn't restore A5, which belongs to the driver's callers.
$(BUILD)/disk_rom.bin: start.S driver.c link.ld Makefile
	@mkdir -p $(BUILD)
	$(CROSS)gcc $(CFLAGS) -c -o $(BUILD)/start.o start.S
	$(CROSS)gcc $(CFLAGS) -c -o $(BUILD)/driver.o driver.c
	$(CROSS)gcc $(CFLAGS) -o $(BUILD)/disk_rom.elf $(BUILD)/start.o $(BUILD)/driver.o -lgcc
	@if $(CROSS)objdump -r $(BUILD)/disk_rom.elf | grep 'R_68K_32 ' | grep -v driver_init; then \
		echo "absolute addresses in the ROM"; exit 1; fi
	@if $(CROSS)objdump -d $(BUILD)/disk_rom.elf | grep '%a5'; then echo "A5 is used in the ROM"; exit 1; fi
	$(CROSS)objcopy -O binary -j .text $(BUILD)/disk_rom.elf $@

../rtl/disk_rom.sv: $(BUILD)/disk_rom.bin mkrom.py
	$(PYTHON) mkrom.py $< "built with gcc $(shell $(CROSS)gcc -dumpfullversion)" > $@.new
	mv $@.new $@

clean:
	rm -rf $(BUILD)
