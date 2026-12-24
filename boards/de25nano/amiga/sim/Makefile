# SPDX-License-Identifier: GPL-3.0-or-later
# Simulations of the Amiga's DE25-Nano layer. They use FES's shared files, so
# they run in an assembled FES tree (see ../README.md): make -C <this directory> TARGET
#   test       everything; needs only Verilator, a C++ compiler and Python
#   lint       Verilator lint of the whole component, with the files Quartus gets
#   memory     the memory controller and image storage on FES's SDRAM chip model
#   input      keyboard, mouse and pads
#   pal, ntsc  the whole board: takes the diagnostic ROM from the host, boots it
#              from SDRAM and compares every picture and sound sample that
#              reaches the host's memory; ntsc also has a disk (board_tb.cpp)
#   plus       the same for the A500+
VERILATOR ?= verilator
PYTHON ?= python3
BUILD ?= build
JOBS ?= $(shell nproc)

override BUILD := $(abspath $(BUILD))
HERE := $(CURDIR)
MISTEROSS := $(abspath ../../../..)
FES := $(MISTEROSS)/boards/de25nano
CHIP := $(MISTEROSS)/cores/fes-common/sim/sdram/fes_sdram_chip.v
AMIGA := $(MISTEROSS)/cores/fes-amiga
RTL := $(wildcard ../*.sv) $(wildcard $(AMIGA)/rtl/*.sv) $(wildcard $(AMIGA)/rtl/cpu68000/*.sv)
STAGE := $(BUILD)/component
DIAGNOSTIC := --rom $(AMIGA)/diagnostic/a500_diag.hex --font $(AMIGA)/diagnostic/font.txt

ifeq ($(wildcard $(FES)/machine/board.py),)
$(error $(MISTEROSS) has no FES in it: assemble the tree first, as ../README.md says)
endif

WARNINGS := -Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY -Wno-DECLFILENAME
# Newer versions warn about a register with a power-up value; older ones don't know the warning.
WARNINGS += $(shell $(VERILATOR) -Wno-PROCASSINIT --version >/dev/null 2>&1 && echo -Wno-PROCASSINIT)
SIMFLAGS := --cc --exe --build -j $(JOBS) -O3 -CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2"
ntsc_model := -DFES_AMIGA_NTSC "-GFLOPPY=1'b1"
ntsc_run := --ntsc --disk
plus_model := -DFES_AMIGA_500PLUS
plus_run := --plus

.PHONY: test lint lint-pal lint-ntsc lint-plus memory input pal ntsc plus clean
test: lint memory input pal ntsc plus

# The files are written again only where they differ, so their ages stay right.
$(STAGE)/sources.f: stage.py ../build.py ../fes_de25_amiga_standard_hw.tcl $(RTL)
	@mkdir -p $(BUILD)
	$(PYTHON) stage.py $(STAGE)
	@touch $@

# FES's shared modules take some resets both on and off the clock.
lint: lint-pal lint-ntsc lint-plus
lint-pal lint-ntsc lint-plus: lint-%: $(STAGE)/sources.f
	$(VERILATOR) --lint-only $(WARNINGS) -Wno-SYNCASYNCNET $($*_model) -I$(STAGE) -I$(STAGE)/generated \
		--top-module fes_de25_amiga_standard -f $<

memory: $(BUILD)/memory/Vmemory_top
	$<
$(BUILD)/memory/Vmemory_top: ../amiga_board_pkg.sv ../amiga_store.sv ../amiga_sdram.sv memory_top.sv memory_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) -Wno-BLKSEQ --x-initial fast --top-module memory_top \
		--Mdir $(@D) $(filter %.sv, $^) -v $(CHIP) $(HERE)/memory_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

input: $(BUILD)/input/Vamiga_input
	$<
$(BUILD)/input/Vamiga_input: ../amiga_input.sv input_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) --top-module amiga_input --Mdir $(@D) $< $(HERE)/input_tb.cpp \
		> $(@D).log || { tail -40 $(@D).log; exit 1; }

# The simulation top leaves ports open; lint checks the component on its own.
pal ntsc plus: %: $(BUILD)/%/Vboard_top
	$< $(DIAGNOSTIC) $($*_run)
$(BUILD)/pal/Vboard_top $(BUILD)/ntsc/Vboard_top $(BUILD)/plus/Vboard_top: $(BUILD)/%/Vboard_top: $(STAGE)/sources.f board_top.sv board_tb.cpp
	$(VERILATOR) $(SIMFLAGS) $($*_model) --x-assign unique --x-initial unique --no-timing -Wno-fatal -Wno-lint \
		-Wno-style -I$(STAGE) -I$(STAGE)/generated --top-module board_top --Mdir $(@D) -f $< board_top.sv \
		$(CHIP) $(HERE)/board_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

clean:
	rm -rf $(BUILD)
