#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build the standard DE25 Amiga 500, 500 Plus, 600, 1200, 1200 with a 68030, CD32, 4000 or 4000 with a fast 680x0; retain candidates and never program hardware.

The machine and its gates are in build_machine_package.py. The user's Kickstart is not part of the
package: it is uploaded at launch.
"""
from __future__ import annotations

QUARTUS_NEEDS_VENDOR = "de25"
from pathlib import Path
import sys

if __package__ in (None, ''):
    sys.path.insert(0, str(Path(__file__).resolve().parents[3]))

from boards.de25nano.producers.build_machine_package import ABI, Machine, SourceNotice
from boards.de25nano.producers.build_menu_package import execution_environment, execution_inputs  # noqa: F401

RECIPE = 'boards/de25nano/producers/build_amiga_package.py'
SOURCE_NOTICE = SourceNotice(
    license='GPL-3.0-or-later',
    summary=(
        'FES Amiga RTL (GPL-3.0-or-later) from https://github.com/fes-system/fes-amiga: the processors and the '
        'chip sets are written for FES and contain no code from other cores.',
        'The Kickstart is uploaded at launch and is not part of this package.',
    ))
DISKS = (('fes.media.ata-disk', 1, 0), ('fes.fabric.de25-ata-paged', 1, 0),
         ('fes.fabric.de25-ata-paged-large', 1, 0, False),
         ('fes.media.pc-floppy', 1, 0), ('fes.media.pc-floppy-adf', 1, 0),
         ('fes.media.pc-floppy-tracks', 1, 0, False))
CD = (('fes.media.atapi-cd', 1, 0), ('fes.fabric.de25-save-memory', 1, 0))
MACHINE = Machine(
    recipe=RECIPE, directory='amiga', core_id='fes.amiga', rom_id='amiga-kickstart',
    model_core_ids={'a500plus': 'fes.amiga-500plus', 'a600': 'fes.amiga-600', 'a1200': 'fes.amiga-1200',
                    'a1230': 'fes.amiga-1200-030', 'a1230fpu': 'fes.amiga-1200-030-fpu', 'cd32': 'fes.amiga-cd32',
                    'a4000': 'fes.amiga-4000', 'a4000fast': 'fes.amiga-4000-fast', 'amiganext': 'fes.amiga-next'},
    name='Amiga', version='0.1.0',
    descriptions={
        'a500': 'Standard DE25 Amiga 500, PAL or NTSC, with an uploaded 256 KiB Kickstart, 512 KiB of chip RAM '
                'and 512 KiB of slow RAM in the board SDRAM, two floppy drives, a writable hard disk with 8 MiB '
                'of fast RAM beside it, and a relative mouse',
        'a500plus': 'Standard DE25 Amiga 500 Plus, PAL or NTSC, with ECS chips, an uploaded 512 KiB Kickstart, 1 '
                    'MiB of chip RAM in the board SDRAM, two floppy drives, a writable hard disk with 8 MiB of '
                    'fast RAM beside it, and a relative mouse',
        'a600': 'Standard DE25 Amiga 600, PAL or NTSC, with ECS chips, an uploaded 512 KiB Kickstart, 1 MiB of '
                'chip RAM in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a '
                'relative mouse',
        'a1200': 'Standard DE25 Amiga 1200, PAL or NTSC, with a 68EC020, AGA chips, an uploaded 512 KiB '
                 'Kickstart, 2 MiB of chip RAM in the board SDRAM, two floppy drives, a writable hard disk on its'
                 ' IDE port with 8 MiB of fast RAM beside it, and a relative mouse',
        'a1230': 'Standard DE25 Amiga 1200, PAL or NTSC, with a processor card that has a 68030 at 28 MHz with '
                 'its MMU and 64 MiB of fast RAM, AGA chips, an uploaded 512 KiB Kickstart, 2 MiB of chip RAM, '
                 'both in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a '
                 'relative mouse',
        'a1230fpu': 'Standard DE25 Amiga 1200, PAL or NTSC, with a processor card that has a 68030 at 28 MHz with'
                    ' its MMU, a 68882 and 64 MiB of fast RAM, AGA chips, an uploaded 512 KiB Kickstart, 2 MiB of'
                    ' chip RAM, both in the board SDRAM, two floppy drives, a writable hard disk on its IDE port,'
                    ' and a relative mouse',
        'cd32': 'Standard DE25 Amiga CD32, PAL or NTSC, with a 68EC020, AGA chips, Akiko, an uploaded 1 MiB of '
                'Kickstart and extended ROM, 2 MiB of chip RAM in the board SDRAM, a CD drive, controllers with '
                'seven buttons, and a relative mouse',
        'a4000': 'Standard DE25 Amiga 4000, PAL or NTSC, with a 68030 at 28 MHz with its MMU, a 68882, AGA chips,'
                 ' an uploaded 512 KiB Kickstart, 2 MiB of chip RAM, 16 MiB of fast RAM and a 48 MiB Zorro III '
                 'board, all in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a '
                 'relative mouse',
        'a4000fast': 'Standard DE25 Amiga 4000, PAL or NTSC, with a pipelined processor of FES at 170 or 172 MHz '
                     "that has the 68040's instructions, MMU and FPU, 128 KiB of second-level cache, AGA chips, "
                     'an uploaded 512 KiB Kickstart, 2 MiB of chip RAM, 16 MiB of fast RAM and a 48 MiB Zorro III'
                     ' board, all in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, '
                     'and a relative mouse',
        'amiganext': 'Standard DE25 AmigaNext, PAL or NTSC, an Amiga 4000 for AROS with a pipelined processor of '
                     "FES at 170 or 172 MHz that has the 68040's instructions, MMU and FPU, 128 KiB of second-"
                     "level cache, AGA chips, an uploaded 1 MiB of AROS's main and extension ROM, 2 MiB of chip "
                     'RAM, 16 MiB of fast RAM and a 48 MiB Zorro III board, all in the board SDRAM, two floppy '
                     'drives, a writable hard disk on its IDE port, and a relative mouse'},
    interfaces=(('fes.mouse.relative', 1, 0), ('fes.memory.hps-ddr', 1, 0),
                ('fes.persistence.words', 1, 0), ('fes.machine.model', 1, 0),
                ('fes.capture.de25-native', 1, 0, False)),
    model_interfaces={model: CD if model == 'cd32' else DISKS for model in ('a500', 'a500plus', 'a600', 'a1200',
                                                                    'a1230', 'a1230fpu', 'cd32', 'a4000', 'a4000fast', 'amiganext')},
    abi_minor=1, source_notice=SOURCE_NOTICE)


def _require_clean_source(root, *, identity_version=2, model=None, pinned_inputs=(RECIPE, ABI)):
    return MACHINE.require_clean_source(root)


def _authenticate_tools(root, *, cache_root=None):
    return MACHINE.authenticate(root)


create_build_record = MACHINE.create_build_record
manifest = MACHINE.manifest
build = MACHINE.build


def main(argv=None):
    MACHINE.main(__doc__, argv)


if __name__ == '__main__':
    main()
