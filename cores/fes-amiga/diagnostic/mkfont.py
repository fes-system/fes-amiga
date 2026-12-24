#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Turns font.txt into a C table: mkfont.py font.txt > font.h"""
import sys

rows = []
for line in open(sys.argv[1], encoding="ascii"):
    name, *cells = line.split()
    if not all(set(cell) <= set(".#") for cell in cells):
        continue                        # a comment
    code = 32 if name == "SP" else ord(name)
    assert code == 32 + len(rows) and len(cells) == 8, line
    glyph = []
    for cell in cells:
        bits = int(cell.replace(".", "0").replace("#", "1"), 2) << 8 - len(cell)
        glyph.append(bits | bits >> 1 if len(cell) == 5 else bits)
    rows.append("    {" + ", ".join(f"0x{b:02x}" for b in glyph) + "},")
assert len(rows) == 95
print("static const u8 font[95][8] = {", *rows, "};", sep="\n")
