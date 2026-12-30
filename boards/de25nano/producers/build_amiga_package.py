#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build the standard DE25 Amiga 500, 500 Plus, 600, 1200, 1200 with a 68030, CD32, 4000 or 4000 with a fast 680x0, PAL or NTSC; retain candidates and never program hardware.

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
    model_core_ids={'a500-ntsc': 'fes.amiga-ntsc', 'a500plus-pal': 'fes.amiga-500plus',
                    'a500plus-ntsc': 'fes.amiga-500plus-ntsc', 'a600-pal': 'fes.amiga-600',
                    'a600-ntsc': 'fes.amiga-600-ntsc', 'a1200-pal': 'fes.amiga-1200',
                    'a1200-ntsc': 'fes.amiga-1200-ntsc', 'a1230-pal': 'fes.amiga-1200-030',
                    'a1230-ntsc': 'fes.amiga-1200-030-ntsc', 'a1230fpu-pal': 'fes.amiga-1200-030-fpu',
                    'a1230fpu-ntsc': 'fes.amiga-1200-030-fpu-ntsc', 'cd32-pal': 'fes.amiga-cd32',
                    'cd32-ntsc': 'fes.amiga-cd32-ntsc', 'a4000-pal': 'fes.amiga-4000',
                    'a4000-ntsc': 'fes.amiga-4000-ntsc', 'a4000fast-pal': 'fes.amiga-4000-fast',
                    'a4000fast-ntsc': 'fes.amiga-4000-fast-ntsc', 'amiganext-pal': 'fes.amiga-next'},
    name='Amiga', version='0.1.0',
    descriptions={
        'a500-pal': 'Standard DE25 Amiga 500, PAL, with an uploaded 256 KiB Kickstart, 512 KiB of chip RAM and 512 '
                    'KiB of slow RAM in the board SDRAM, two floppy drives, a writable hard disk with 8 MiB of fast '
                    'RAM beside it, and a relative mouse',
        'a500-ntsc': 'Standard DE25 Amiga 500, NTSC, with an uploaded 256 KiB Kickstart, 512 KiB of chip RAM and 512 '
                     'KiB of slow RAM in the board SDRAM, two floppy drives, a writable hard disk with 8 MiB of fast '
                     'RAM beside it, and a relative mouse',
        'a500plus-pal': 'Standard DE25 Amiga 500 Plus, PAL, with ECS chips, an uploaded 512 KiB Kickstart, 1 MiB of '
                        'chip RAM in the board SDRAM, two floppy drives, a writable hard disk with 8 MiB of fast RAM '
                        'beside it, and a relative mouse',
        'a500plus-ntsc': 'Standard DE25 Amiga 500 Plus, NTSC, with ECS chips, an uploaded 512 KiB Kickstart, 1 MiB of '
                         'chip RAM in the board SDRAM, two floppy drives, a writable hard disk with 8 MiB of fast RAM '
                         'beside it, and a relative mouse',
        'a600-pal': 'Standard DE25 Amiga 600, PAL, with ECS chips, an uploaded 512 KiB Kickstart, 1 MiB of chip RAM '
                    'in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'a600-ntsc': 'Standard DE25 Amiga 600, NTSC, with ECS chips, an uploaded 512 KiB Kickstart, 1 MiB of chip RAM '
                     'in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative '
                     'mouse',
        'a1200-pal': 'Standard DE25 Amiga 1200, PAL, with a 68EC020, AGA chips, an uploaded 512 KiB Kickstart, 2 MiB '
                     'of chip RAM in the board SDRAM, two floppy drives, a writable hard disk on its IDE port with 8 '
                     'MiB of fast RAM beside it, and a relative mouse',
        'a1200-ntsc': 'Standard DE25 Amiga 1200, NTSC, with a 68EC020, AGA chips, an uploaded 512 KiB Kickstart, 2 '
                      'MiB of chip RAM in the board SDRAM, two floppy drives, a writable hard disk on its IDE port '
                      'with 8 MiB of fast RAM beside it, and a relative mouse',
        'a1230-pal': 'Standard DE25 Amiga 1200, PAL, with a processor card that has a 68030 at 28 MHz with its MMU and '
                     '64 MiB of fast RAM, AGA chips, an uploaded 512 KiB Kickstart, 2 MiB of chip RAM, both in the '
                     'board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'a1230-ntsc': 'Standard DE25 Amiga 1200, NTSC, with a processor card that has a 68030 at 28 MHz with its MMU '
                      'and 64 MiB of fast RAM, AGA chips, an uploaded 512 KiB Kickstart, 2 MiB of chip RAM, both in '
                      'the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'a1230fpu-pal': 'Standard DE25 Amiga 1200, PAL, with a processor card that has a 68030 at 28 MHz with its MMU, a '
                        '68882 and 64 MiB of fast RAM, AGA chips, an uploaded 512 KiB Kickstart, 2 MiB of chip RAM, both '
                        'in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'a1230fpu-ntsc': 'Standard DE25 Amiga 1200, NTSC, with a processor card that has a 68030 at 28 MHz with its MMU, '
                         'a 68882 and 64 MiB of fast RAM, AGA chips, an uploaded 512 KiB Kickstart, 2 MiB of chip RAM, '
                         'both in the board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative '
                         'mouse',
        'cd32-pal': 'Standard DE25 Amiga CD32, PAL, with a 68EC020, AGA chips, Akiko, an uploaded 1 MiB of Kickstart '
                    'and extended ROM, 2 MiB of chip RAM in the board SDRAM, a CD drive, controllers with seven '
                    'buttons, and a relative mouse',
        'cd32-ntsc': 'Standard DE25 Amiga CD32, NTSC, with a 68EC020, AGA chips, Akiko, an uploaded 1 MiB of '
                     'Kickstart and extended ROM, 2 MiB of chip RAM in the board SDRAM, a CD drive, controllers with '
                     'seven buttons, and a relative mouse',
        'a4000-pal': 'Standard DE25 Amiga 4000, PAL, with a 68030 at 28 MHz with its MMU, a 68882, AGA chips, an uploaded '
                     '512 KiB Kickstart, 2 MiB of chip RAM, 16 MiB of fast RAM and a 48 MiB Zorro III board, all in the '
                     'board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'a4000-ntsc': 'Standard DE25 Amiga 4000, NTSC, with a 68030 at 28 MHz with its MMU, a 68882, AGA chips, an uploaded '
                      '512 KiB Kickstart, 2 MiB of chip RAM, 16 MiB of fast RAM and a 48 MiB Zorro III board, all in the '
                      'board SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'a4000fast-pal': 'Standard DE25 Amiga 4000, PAL, with a pipelined processor of FES at 170 MHz that has the 68040\'s '
                         'instructions and MMU but no FPU, 128 KiB of second-level cache, AGA chips, an uploaded 512 KiB '
                         'Kickstart, 2 MiB of chip RAM, 16 MiB of fast RAM and a 48 MiB Zorro III board, all in the board '
                         'SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'a4000fast-ntsc': 'Standard DE25 Amiga 4000, NTSC, with a pipelined processor of FES at 172 MHz that has the 68040\'s '
                          'instructions and MMU but no FPU, 128 KiB of second-level cache, AGA chips, an uploaded 512 KiB '
                          'Kickstart, 2 MiB of chip RAM, 16 MiB of fast RAM and a 48 MiB Zorro III board, all in the board '
                          'SDRAM, two floppy drives, a writable hard disk on its IDE port, and a relative mouse',
        'amiganext-pal': 'Standard DE25 AmigaNext, PAL, an Amiga 4000 for AROS with a pipelined processor of FES at 170 MHz '
                         'that has the 68040\'s instructions, MMU and FPU, 128 KiB of second-level cache, AGA chips, '
                         'an uploaded 1 MiB of AROS\'s main and extension ROM, 2 MiB of chip RAM, 16 MiB of fast RAM and a '
                         '48 MiB Zorro III board, all in the board SDRAM, two floppy drives, a writable hard disk on its '
                         'IDE port, and a relative mouse'},
    interfaces=(('fes.mouse.relative', 1, 0), ('fes.memory.hps-ddr', 1, 0),
                ('fes.capture.de25-native', 1, 0, False)),
    model_interfaces={model: CD if model.startswith('cd32-') else DISKS
                      for model in ('a500-pal', 'a500-ntsc', 'a500plus-pal', 'a500plus-ntsc', 'a600-pal', 'a600-ntsc',
                                    'a1200-pal', 'a1200-ntsc', 'a1230-pal', 'a1230-ntsc', 'a1230fpu-pal', 'a1230fpu-ntsc',
                                    'cd32-pal', 'cd32-ntsc', 'a4000-pal', 'a4000-ntsc', 'a4000fast-pal', 'a4000fast-ntsc',
                                    'amiganext-pal')},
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
