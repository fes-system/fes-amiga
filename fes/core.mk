# SPDX-License-Identifier: GPL-3.0-or-later
# The Amiga family's make targets. FES's misteross Makefile includes this file.

.PHONY: sim-fes-amiga sim-fes-amiga-cpu68000 sim-fes-amiga-cpu68020 sim-fes-amiga-chips sim-fes-amiga-machine sim-fes-amiga-a1200 sim-fes-amiga-de25
sim-fes-amiga: sim-fes-amiga-cpu68000 sim-fes-amiga-cpu68020 sim-fes-amiga-chips sim-fes-amiga-machine sim-fes-amiga-a1200 sim-fes-amiga-de25

# The 68000 against recorded processors and its bus protocol.
sim-fes-amiga-cpu68000:
	$(require_local_sim)
	$(MAKE) -C cores/fes-amiga/sim/cpu68000 test VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-cpu68000"

# The 68EC020 against QEMU's 68020, a directed program and Motorola's clock counts.
sim-fes-amiga-cpu68020:
	$(require_local_sim)
	$(MAKE) -C cores/fes-amiga/sim/cpu68020 test VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-cpu68020"

# Each chip against a software model, PAL and NTSC, and the CD32's.
sim-fes-amiga-chips:
	$(require_local_sim)
	$(MAKE) -C cores/fes-amiga/sim lint chips cd32 VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga"

# The diagnostic ROM on the whole Amiga 500, PAL and NTSC.
sim-fes-amiga-machine:
	$(require_local_sim)
	$(MAKE) -C cores/fes-amiga/sim machine VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga"

# The A1200: Lisa against a model, and random AGA pictures on the whole machine.
sim-fes-amiga-a1200:
	$(require_local_sim)
	$(MAKE) -C cores/fes-amiga/sim a1200 VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-a1200"

# The DE25-Nano's board layer, up to the host's mailbox and memory.
sim-fes-amiga-de25:
	$(require_local_sim)
	$(MAKE) -C boards/de25nano/amiga/sim test VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-de25"
