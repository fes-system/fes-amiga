# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the diagnostic ROM: make -C <this directory> TARGET
#   hex    a500_diag.hex, which is committed, so that simulations need no 68000 compiler
#   rom    ../fes/smoke.rom, the same as 256 KB in place of Kickstart, committed for FES's kit test
CROSS ?= m68k-linux-gnu-
PYTHON ?= python3
BUILD ?= build
CFLAGS := -m68000 -Os -std=gnu11 -fomit-frame-pointer -ffreestanding -fno-builtin -fno-pic -no-pie -nostdlib \
	--param=min-pagesize=0 -fno-tree-loop-distribute-patterns -fno-toplevel-reorder -Wall -Wextra -Wno-parentheses -Wno-main \
	-Wl,-T,link.ld -Wl,--build-id=none -Wl,--no-warn-rwx-segments -Wl,-z,noexecstack

.PHONY: hex rom clean
hex: a500_diag.hex
rom: ../fes/smoke.rom

$(BUILD)/a500_diag.bin: start.S main.c fpu.S link.ld font.txt mkfont.py Makefile
	@mkdir -p $(BUILD)
	$(PYTHON) mkfont.py font.txt > $(BUILD)/font.h
	$(CROSS)as -m68030 -m68881 -o $(BUILD)/fpu.o fpu.S
	$(CROSS)gcc $(CFLAGS) -I$(BUILD) -o $(BUILD)/a500_diag.elf start.S main.c $(BUILD)/fpu.o
	$(CROSS)objcopy -O binary -j .text $(BUILD)/a500_diag.elf $@

a500_diag.hex: $(BUILD)/a500_diag.bin mkrom.py
	$(PYTHON) mkrom.py $< $@ "built by make hex with gcc $(shell $(CROSS)gcc -dumpfullversion)"
../fes/smoke.rom: $(BUILD)/a500_diag.bin mkrom.py
	$(PYTHON) mkrom.py $< $@

clean:
	rm -rf $(BUILD)
