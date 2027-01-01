# SPDX-License-Identifier: GPL-3.0-or-later
# The Amiga family's make targets. FES's misteross Makefile includes this file.

.PHONY: sim-fes-amiga sim-fes-amiga-chips sim-fes-amiga-machine sim-fes-amiga-a1200 sim-fes-amiga-de25 sim-fes-amiga-de25-aga sim-fes-amiga-de25-a4000 sim-fes-amiga-de25-a4000-fast sim-fes-amiga-de25-next
sim-fes-amiga: sim-fes-amiga-chips sim-fes-amiga-machine sim-fes-amiga-a1200 sim-fes-amiga-de25 sim-fes-amiga-de25-aga sim-fes-amiga-de25-a4000 sim-fes-amiga-de25-a4000-fast sim-fes-amiga-de25-next

# Each chip against a software model, PAL and NTSC, the CD32's and A4000's, and the fast processor card.
sim-fes-amiga-chips:
	$(require_local_sim)
	$(MAKE) -C cores/fes-amiga/sim lint chips tracks cd32 gary sound fast VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga"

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
	$(MAKE) -C boards/de25nano/amiga/sim test-rest VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-de25"

# The same with the A1200s and the CD32, then one job each for the A4000, the fast A4000 and the AmigaNext. CI gives each target an hour, and the fast processors take roughly half an hour apiece.
sim-fes-amiga-de25-aga:
	$(require_local_sim)
	$(MAKE) -C boards/de25nano/amiga/sim test-aga VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-de25-aga"

sim-fes-amiga-de25-a4000:
	$(require_local_sim)
	$(MAKE) -C boards/de25nano/amiga/sim a4000 VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-de25-a4000"

sim-fes-amiga-de25-a4000-fast:
	$(require_local_sim)
	$(MAKE) -C boards/de25nano/amiga/sim fast VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-de25-a4000-fast"

sim-fes-amiga-de25-next:
	$(require_local_sim)
	$(MAKE) -C boards/de25nano/amiga/sim next VERILATOR="$(VERILATOR)" BUILD="$(CURDIR)/build/sim/fes-amiga-de25-next"
