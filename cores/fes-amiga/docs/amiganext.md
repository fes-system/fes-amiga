# The AmigaNext

An Amiga that was never built, for [AROS](https://aros.sourceforge.io/), the open system that runs Amiga
programs. It is the [A4000 with FES's fast 680x0](a4000-fast.md) with AROS's second ROM and a graphics board of its own,
in PAL. The AGA chips stay. A 16-bit sound part and more memory for programs are still to come.

## The ROMs

AROS has two ROM images of 512 KiB: `aros-rom.bin` at F80000 and `aros-ext.bin` at E00000. The host uploads both as
one file, in that order. No Commodore ROM is needed. The parameter `EXT_ROM` of `rtl/fast_card.sv` puts the second one in
the caches as well; the main board has had its address since the CD32.

## A disk to start from

`aros/make_disk.sh` makes the ROM file and a hard disk from the boot ISO that AROS publishes every night:

```sh
aros/make_disk.sh AROS-20261229-amiga-m68k-boot-iso.zip NEW-DIRECTORY
```

It leaves out AROS's developer files and help texts. It also changes the start-up script: Wanderer, AROS's desktop,
gets a stack of 200,000 bytes. With the shell's own it crashes in the build of 2026-12-29, in the emulator FS-UAE as well.
Last, it installs the graphics board's driver and makes 1280 x 720 the desktop's screen mode.

## The graphics board

A second Zorro III board, maker FE50 and product 82, of 128 MiB: 127 MiB of memory for pictures, then registers. It shows one
picture of 1280 x 720 pixels in true colour, in the byte order blue, green, red, unused, and its blitter fills and copies
rectangles. A full screen's fill takes about 9 ms and a scroll 10 ms in simulation.

The memory is the host's: the upper half of the core's window, less its first MiB, which has the hard disk's page. There is no
scanout of its own. At each vertical sync `amiga_screen.sv` tells FES's CPU HDMI where the picture lies, in the format `FVD1`
([CPU HDMI capture path](https://github.com/fes-system/fes/blob/main/docs/design/cpu-hdmi-capture-path.md)), and the
host's processor copies it. On a DE25 with Linux a copy takes 9.5 ms, 10.8 ms at worst; while a text scrolls, 45 to 48
pictures a second arrive and one in six is skipped. There is one picture memory, so a copy can catch AROS in the middle of
drawing: a window's outline looks unfinished at times while it is dragged. The kit's software must know `FVD1`. While the board shows nothing, the Amiga's own
picture goes the usual way.

`rtl/gfx_port.sv` is the processor's side: writes are combined and don't wait, and one line of 16 bytes is kept for reads.
`rtl/gfx_board.sv` has the memory's side and the blitter. The registers are 32 bits wide, from 07FF0000 on the board:

| Offset | Register |
| --- | --- |
| 00 | FE500001, the board's version |
| 04 | Bit 0: show the board's picture instead of the Amiga's |
| 08, 0C | The picture's first byte and the bytes from line to line, both multiples of 64 |
| 10 | Status. Bit 0: the blitter works or writes wait. Bit 1: between pictures. Bits 31 to 16: pictures so far |
| 20, 24 | The blitter's source and target |
| 28, 2C | Bytes from line to line in each |
| 30 | Height, and width in pixels |
| 34 | The colour to fill with |
| 38 | Starts the blitter. 1 fills, 2 copies, also where source and target overlap |

### The driver

`aros/driver` is a Picasso96 driver, which AROS can load. AROS's list of screen modes for such boards is fixed and lacks
1280 x 720, so the driver puts that mode into the list while AROS asks for pixel clocks. The mode's ID is 10081900, and
`ScreenMode.prefs` names it. `AmigaNext.card` is built with `make` there and committed, because building it takes a 68000 compiler.
AmigaOS's own Picasso96 has not been tried.

## Tests

| Where | What it checks |
| --- | --- |
| `boot-amiganext` in `sim` | AROS itself: `make boot-amiganext ROM=NEW-DIRECTORY/aros.rom` ends with its start-up screen, which waits for a disk. The program takes `--hdf` as well |
| `next` in the board layer | The open diagnostic ROM on the whole board, with noise as the second ROM. Then a program that finds the graphics board, writes, reads, fills and copies there and shows a picture |
| `graphics` in the board layer | The graphics board, its window and its pictures against a model, with random accesses |
