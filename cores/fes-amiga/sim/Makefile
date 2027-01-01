# SPDX-License-Identifier: GPL-3.0-or-later
# Simulations of the FES Amiga chipset. Run from anywhere: make -C <this directory> TARGET
# machine and vats need FES's shared 68000, and a1200, boot and boot-cd32 its 68EC020. An
# assembled FES tree has them. Elsewhere, name them: M68000 and M68020 are
# <a clone of fes>/sources/misteross/cores/fes-common/rtl/m68000 and .../m68020
#   test       lint, chips, ata and machine; needs only Verilator and a C++ compiler
#   lint       Verilator lint of the machine, the hard disk and the expansion boards
#   chips      each chip against software models, as a PAL and an NTSC machine (chips_tb.cpp)
#   tracks     a drive's head over an image of raw tracks, against a model (tracks_tb.cpp)
#   ata        the hard disk behind a driver's bus cycles (ata_tb.cpp)
#   machine    the diagnostic ROM on the whole machine with the FES 68000, on the NTSC
#              one with fast RAM and a hard disk, and on an A600 with a hard disk (machine_tb.cpp)
#   a1200      Lisa against a model (lisa_tb.cpp), and random AGA pictures on the whole
#              A1200 with the FES 68EC020 (a1200_scenes.cpp)
#   gary       an A4000's Fat Gary and Ramsey (fat_gary_tb.cpp)
#   sound      the AmigaNext's sound part against a model (sound_tb.cpp)
#   cd32       Akiko, the drive, the save memory and the pad against models (cd32_chips_tb.cpp)
#   boot-cd32  the CD32 with its two ROMs and a disc (cd32_tb.cpp)
#   boot       a 512 KB Kickstart on the A1200: make boot ROM=<file> (a1200_tb.cpp)
#   boot-030   the same with the 68030 card, and its SDRAM on the DE25-Nano (boards/de25nano/amiga)
#   boot-030fpu   and with the card's FPU
#   boot-a4000    an A4000's Kickstart on the A4000 with its 68030, FPU and SDRAM
#   fast       random programs on the A4000's fast processor card, with its cache and SDRAM (fast_card_tb.cpp)
#   boot-a4000fast  the A4000's Kickstart with that card
#   boot-amiganext  AROS on it: aros-rom.bin and then aros-ext.bin in one file (docs/amiganext.md)
#   vats       the test disks of vAmigaTS against the vAmiga emulator's pictures (vats.py), on an
#              A500, one with an ECS Agnus and an A500+:
#              make vats VATS=<a clone of vAmigaTS> [PATTERNS='Copper/ bltint'] [VATS_CHIPS=ocs]
#              Takes more than an hour, and also needs Python and a 68000 assembler
VERILATOR ?= verilator
CROSS ?= m68k-linux-gnu-
PYTHON ?= python3
BUILD ?= build
JOBS ?= $(shell nproc)
VATS_CHIPS ?= ocs ecs plus
BLITS ?= 1500
SCENES ?= 16

