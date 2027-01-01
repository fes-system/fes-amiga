#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""make_audio.py MODES PREFS: AHI's list of the driver's modes, and its settings with the better one for everything."""
import struct
import sys

HIFI, PLAIN, RATE = 0x001F5001, 0x001F5002, 48000          # 1F: modes of drivers without a number from AHI's author


def chunk(name, data):
    return name + struct.pack(">I", len(data)) + data + b"\0" * (len(data) % 2)


def form(kind, *chunks):
    return chunk(b"FORM", kind + b"".join(chunks))


def mode(number, hifi, name):
    tags = ((0x80000064, number), (0x80000067, 1), (0x80000068, 1), (0x80000069, 1), (0x8000006A, hifi), (0x8000006C, 0),
            (0x8000806D, 7 * 8 + 4))                       # volume, panning, stereo, HiFi, no tables, the name's place
    return chunk(b"AUDM", b"".join(struct.pack(">2I", *t) for t in tags) + bytes(4) + name + b"\0")


def unit(number, channels):
    # Unit, channels, mode, rate, monitor, input gain, output volume, input, output.
    return chunk(b"AHIU", struct.pack(">BxH2I3i2I", number, channels, HIFI, RATE, 0, 0x10000, 0x10000, 0, 0))


open(sys.argv[1], "wb").write(form(b"AHIM", chunk(b"AUDN", b"amiganext\0"),
                                   mode(HIFI, 1, b"AmigaNext: HiFi 16 bit stereo++"),
                                   mode(PLAIN, 0, b"AmigaNext: 16 bit stereo++")))
# Level of messages, three switches, 90 % of the processor at most, clipping, padding, no click filter, full volume.
GLOBAL = struct.pack(">4Hi2HiH", 0, 0, 0, 0, 0x10000 * 90 // 100, 0, 0, 0, 2)
open(sys.argv[2], "wb").write(form(b"PREF", chunk(b"PRHD", bytes(6)), chunk(b"AHIG", GLOBAL),
                                   *(unit(n, 8) for n in range(4)), unit(255, 0)))
