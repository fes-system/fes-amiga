# SPDX-License-Identifier: GPL-3.0-or-later
# The DE25-Nano's Amiga, in an assembled FES tree (see README.md).
#   make sim          simulate the board layer
#   make project      write the Quartus project
#   make generate     and generate its Platform Designer system
#   make build        and compile it to a SOF
PYTHON ?= python3
QUARTUS_ROOTDIR ?=
VENDOR_ARCHIVE ?=
OUTPUT ?=
MODEL ?= a500-pal

.PHONY: project generate build sim
project generate build:
	$(PYTHON) build.py $@ --quartus-root "$(QUARTUS_ROOTDIR)" --vendor-archive "$(VENDOR_ARCHIVE)" \
		--output "$(OUTPUT)" --model "$(MODEL)"
sim:
	$(MAKE) -C sim test
