# The AmigaNext

An Amiga that was never built, for [AROS](https://aros.sourceforge.io/), the open system that runs Amiga
programs. It will get a graphics and sound board of its own and more memory. So far it is the
[A4000 with FES's fast 680x0](a4000-fast.md) with AROS's second ROM, in PAL. The AGA chips stay.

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

## Tests

| Where | What it checks |
| --- | --- |
| `boot-amiganext` in `sim` | AROS itself: `make boot-amiganext ROM=NEW-DIRECTORY/aros.rom` ends with its start-up screen, which waits for a disk. The program takes `--hdf` as well |
| `next` in the board layer | The open diagnostic ROM on the whole board, with noise as the second ROM |
