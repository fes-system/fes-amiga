#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Makes the ROM from the linked image: mkrom.py IMAGE.bin OUT "comment"

OUT ending in .hex gets $readmemh text with only the words in use. Any other
name gets the whole 256 KB, for an EPROM, an emulator or a core.
"""
import sys

SIZE = 0x40000
image = bytearray(open(sys.argv[1], "rb").read())
assert len(image) % 4 == 0 and len(image) <= SIZE - 16
assert int.from_bytes(image[8:12], "big") == 0x1000000 - SIZE + len(image)

# With end-around carry the image adds up to FFFFFFFF.
total = 0
for i in range(0, len(image), 4):
    total += int.from_bytes(image[i:i + 4], "big")
    total = (total & 0xFFFFFFFF) + (total >> 32)
image[12:16] = (total ^ 0xFFFFFFFF).to_bytes(4, "big")

# An interrupt acknowledge reads its vector number from the last 16 bytes.
vectors = b"".join(bytes((0, 0x18 + level)) for level in range(8))
if sys.argv[2].endswith(".hex"):
    def words(data):
        for i in range(0, len(data), 16):
            yield " ".join(data[j:j + 2].hex() for j in range(i, min(i + 16, len(data)), 2))
    with open(sys.argv[2], "w", encoding="ascii") as out:
        print(f"// {sys.argv[3]}", "@00000", *words(image), f"@{(SIZE - 16) // 2:05x}", *words(vectors), sep="\n", file=out)
else:
    open(sys.argv[2], "wb").write(image + b"\xff" * (SIZE - 16 - len(image)) + vectors)