RTL := ../rtl
# The processor cards need their processors, so only the runs that have those take them.
CHIPS := $(RTL)/amiga_pkg.sv $(filter-out $(RTL)/amiga_pkg.sv $(RTL)/a1230_card.sv $(RTL)/fast_card.sv, $(wildcard $(RTL)/*.sv))
M68000 ?= ../../fes-common/rtl/m68000
CPU := $(addprefix $(M68000)/, m68000_pkg.sv m68000_ucode.sv m68000_decode.sv m68000_alu.sv \
	m68000_muldiv.sv m68000_bus.sv m68000.sv)
WARNINGS := -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY
# Newer versions warn about a register with a power-up value; older ones don't know the warning.
WARNINGS += $(shell $(VERILATOR) -Wno-PROCASSINIT --version >/dev/null 2>&1 && echo -Wno-PROCASSINIT)
# The simulation tops leave ports open and mix widths; the RTL is linted on its own.
SIMFLAGS := --cc --exe --build -j $(JOBS) -O3 --x-assign unique --x-initial unique --no-timing -Wno-fatal \
	-Wno-lint -Wno-style --top-module a500_sim_top -CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2"

.PHONY: test lint chips tracks ata machine a1200 cd32 gary sound lisa scenes boot boot-030 boot-030fpu boot-a4000 boot-a4000fast boot-amiganext boot-cd32 fast vats clean
test: lint chips tracks ata machine a1200 cd32 gary sound fast
a1200: lisa scenes

lint:
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a500_machine $(CHIPS)
	$(VERILATOR) --lint-only $(WARNINGS) --top-module ata_drive $(RTL)/ata_drive.sv
	$(VERILATOR) --lint-only $(WARNINGS) --top-module zorro $(RTL)/zorro.sv $(RTL)/disk_rom.sv
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a1200_machine $(CHIPS)
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a1200_machine "-GCD32=1'b1" $(CHIPS)
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a1200_machine "-GA4000=1'b1" $(CHIPS)
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a1200_fast_ram $(RTL)/a1200_fast_ram.sv
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a1230_card $(CPU030) $(RTL)/a1230_card.sv
	$(VERILATOR) --lint-only $(WARNINGS) --top-module fast_card $(FAST68K) $(RTL)/fast_card.sv
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a1230_card "-GFPU=1'b1" $(CPU030) $(RTL)/a1230_card.sv
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a1230_card "-GFPU=1'b1" "-GA4000=1'b1" $(CPU030) $(RTL)/a1230_card.sv

$(BUILD)/chips/Va500_sim_top: $(CHIPS) a500_sim_top.sv tests.vlt chips_tb.cpp bus.h models.h
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) --Mdir $(BUILD)/chips tests.vlt $(CHIPS) a500_sim_top.sv $(abspath chips_tb.cpp) \
		> $(BUILD)/chips.log || { tail -40 $(BUILD)/chips.log; exit 1; }

# The runs are independent, so they share the processors.
CHIP_RUNS := 'beam cia contention copper inputs memory modes' 'audio diskport serial' disk headchange 'rawdisk --seed 1' 'rawdisk --seed 2' keyboard '--count $(BLITS) blitter' \
	'--count $(SCENES) --seed 1 display' '--count $(SCENES) --seed 1001 display'
# The same as an A500+, without what no chip type changes.
ECS_RUNS := 'ecs gayle' 'beam contention copper memory' '--count $(BLITS) blitter' '--count $(SCENES) --seed 1 display'
chips: $(BUILD)/chips/Va500_sim_top
	@for tv in '' --ntsc; do for run in $(CHIP_RUNS); do echo "$$tv $$run"; done; \
		for run in $(ECS_RUNS); do echo "$$tv --ecs $$run"; done; done | xargs -P $(JOBS) -L 1 $<

$(BUILD)/tracks/Vfloppy_tracks: $(RTL)/floppy_tracks.sv tests.vlt tracks_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 $(WARNINGS) -Wno-fatal --x-assign unique --x-initial unique \
		--top-module floppy_tracks -CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2" --Mdir $(@D) \
		tests.vlt $< $(abspath tracks_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }
tracks: $(BUILD)/tracks/Vfloppy_tracks
	@for seed in 1 2 3 4; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<

$(BUILD)/ata/Vata_drive: $(RTL)/ata_drive.sv ata_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 $(WARNINGS) --x-assign unique --x-initial unique \
		--top-module ata_drive -CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2" --Mdir $(@D) \
		$< $(abspath ata_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }
ata: $(BUILD)/ata/Vata_drive
	@for seed in 1 2; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<

# The last picture shows what the diagnostic measured, so its checksum guards the
# timing of the whole machine. It changes with the ROM: look at the new picture
# (--picture FILE.ppm) before writing down the new number.
$(BUILD)/machine/Va500_sim_top: $(CHIPS) $(CPU) a500_sim_top.sv machine_tb.cpp bus.h models.h
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) -DCPU_M68000 --Mdir $(BUILD)/machine $(CHIPS) $(CPU) a500_sim_top.sv \
		$(abspath machine_tb.cpp) > $(BUILD)/machine.log || { tail -40 $(BUILD)/machine.log; exit 1; }

machine: $(BUILD)/machine/Va500_sim_top
	@for run in '--expect f042a937' '--ntsc --fast 8 --hdf noise --expect 1ee5112e' \
			'--ecs --gayle --chip-ram 1024 --no-slow-ram --hdf noise --expect 1868ae05'; do echo "--rom ../diagnostic/a500_diag.hex $$run"; done \
		| xargs -P $(JOBS) -L 1 $<

# The A1200. Lisa alone against a model and beside Denise, then random scenes with
# DMA and the 68EC020. boot runs a Kickstart, which is not in the repository.
A1200_RTL := $(filter-out %/a500_machine.sv %/gary.sv %/denise.sv, $(CHIPS))
M68020 ?= ../../fes-common/rtl/m68020
CPU020 := $(addprefix $(M68020)/, m68020_pkg.sv m68020_decode.sv m68020_alu.sv m68020_muldiv.sv m68020_bus.sv \
	m68020_fetch.sv m68030_clocks.sv m68030_ram.sv m68030_mmu.sv m68030_bus.sv m680x0.sv m68020.sv)
LISA_LINES ?= 2000
A1200_SCENES ?= 20

$(BUILD)/lisa/Vlisa_sim_top: $(CHIPS) lisa_sim_top.sv lisa_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(subst a500_sim_top,lisa_sim_top,$(SIMFLAGS)) --Mdir $(BUILD)/lisa $(RTL)/amiga_pkg.sv $(RTL)/lisa.sv \
		$(RTL)/denise.sv lisa_sim_top.sv $(abspath lisa_tb.cpp) > $(BUILD)/lisa.log || { tail -40 $(BUILD)/lisa.log; exit 1; }

lisa: $(BUILD)/lisa/Vlisa_sim_top
	@for run in 'aga --seed 1' 'aga --seed 2' 'denise --seed 1' 'denise --seed 2'; do echo "$$run --lines $(LISA_LINES)"; done \
		| xargs -P $(JOBS) -L 1 $<

$(BUILD)/scenes/Va1200_sim_top $(BUILD)/boot/Va1200_sim_top: $(CHIPS) $(CPU020) a1200_sim_top.sv a1200_scenes.cpp a1200_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(subst a500_sim_top,a1200_sim_top,$(SIMFLAGS)) --Mdir $(@D) $(A1200_RTL) $(CPU020) a1200_sim_top.sv \
		$(abspath $(if $(findstring boot,$@),a1200_tb.cpp,a1200_scenes.cpp)) > $(@D).log || { tail -40 $(@D).log; exit 1; }

scenes: $(BUILD)/scenes/Va1200_sim_top
	@for seed in 1 2 3 4; do echo "--seed $$seed --count $(A1200_SCENES)"; done | xargs -P $(JOBS) -L 1 $<

# What an A4000 has in Gayle's place.
gary: $(BUILD)/gary/Vfat_gary
	$<
$(BUILD)/gary/Vfat_gary: $(RTL)/fat_gary.sv fat_gary_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 $(WARNINGS) --x-assign unique --x-initial unique \
		-CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2" --top-module fat_gary --Mdir $(@D) \
		$< $(abspath fat_gary_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }

# What the AmigaNext's board has for sound.
sound: $(BUILD)/sound/Vboard_sound
	@for seed in 1 2 3 4; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<
$(BUILD)/sound/Vboard_sound: $(RTL)/board_sound.sv sound_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 $(WARNINGS) --x-assign unique --x-initial unique \
		-CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2" --top-module board_sound --Mdir $(@D) \
		$< $(abspath sound_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }

# What a CD32 has beside an A1200, against models.
cd32: $(BUILD)/cd32_chips/Vcd32_chips_top
	@for seed in 1 2 3 4; do echo "--seed $$seed"; done | xargs -P $(JOBS) -L 1 $<
$(BUILD)/cd32_chips/Vcd32_chips_top: $(addprefix $(RTL)/,amiga_pkg.sv akiko.sv cd32_drive.sv eeprom_24c08.sv cd32_pad.sv \
		paula.sv paula_audio.sv paula_disk.sv) cd32_chips_top.sv cd32_chips_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 $(WARNINGS) --x-assign unique --x-initial unique \
		-CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2" --top-module cd32_chips_top --Mdir $(@D) \
		$(filter %.sv, $^) $(abspath cd32_chips_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }

# The CD32: the same top with its other half. boot-cd32 needs its two ROMs, and takes a disc.
$(BUILD)/cd32/Va1200_sim_top: $(CHIPS) $(CPU020) a1200_sim_top.sv cd32.vlt cd32_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(subst a500_sim_top,a1200_sim_top,$(SIMFLAGS)) "-GCD32=1'b1" --Mdir $(@D) cd32.vlt $(A1200_RTL) $(CPU020) \
		a1200_sim_top.sv $(abspath cd32_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }

boot-cd32: $(BUILD)/cd32/Va1200_sim_top
	$< --rom $(ROM) --ext $(EXT) $(if $(DISC),--disc $(DISC)) --frames 400 --picture $(BUILD)/cd32.ppm

# The 68030 card: the DE25-Nano's memory controllers and FES's model of its SDRAM chips are part of this one.
CPU030 := $(filter-out %/m68020.sv, $(CPU020)) $(M68020)/m68030.sv \
	$(addprefix $(M68020)/../m68882/, m68882_rom.sv m68882_engine.sv m68882.sv)
BOARD ?= ../../../boards/de25nano/amiga
SDRAM_CHIP ?= $(M68020)/../../sim/sdram/fes_sdram_chip.v
$(BUILD)/boot030/Va1200_sim_top $(BUILD)/boot030fpu/Va1200_sim_top $(BUILD)/boot_a4000/Va1200_sim_top: $(CHIPS) $(CPU030) $(RTL)/a1230_card.sv $(BOARD)/a1200_sdram.sv $(BOARD)/a1230_sdram.sv $(SDRAM_CHIP) a1200_sim_top.sv card.vlt a1200_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(subst a500_sim_top,a1200_sim_top,$(SIMFLAGS)) -DA1200_CARD -CFLAGS -DA1200_CARD=1 $(if $(findstring fpu,$@),"-GFPU=1'b1") $(if $(findstring a4000,$@),"-GFPU=1'b1" "-GA4000=1'b1") --Mdir $(@D) card.vlt $(A1200_RTL) $(CPU030) $(RTL)/a1230_card.sv \
		$(BOARD)/a1200_sdram.sv $(BOARD)/a1230_sdram.sv $(SDRAM_CHIP) a1200_sim_top.sv $(abspath a1200_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }

# FES's fast 680x0 on its card.
FAST68K := $(addprefix $(M68020)/../fast68k/, $(addsuffix .sv, $(addprefix fast68k, _pkg _ram _fpa _fpu _front _decode _alu _slow _mem _seq) fast68k))
FAST_TESTS ?= $(M68020)/../../sim/fast68k
FAST_CARD := $(FAST68K) $(RTL)/fast_card.sv $(BOARD)/a1200_sdram.sv $(BOARD)/fast_card_sdram.sv $(SDRAM_CHIP)
$(BUILD)/boot_a4000fast/Va1200_sim_top $(BUILD)/boot_amiganext/Va1200_sim_top: $(CHIPS) $(FAST_CARD) a1200_sim_top.sv a1200_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(subst a500_sim_top,a1200_sim_top,$(SIMFLAGS)) -DA1200_CARD -DFAST_CARD -CFLAGS "-DA1200_CARD=1 -DFAST_CARD=1 $(if $(findstring next,$@),-DEXT_ROM=1)" "-GA4000=1'b1" $(if $(findstring next,$@),"-GEXT_ROM=1'b1") \
		--Mdir $(@D) $(A1200_RTL) $(FAST_CARD) a1200_sim_top.sv $(abspath a1200_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }
boot-a4000fast: $(BUILD)/boot_a4000fast/Va1200_sim_top
	$< --rom $(ROM) --frames 130 --picture $(BUILD)/boot_a4000fast.ppm
boot-amiganext: $(BUILD)/boot_amiganext/Va1200_sim_top
	$< --rom $(ROM) --frames 80 --picture $(BUILD)/boot_amiganext.ppm

$(BUILD)/fast_card/Vfast_card_sim_top: $(FAST_CARD) fast_card_sim_top.sv fast_card.vlt fast_card_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(subst a500_sim_top,fast_card_sim_top,$(SIMFLAGS)) --Mdir $(@D) fast_card.vlt $(FAST_CARD) fast_card_sim_top.sv \
		$(abspath fast_card_tb.cpp) > $(@D).log || { tail -40 $(@D).log; exit 1; }
$(BUILD)/fast_images/dense.bin: $(FAST_TESTS)/images.tar.xz
	@mkdir -p $(@D)
	$(PYTHON) -m tarfile -e $< $(@D)
	@touch $@
# CACR, then the size of the pages of which every second one is in the fast RAM, and the rest of the bench's options.
define FAST_RUNS
0 0 --seed 1
0x80008000 0 --seed 2 --irq
0x80008001 8192 --seed 3 --irq
0x80008000 4096 --seed 4
endef
export FAST_RUNS
fast: $(BUILD)/fast_card/Vfast_card_sim_top $(BUILD)/fast_images/dense.bin
	@echo "$$FAST_RUNS" | xargs -P $(JOBS) -L 1 sh -c 't=$(BUILD)/fast_images/$$2$$0.$$1; c=$$0; u=$$1; shift; d=$(BUILD)/fast_images; \
		p=; test $$u = 0 || p=$$d/fast-paging-amiga.bin; $(PYTHON) $(FAST_TESTS)/start.py $$d/dense.bin $$t.bin $$c $$p || exit 255; \
		$< $$t.bin $$t.out --cacr $$c --unit $$u "$$@" > $$t.log || { echo "$$c $$u $$*"; cat $$t.log; exit 255; }; \
		$(PYTHON) $(FAST_TESTS)/../m68020/compare.py $$t.out $$d/dense.expected || { echo "$$c $$u $$*"; exit 255; }'

boot-030: $(BUILD)/boot030/Va1200_sim_top
	$< --rom $(ROM) --frames 130 --picture $(BUILD)/boot030.ppm
boot-030fpu: $(BUILD)/boot030fpu/Va1200_sim_top
	$< --rom $(ROM) --frames 130 --picture $(BUILD)/boot030fpu.ppm
boot-a4000: $(BUILD)/boot_a4000/Va1200_sim_top
	$< --rom $(ROM) --frames 130 --picture $(BUILD)/boot_a4000.ppm

boot: $(BUILD)/boot/Va1200_sim_top
	$< --rom $(ROM) --frames 130 --picture $(BUILD)/boot.ppm

$(BUILD)/vats/Va500_sim_top: $(CHIPS) $(CPU) a500_sim_top.sv vats_tb.cpp
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) -DCPU_M68000 --Mdir $(BUILD)/vats $(CHIPS) $(CPU) a500_sim_top.sv \
		$(abspath vats_tb.cpp) > $(BUILD)/vats.log || { tail -40 $(BUILD)/vats.log; exit 1; }
$(BUILD)/vats_boot.bin: vats_boot.S
	@mkdir -p $(BUILD)
	$(CROSS)as -m68000 -o $(BUILD)/vats_boot.o $<
	$(CROSS)objcopy -O binary $(BUILD)/vats_boot.o $@
vats: $(BUILD)/vats/Va500_sim_top $(BUILD)/vats_boot.bin
	@test -n "$(VATS)" || { echo "VATS= must name a clone of https://github.com/dirkwhoffmann/vAmigaTS"; exit 2; }
	@bad=0; for chips in $(VATS_CHIPS); do echo "$$chips:"; \
		$(PYTHON) vats.py --chips $$chips --tests "$(VATS)" --sim $< --boot $(BUILD)/vats_boot.bin --jobs $(JOBS) \
		$(PATTERNS) || bad=1; done; exit $$bad

clean:
	rm -rf $(BUILD)
