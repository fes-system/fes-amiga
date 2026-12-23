# SPDX-License-Identifier: GPL-3.0-or-later
# Simulations of the FES 68000. Run from anywhere: make -C <this directory> TARGET
#   sst        SingleStepTests vectors (SST=<directory with *.json.bin>)
#   pins       bus protocol, interrupts, exceptions and the opcode map
VERILATOR ?= verilator
RTL := ../../rtl/cpu68000
BUILD ?= build
SRCS := $(addprefix $(RTL)/, m68000_pkg.sv m68000_ucode.sv m68000_decode.sv m68000_alu.sv \
	m68000_muldiv.sv m68000_bus.sv m68000.sv)
VFLAGS := -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM --top-module m68000
SST ?= vendor/singlesteptests
JOBS ?= $(shell nproc)

.PHONY: lint sst pins clean
lint:
	$(VERILATOR) --lint-only $(VFLAGS) $(SRCS)

$(BUILD)/steps.h: $(RTL)/m68000_pkg.sv
	@mkdir -p $(BUILD)
	grep -o 'U_[A-Z0-9]*=[0-9]*' $< | sed 's/\(.*\)=\(.*\)/static const int \1 = \2;/' > $@

$(BUILD)/sst/Vm68000: $(SRCS) sst_main.cpp $(BUILD)/steps.h
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 --x-assign fast --x-initial fast $(VFLAGS) --public-flat-rw \
		-CFLAGS "-O2 -std=c++17 -I$(abspath $(BUILD))" --Mdir $(BUILD)/sst $(SRCS) $(abspath sst_main.cpp) > $(BUILD)/sst.log || { tail -40 $(BUILD)/sst.log; exit 1; }

sst: $(BUILD)/sst/Vm68000
	@ls $(SST)/*.json.bin | xargs -P $(JOBS) -n 4 $< -v 0 | grep -v '^total' | sort > $(BUILD)/sst.txt; \
	awk '{p+=$$2; n+=$$4; if ($$2!=$$4) {bad++; print}} END {printf "%d of %d vectors pass, %d groups with failures\n", p, n, bad; exit bad!=0 || n==0}' $(BUILD)/sst.txt

# Registers without a reset start with random values here.
$(BUILD)/pins/Vm68000: $(SRCS) pins_main.cpp rig.h opcodes.h
	@mkdir -p $(BUILD)
	$(VERILATOR) --cc --exe --build -j $(JOBS) -O3 --x-assign unique --x-initial unique $(VFLAGS) \
		-CFLAGS "-O2 -std=c++17" --Mdir $(BUILD)/pins $(SRCS) $(abspath pins_main.cpp) > $(BUILD)/pins.log || { tail -40 $(BUILD)/pins.log; exit 1; }

pins: $(BUILD)/pins/Vm68000
	@printf '%s\n' '-g 0' '-g 1' '-g -5' '-o 0/3' '-o 1/3' '-o 2/3' | xargs -P $(JOBS) -L 1 $<

clean:
	rm -rf $(BUILD)
