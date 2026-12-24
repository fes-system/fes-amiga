#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Write the disk controller's ROM as a SystemVerilog module, so that no tool has to find a memory image.

usage: mkrom.py IMAGE.bin NOTE > disk_rom.sv
"""
from pathlib import Path
import sys

WORDS = 8192


def main(image, note):
    data = Path(image).read_bytes()
    data += b"\xff" * (len(data) & 1)
    words = [data[i] << 8 | data[i + 1] for i in range(0, len(data), 2)]
    if len(words) > WORDS:
        sys.exit("the ROM is too large")
    lines = [f"        {{{', '.join(f'16h{word:04x}'.replace('h', chr(39) + 'h') for word in words[i:i + 8])}}}"
             for i in range(0, len(words) - len(words) % 8, 8)]
    if len(words) % 8:
        rest = words[len(words) - len(words) % 8:]
        rest += [0xFFFF] * (8 - len(rest))
        lines.append(f"        {{{', '.join(chr(39).join(('16', f'h{word:04x}')) for word in rest)}}}")
    rows = len(lines)
    print(f"""// SPDX-License-Identifier: GPL-3.0-or-later
// Generated from cores/fes-amiga/diskrom by mkrom.py; {note}. Do not edit.
// The disk controller's boot ROM and driver, {len(data)} bytes. Beyond them it reads FFFF.
module disk_rom (
    input  logic        clk,
    input  logic [14:1] addr,
    output logic [15:0] data
);
    localparam int ROWS = {rows};
    localparam logic [ROWS-1:0][7:0][15:0] IMAGE = {{""")
    print(",\n".join(lines))
    print("""    };
    // The first word is the leftmost, which has the highest index. The store is a power of two deep:
    // Quartus fills a memory up to one and then warns that it cuts the contents short.
    localparam int BITS = $clog2(ROWS * 8);
    logic [15:0] store [2 ** BITS];
    initial for (int i = 0; i < 2 ** BITS; i++)
        store[i] = i < ROWS * 8 ? IMAGE[ROWS - 1 - i / 8][7 - i % 8] : 16'hFFFF;
    logic [15:0] word;
    logic        beyond;
    always_ff @(posedge clk) begin
        word   <= store[addr[BITS:1]];
        beyond <= 32'(addr) >= 2 ** BITS;
    end
    assign data = beyond ? 16'hFFFF : word;
endmodule""")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__.strip().rpartition("\n")[2])
    main(*sys.argv[1:])
