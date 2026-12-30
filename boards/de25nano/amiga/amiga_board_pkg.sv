// SPDX-License-Identifier: GPL-3.0-or-later
// Where things live in the first SDRAM chip, in halfwords, and in the window
// of its memory that the host grants, in bytes.
package amiga_board_pkg;
    localparam logic [24:0] RAM_BASE  = 25'h000_0000;   // room for 2 MiB of chip RAM, then 512 KiB of slow RAM
    localparam logic [24:0] ROM_BASE  = 25'h018_0000;   // F80000-FFFFFF, then E00000-E7FFFF
    localparam logic [24:0] FAST_BASE = 25'h040_0000;   // 8 MiB of fast RAM
    localparam logic [24:0] RAM_SIZE  = 25'h014_0000, FAST_SIZE = 25'h040_0000;

    // The disks are units of the host's Disk operations: the hard disk is unit 0,
    // DF0 unit 1 and DF1 unit 2. A floppy's image lies in the window as a whole.
    localparam logic [27:0] FLOPPY_BASE = 28'h180_0000, FLOPPY_STRIDE = 28'h040_0000;
    // An ADF has 80 cylinders, 2 sides and 11 sectors. An image of raw tracks (floppy_tracks.sv)
    // has 16 KiB for each track, which its size as a disk calls 84 cylinders, 2 sides and 32 sectors.
    localparam logic [12:0] ADF_SECTORS = 13'd1760, TRACKS_SECTORS = 13'd5376;
endpackage
