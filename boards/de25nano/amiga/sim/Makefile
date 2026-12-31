# SPDX-License-Identifier: GPL-3.0-or-later
# Simulations of the Amiga's DE25-Nano layer. They use FES's shared files, so
# they run in an assembled FES tree (see ../README.md): make -C <this directory> TARGET
#   test       everything; needs only Verilator, a C++ compiler and Python. Split for CI:
#   test-aga   the whole boards of the A1200s and the CD32, test-a4000 those of the A4000s and AmigaNext (CI runs a4000, fast and next separately), and test-rest
#   lint       Verilator lint of the whole component, with the files Quartus gets
#   memory     the memory controller and image storage on FES's SDRAM chip model
#   a1200-memory   the same for the A1200's memory controller, and for the 68030 card's
#   disks      hard disk and floppies between the host's operations and its memory
#   graphics   the AmigaNext's graphics board, its blitter and its picture, beside a capture and a disk
#   cd         the CD32's disc between the same two
#   save       the CD32's save memory between its machine and the host's memory
#   input      keyboard, mouse and pads
#   picture    the picture through switches between 50 and 60 Hz
#   pal, ntsc  the whole board: takes the diagnostic ROM from the host, boots it
#              from SDRAM and compares every picture and sound sample that
#              reaches the host's memory (board_tb.cpp)
#   plus, a600, a1200, a1230, fpu, a4000, fast, next, cd32  the same for the A500+, the A600, the A1200, one with the 68030
#              card, that with an FPU, the A4000, that with the fast 680x0, the AmigaNext, and the CD32
#   a1200-ntsc, cd32-ntsc  the A1200 and the CD32 in NTSC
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
RTL := $(wildcard ../*.sv) $(wildcard $(AMIGA)/rtl/*.sv) $(wildcard $(MISTEROSS)/cores/fes-common/rtl/m68000/*.sv) \
	$(wildcard $(MISTEROSS)/cores/fes-common/rtl/m68020/*.sv) \
	$(wildcard $(MISTEROSS)/cores/fes-common/rtl/m68882/*.sv) \
	$(wildcard $(MISTEROSS)/cores/fes-common/rtl/fast68k/*.sv)
STAGE := $(BUILD)/component
DIAGNOSTIC := --rom $(AMIGA)/diagnostic/a500_diag.hex --font $(AMIGA)/diagnostic/font.txt

ifeq ($(wildcard $(FES)/machine/board.py),)
$(error $(MISTEROSS) has no FES in it: assemble the tree first, as ../README.md says)
endif

WARNINGS := -Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY -Wno-DECLFILENAME
# Newer versions warn about a register with a power-up value; older ones don't know the warning.
WARNINGS += $(shell $(VERILATOR) -Wno-PROCASSINIT --version >/dev/null 2>&1 && echo -Wno-PROCASSINIT)
SIMFLAGS := --cc --exe --build -j $(JOBS) -O3 -CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2"
ntsc_model := -DFES_AMIGA_NTSC
ntsc_run := --ntsc
plus_model := -DFES_AMIGA_500PLUS
plus_run := --plus
a600_model := -DFES_AMIGA_600
a600_run := --a600
a1200_model := -DFES_AMIGA_1200
a1200_run := --a1200
a1200-ntsc_model := -DFES_AMIGA_1200_NTSC
a1200-ntsc_run := --a1200 --ntsc
a1230_model := -DFES_AMIGA_1200_030
a1230_run := --card
fpu_model := -DFES_AMIGA_1200_030_FPU
fpu_run := --card
a4000_model := -DFES_AMIGA_4000
a4000_run := --a4000
fast_model := -DFES_AMIGA_4000_FAST
fast_run := --fast
next_model := -DFES_AMIGA_NEXT
next_run := --next
cd32_model := -DFES_AMIGA_CD32
cd32_run := --cd32
cd32-ntsc_model := -DFES_AMIGA_CD32_NTSC
cd32-ntsc_run := --cd32 --ntsc

.PHONY: test test-rest test-aga test-a4000 lint lint-pal lint-ntsc lint-plus lint-a600 lint-a1200 lint-a1230 lint-fpu lint-a4000 lint-fast lint-next lint-cd32 memory a1200-memory disks graphics cd save input picture pal ntsc plus a600 a1200 a1230 fpu a4000 fast next cd32 a1200-ntsc cd32-ntsc clean
test: test-rest test-aga test-a4000
test-rest: lint memory a1200-memory disks graphics cd save input picture pal ntsc plus a600
test-aga: a1200 a1200-ntsc a1230 fpu cd32 cd32-ntsc
test-a4000: a4000 fast next

# The files are written again only where they differ, so their ages stay right.
$(STAGE)/sources.f: stage.py ../build.py ../fes_de25_amiga_standard_hw.tcl $(RTL)
	@mkdir -p $(BUILD)
	$(PYTHON) stage.py $(STAGE)
	@touch $@

# FES's shared modules take some resets both on and off the clock.
lint: lint-pal lint-ntsc lint-plus lint-a600 lint-a1200 lint-a1230 lint-fpu lint-a4000 lint-fast lint-next lint-cd32
lint-pal lint-ntsc lint-plus lint-a600 lint-a1200 lint-a1230 lint-fpu lint-a4000 lint-fast lint-next lint-cd32: lint-%: $(STAGE)/sources.f
	$(VERILATOR) --lint-only $(WARNINGS) -Wno-SYNCASYNCNET $($*_model) -I$(STAGE) -I$(STAGE)/generated \
		--top-module fes_de25_amiga_standard -f $<

memory: $(BUILD)/memory/Vmemory_top
	$<
$(BUILD)/memory/Vmemory_top: ../amiga_board_pkg.sv ../amiga_firmware.sv ../amiga_memory_clear.sv ../amiga_sdram.sv memory_top.sv memory_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) -Wno-BLKSEQ --x-initial unique --top-module memory_top \
		--Mdir $(@D) $(filter %.sv, $^) -v $(CHIP) $(HERE)/memory_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

a1200-memory: $(BUILD)/a1200_memory/Va1200_memory_top
	$<
$(BUILD)/a1200_memory/Va1200_memory_top: ../a1200_sdram.sv ../a1230_sdram.sv a1200_memory_top.sv a1200_memory_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) -Wno-BLKSEQ --x-initial unique --top-module a1200_memory_top \
		--Mdir $(@D) $(filter %.sv, $^) -v $(CHIP) $(HERE)/a1200_memory_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

disks: $(BUILD)/disks/Vdisks_top
	@for seed in 1 2 3 4; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<
$(BUILD)/disks/Vdisks_top: ../amiga_board_pkg.sv ../amiga_disks.sv ../amiga_disk_link.sv ../amiga_window.sv disks_top.sv disks_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) --x-assign unique --x-initial unique -I$(MISTEROSS)/cores/fes-common/generated \
		-I$(FES)/pc386/generated --top-module disks_top --Mdir $(@D) $(filter %.sv, $^) $(HERE)/disks_tb.cpp \
		> $(@D).log || { tail -40 $(@D).log; exit 1; }

graphics: $(BUILD)/graphics/Vgraphics_top
	@for seed in 1 2 3 4 5 6 7 8; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<
$(BUILD)/graphics/Vgraphics_top: $(AMIGA)/rtl/gfx_port.sv $(AMIGA)/rtl/gfx_board.sv ../amiga_screen.sv ../amiga_window.sv graphics_top.sv graphics_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) --x-assign unique --x-initial unique --top-module graphics_top --Mdir $(@D) \
		$(filter %.sv, $^) $(HERE)/graphics_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

cd: $(BUILD)/cd/Vcd_top
	@for seed in 1 2 3 4; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<
$(BUILD)/cd/Vcd_top: ../amiga_cd_unit.sv ../amiga_cd_link.sv cd_top.sv cd_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) --x-assign unique --x-initial unique -I$(MISTEROSS)/cores/fes-common/generated \
		--top-module cd_top --Mdir $(@D) $(filter %.sv, $^) $(HERE)/cd_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

save: $(BUILD)/save/Vsave_top
	@for seed in 1 2 3 4; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<
$(BUILD)/save/Vsave_top: ../amiga_save_memory.sv ../amiga_window.sv $(AMIGA)/rtl/eeprom_24c08.sv save_top.sv save_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) --x-assign unique --x-initial unique -I$(MISTEROSS)/cores/fes-common/generated \
		--top-module save_top --Mdir $(@D) $(filter %.sv, $^) $(HERE)/save_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

input: $(BUILD)/input/Vamiga_input $(BUILD)/input_cd32/Vamiga_input
	$<
	$(BUILD)/input_cd32/Vamiga_input
$(BUILD)/input_cd32/Vamiga_input: INPUT := "-GCD32=1'b1" -CFLAGS -DCD32=1
$(BUILD)/input/Vamiga_input $(BUILD)/input_cd32/Vamiga_input: ../amiga_input.sv input_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) $(INPUT) --top-module amiga_input --Mdir $(@D) $< $(HERE)/input_tb.cpp \
		> $(@D).log || { tail -40 $(@D).log; exit 1; }

picture: $(BUILD)/picture/Vamiga_picture $(BUILD)/picture_ntsc/Vamiga_picture
	$<
	$(BUILD)/picture_ntsc/Vamiga_picture
$(BUILD)/picture_ntsc/Vamiga_picture: PICTURE := "-GNTSC=1'b1" -CFLAGS -DNTSC=1
$(BUILD)/picture/Vamiga_picture $(BUILD)/picture_ntsc/Vamiga_picture: ../amiga_picture.sv picture_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) $(WARNINGS) $(PICTURE) --top-module amiga_picture --Mdir $(@D) $< $(HERE)/picture_tb.cpp \
		> $(@D).log || { tail -40 $(@D).log; exit 1; }

# The simulation top leaves ports open; lint checks the component on its own.
pal ntsc plus a600 a1200 a1230 fpu a4000 fast next cd32 a1200-ntsc cd32-ntsc: %: $(BUILD)/%/Vboard_top
	$< $(DIAGNOSTIC) $($*_run)
$(BUILD)/pal/Vboard_top $(BUILD)/ntsc/Vboard_top $(BUILD)/plus/Vboard_top $(BUILD)/a600/Vboard_top $(BUILD)/a1200/Vboard_top $(BUILD)/a1230/Vboard_top $(BUILD)/fpu/Vboard_top $(BUILD)/a4000/Vboard_top $(BUILD)/fast/Vboard_top $(BUILD)/next/Vboard_top $(BUILD)/cd32/Vboard_top $(BUILD)/a1200-ntsc/Vboard_top $(BUILD)/cd32-ntsc/Vboard_top: $(BUILD)/%/Vboard_top: $(STAGE)/sources.f board_top.sv board_tb.cpp
	$(VERILATOR) $(SIMFLAGS) $($*_model) --x-assign unique --x-initial unique --no-timing -Wno-fatal -Wno-lint \
		-Wno-style -I$(STAGE) -I$(STAGE)/generated --top-module board_top --Mdir $(@D) -f $< board_top.sv \
		$(CHIP) $(HERE)/board_tb.cpp > $(@D).log || { tail -40 $(@D).log; exit 1; }

clean:
	rm -rf $(BUILD)
