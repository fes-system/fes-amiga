# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the graphics driver AmigaNext.card and the sound driver amiganext.audio with its modes and AHI's settings. They are
# committed so that making a disk needs no 68000 compiler: make -C <this directory>
CROSS ?= m68k-linux-gnu-
PYTHON ?= python3
BUILD ?= build
CFLAGS := -m68020-60 -msoft-float -Os -std=gnu11 -fomit-frame-pointer -ffreestanding -fno-pic -fno-common -nostdlib \
	-fno-tree-loop-distribute-patterns -fno-strict-aliasing -Wall -Wextra -Wno-int-to-pointer-cast

all: AmigaNext.card amiganext.audio AMIGANEXT
AmigaNext.card: card.S card.c
amiganext.audio: audio.S audio.c
AmigaNext.card amiganext.audio: link.ld make_hunk.py Makefile
	@mkdir -p $(BUILD)
	$(CROSS)gcc $(CFLAGS) -c -o $(BUILD)/code.o $(filter %.c, $^)
	$(CROSS)gcc $(CFLAGS) -c -o $(BUILD)/frame.o $(filter %.S, $^)
	$(CROSS)ld -q -T link.ld -o $(BUILD)/driver.elf $(BUILD)/frame.o $(BUILD)/code.o
	$(PYTHON) make_hunk.py $(BUILD)/driver.elf $@
AMIGANEXT: make_audio.py Makefile
	$(PYTHON) make_audio.py $@ ahi.prefs
clean:
	rm -rf $(BUILD)
.NOTPARALLEL:
.PHONY: all clean
