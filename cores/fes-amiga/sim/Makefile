# SPDX-License-Identifier: GPL-3.0-or-later
# Simulations of the FES Amiga chipset. Run from anywhere: make -C <this directory> TARGET
#   test       lint, chips, ata and machine; needs only Verilator and a C++ compiler
#   lint       Verilator lint of the machine, the hard disk and the expansion boards
#   chips      each chip against software models, as a PAL and an NTSC machine (chips_tb.cpp)
#   ata        the hard disk behind a driver's bus cycles (ata_tb.cpp)
#   machine    the diagnostic ROM on the whole machine with the FES 68000, on the NTSC
#              one with fast RAM and a hard disk, and on an A600 with a hard disk (machine_tb.cpp)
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
CHIPS := $(RTL)/amiga_pkg.sv $(filter-out $(RTL)/amiga_pkg.sv, $(wildcard $(RTL)/*.sv))
CPU := $(addprefix $(RTL)/cpu68000/, m68000_pkg.sv m68000_ucode.sv m68000_decode.sv m68000_alu.sv \
	m68000_muldiv.sv m68000_bus.sv m68000.sv)
WARNINGS := -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY
# Newer versions warn about a register with a power-up value; older ones don't know the warning.
WARNINGS += $(shell $(VERILATOR) -Wno-PROCASSINIT --version >/dev/null 2>&1 && echo -Wno-PROCASSINIT)
# The simulation tops leave ports open and mix widths; the RTL is linted on its own.
SIMFLAGS := --cc --exe --build -j $(JOBS) -O3 --x-assign unique --x-initial unique --no-timing -Wno-fatal \
	-Wno-lint -Wno-style --top-module a500_sim_top -CFLAGS "-std=c++17" -MAKEFLAGS "OPT_FAST=-O2 OPT_GLOBAL=-O2"

.PHONY: test lint chips ata machine vats clean
test: lint chips ata machine

lint:
	$(VERILATOR) --lint-only $(WARNINGS) --top-module a500_machine $(CHIPS)
	$(VERILATOR) --lint-only $(WARNINGS) --top-module ata_drive $(RTL)/ata_drive.sv
	$(VERILATOR) --lint-only $(WARNINGS) --top-module zorro $(RTL)/zorro.sv $(RTL)/disk_rom.sv

$(BUILD)/chips/Va500_sim_top: $(CHIPS) a500_sim_top.sv tests.vlt chips_tb.cpp bus.h models.h
	@mkdir -p $(BUILD)
	$(VERILATOR) $(SIMFLAGS) --Mdir $(BUILD)/chips tests.vlt $(CHIPS) a500_sim_top.sv $(abspath chips_tb.cpp) \
		> $(BUILD)/chips.log || { tail -40 $(BUILD)/chips.log; exit 1; }

# The runs are independent, so they share the processors.
CHIP_RUNS := 'beam cia contention copper inputs memory modes' 'audio diskport serial' disk keyboard '--count $(BLITS) blitter' \
	'--count $(SCENES) --seed 1 display' '--count $(SCENES) --seed 1001 display'
# The same as an A500+, without what no chip type changes.
ECS_RUNS := 'ecs gayle' 'beam contention copper memory' '--count $(BLITS) blitter' '--count $(SCENES) --seed 1 display'
chips: $(BUILD)/chips/Va500_sim_top
	@for tv in '' --ntsc; do for run in $(CHIP_RUNS); do echo "$$tv $$run"; done; \
		for run in $(ECS_RUNS); do echo "$$tv --ecs $$run"; done; done | xargs -P $(JOBS) -L 1 $<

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
	@for run in '--expect 1703aa6d' '--ntsc --fast 8 --hdf noise --expect c53192e4' \
			'--ecs --gayle --chip-ram 1024 --no-slow-ram --hdf noise --expect 8c3b9ed2'; do echo "--rom ../diagnostic/a500_diag.hex $$run"; done \
		| xargs -P $(JOBS) -L 1 $<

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
