// SPDX-License-Identifier: GPL-3.0-or-later
// Where things live in the first SDRAM chip, in halfwords.
package amiga_board_pkg;
    localparam logic [24:0] RAM_BASE  = 25'h000_0000;   // room for 2 MiB of chip RAM, then 512 KiB of slow RAM
    localparam logic [24:0] ROM_BASE  = 25'h018_0000;   // F80000-FFFFFF, then E00000-E7FFFF
    localparam logic [24:0] DISK_BASE = 25'h020_0000;   // DF0's image, up to 1 MiB
endpackage
