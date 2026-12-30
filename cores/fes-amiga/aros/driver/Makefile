# SPDX-License-Identifier: GPL-3.0-or-later
# Builds AmigaNext.card, which is committed so that making a disk needs no 68000 compiler: make -C <this directory>
CROSS ?= m68k-linux-gnu-
PYTHON ?= python3
BUILD ?= build
CFLAGS := -m68020-60 -msoft-float -Os -std=gnu11 -fomit-frame-pointer -ffreestanding -fno-pic -fno-common -nostdlib \
	-fno-tree-loop-distribute-patterns -fno-strict-aliasing -Wall -Wextra -Wno-int-to-pointer-cast

AmigaNext.card: card.S card.c link.ld make_hunk.py Makefile
	@mkdir -p $(BUILD)
	$(CROSS)gcc $(CFLAGS) -c -o $(BUILD)/card.o card.c
	$(CROSS)gcc $(CFLAGS) -c -o $(BUILD)/frame.o card.S
	$(CROSS)ld -q -T link.ld -o $(BUILD)/card.elf $(BUILD)/frame.o $(BUILD)/card.o
	$(PYTHON) make_hunk.py $(BUILD)/card.elf $@
clean:
	rm -rf $(BUILD)
.PHONY: clean
