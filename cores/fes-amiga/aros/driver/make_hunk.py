#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""make_hunk.py IN.elf OUT: an Amiga load file with one hunk, from an m68k ELF file linked at 0 with ld -q."""
import struct
import sys

elf = open(sys.argv[1], "rb").read()
table, = struct.unpack_from(">I", elf, 32)
size, count, names = struct.unpack_from(">HHH", elf, 46)
sections = [struct.unpack_from(">10I", elf, table + i * size) for i in range(count)]
at = sections[names][4]
name = lambda s: elf[at + s[0]:].split(b"\0", 1)[0]
code = next(s for s in sections if name(s) == b".text")
data = elf[code[4]:code[4] + code[5]] if code[1] == 1 else b""
if code[3] or not data or len(data) % 4:
    sys.exit("the file is not linked as link.ld says")
places = []
for s in sections:
    if s[1] == 4 and name(s) == b".rela.text":
        for offset, info, _ in struct.iter_unpack(">III", elf[s[4]:s[4] + s[5]]):
            if info & 255 == 1:                            # R_68K_32: the linker has put the sum in place
                places.append(offset)
            elif info & 255 not in (4, 5, 6):              # relative ones are settled
                sys.exit(f"relocation of kind {info & 255} at {offset:#x}")
words = len(data) // 4
out = struct.pack(">8I", 0x3F3, 0, 1, 0, 0, words, 0x3E9, words) + data
if places:
    out += struct.pack(f">{len(places) + 4}I", 0x3EC, len(places), 0, *sorted(places), 0)
open(sys.argv[2], "wb").write(out + struct.pack(">I", 0x3F2))
