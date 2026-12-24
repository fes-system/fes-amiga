#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Compare the core with the vAmigaTS test disks, https://github.com/dirkwhoffmann/vAmigaTS

--chips says which machine to compare: an OCS A500 (ocs), one with the ECS Agnus (ecs) or an A500+ (plus).
vats.txt, vats-ecs.txt and vats-plus.txt list the tests that are known to differ, by how many pixels and
why. Any other result is printed, and then the exit status is 1. All tests of the OCS machine take about
half an hour on four processors.

The pictures were made by an emulator, not by an A500. Where vAmigaTS has photographs of real machines,
they decide: see ../docs/accuracy.md.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import subprocess
import sys

KNOWN = {chips: Path(__file__).with_name(name)
         for chips, name in (('ocs', 'vats.txt'), ('ecs', 'vats-ecs.txt'), ('plus', 'vats-plus.txt'))}
# The ends of the pictures' names. Those without one are an OCS A500's.
SUFFIXES = {'ocs': ('_ocs', '', '_68000'), 'ecs': ('_ecs',), 'plus': ('_plus',)}
# Frames until the picture stands still: most tests are ready after eight, but some build their display
# with slow loops, wait for a drive or count frames.
FRAMES = ((r'Keyboard/noack', 430), (r'Drive/', 45), (r'BPLPTR/drop', 30),
          (r'BPLPTR/bplptr[456]$|Sprites/collision', 18), (r'Registers/BPLCON0/(?!hilo)', 16))


def sources(directory):
    """The text of a test's program, with what it shares with its neighbours."""
    files = [*directory.glob('*.s'), *directory.parent.glob('*.i')]
    return ''.join(file.read_text(errors='replace') for file in files)


def command(args, name):
    """The bench's command line for a test, or None if there is nothing to compare."""
    directory = args.tests / name
    disks = [directory / f'{directory.name}.adf']
    if not disks[0].exists():
        disks = sorted(directory.glob('*.adf'))
    references = [directory / f'{stem}{suffix}.raw'
                  for stem in (directory.name, disks[0].stem) for suffix in SUFFIXES[args.chips]]
    references = [file for file in references if file.exists()]
    if len(disks) != 1 or not references:
        return None
    text = sources(directory)
    frames = next((count for pattern, count in FRAMES if re.search(pattern, name)), 8)
    if any(int(count) >= 20000 for count in re.findall(r'move\.[wl]\s+#(\d+),\s*d\d', text)):
        frames = max(frames, 14)        # it fills 50 KB with a loop first
    result = [args.sim, '--boot', args.boot, '--adf', disks[0], '--reference', references[0], '--frames', str(frames)]
    if args.chips != 'ocs':
        result.append(f'--{args.chips}')
    if 'NTSC' in name:
        result.append('--ntsc')
    if 'synccpu' in text:
        result.append('--sync')
    if args.save:
        result += ['--save', args.save / (name.replace('/', '_') + '.ppm')]
    return result


def run(line):
    """The number of pixels that differ, or a word that says why there is no picture."""
    done = subprocess.run(line, capture_output=True, text=True, check=False)
    return done.stdout.split()[-1] if done.returncode == 0 else done.stderr.strip() or f'exit status {done.returncode}'


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--tests', type=Path, required=True, help='a clone of vAmigaTS')
    parser.add_argument('--sim', type=Path, required=True, help='the bench, built from vats_tb.cpp')
    parser.add_argument('--boot', type=Path, required=True, help='vats_boot.S, assembled')
    parser.add_argument('--chips', choices=KNOWN, default='ocs')
    parser.add_argument('--save', type=Path, help='directory for the pictures that differ')
    parser.add_argument('--jobs', type=int, default=os.cpu_count())
    parser.add_argument('--write', action='store_true', help='print a new vats.txt; reasons that are missing are ?')
    parser.add_argument('patterns', nargs='*', help='run only the tests whose path matches one of these')
    args = parser.parse_args()
    if args.save:
        args.save.mkdir(parents=True, exist_ok=True)

    known = {}
    for line in KNOWN[args.chips].read_text().splitlines() if KNOWN[args.chips].exists() else ():
        if line and not line.startswith('#'):
            name, pixels, reason = line.split()
            known[name] = pixels, reason
    tests = {}
    for directory in sorted({disk.parent for disk in args.tests.rglob('*.adf')}):
        name = directory.relative_to(args.tests).as_posix()
        if not args.patterns or any(re.search(pattern, name) for pattern in args.patterns):
            line = command(args, name)
            if line:
                tests[name] = line
    if not tests:
        sys.exit(f'no tests in {args.tests}')

    identical = as_known = 0
    unexpected = []
    with ThreadPoolExecutor(args.jobs) as pool:
        for name, pixels in zip(tests, pool.map(run, tests.values())):
            if args.write and pixels != '0':
                print(name, pixels.replace(' ', '_'), known.get(name, (0, '?'))[1], flush=True)
            identical += pixels == '0'
            expected = known.get(name, ('0', ''))[0].replace('_', ' ')
            if pixels == expected:
                as_known += pixels != '0'
            else:
                unexpected.append(name)
                if not args.write:
                    print(f'{name}: {pixels} instead of {expected}', flush=True)
    print(f'{len(tests)} tests: {identical} pictures are identical, {as_known} differ as known, '
          f'{len(unexpected)} are unexpected', file=sys.stderr)
    return bool(unexpected) and not args.write


if __name__ == '__main__':
    sys.exit(main())
