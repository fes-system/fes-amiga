# DE25-Nano standard Amiga 500, 500 Plus and 600

This directory puts the [FES Amiga 500](../../../cores/fes-amiga/README.md) on
the DE25-Nano behind the same shell as FES's other computers there: the board
recipe's computer mailbox, the Kickstart uploaded at launch, the machine in
the board's SDRAM, and pictures and sound handed to the host's CPU.

**It has only been simulated.** It has not been through Quartus, so timing, size
on the device, pin timing and the sign-off are all open. See
[Open](#open).

PAL and NTSC run on different clocks, so each machine is two cores with a bitstream
each:

| Core | Model | Machine |
| --- | --- | --- |
| `fes.amiga`, `fes.amiga-ntsc` | `a500-pal`, `a500-ntsc` | A500: original chips, 512 KiB of chip RAM and 512 KiB of slow RAM, Kickstart 1.2 or 1.3 |
| `fes.amiga-500plus`, `fes.amiga-500plus-ntsc` | `a500plus-pal`, `a500plus-ntsc` | A500+: ECS chips, 1 MiB of chip RAM, Kickstart 2.04 or 3.1 |
| `fes.amiga-600`, `fes.amiga-600-ntsc` | `a600-pal`, `a600-ntsc` | A600: ECS chips, 1 MiB of chip RAM, Gayle, Kickstart 2.05 or 3.1 |

## What is here

| File | Contents |
| --- | --- |
| `fes_de25_amiga_standard.sv` | The component for Platform Designer: clocks, host window, HDMI scanout. Follows the Atari ST's |
| `fes_amiga_core.sv` | The machine, its 68000 and everything below, on the machine clock |
| `amiga_sdram.sv` | The machine's memories in one SDRAM chip |
| `amiga_firmware.sv` | The Kickstart on its way into that chip |
| `amiga_disks.sv` | The host's Disk operations: what is in each drive |
| `amiga_disk_link.sv` | The disks' data between the machine and the host's memory |
| `amiga_window.sv` | Picture, sound and disks on the one way into the host's memory |
| `amiga_picture.sv` | The visible part of the picture, as RGB565 for FES's capture |
| `amiga_input.sv` | Keyboard, mouse and two pads on the A500's connectors |
| `model_clocks.py`, `machine_pll_*.ip` | The two clocks |
| `build.py`, `signoff_bases.py`, `amiga-clocks.sdc` | The Quartus project on FES's shared builder |
| [`../producers/build_amiga_package.py`](../producers/build_amiga_package.py) | The package producer that `fes/core.toml` names |

**Clocks.** The machine clock is 28.375000 MHz for PAL, 5.6 ppm below the A500's,
and exactly 28.636364 MHz for NTSC. The SDRAM uses it too. The host's side runs at
100 MHz and HDMI at 74.25 MHz; everything that crosses is in FES's shared modules.

**Memory.** Every chip-bus slot has an SDRAM access of its own at a fixed place, so
nothing else can delay the machine. A second access per slot serves the ROM, fast
RAM, refresh and the Kickstart's upload. There is room for 2 MiB of chip RAM and then
slow RAM from 0, for the ROM at 3 MiB, and for 8 MiB of fast RAM at 8 MiB. Disk images stay in the
host's memory.

**Kickstart.** The host uploads 256 KiB, the size of 1.2 and 1.3, or for an A500+ or A600
the 512 KiB of the later ones, before it releases the machine. The package contains no ROM.

**Picture.** Each field goes to the host as one frame of 14 MHz pixels, 52 µs by
286 lines for PAL and 52.5 µs by 240 lines for NTSC. The host scales it. Super high
resolution has twice as many pixels, and each frame pixel is the mean of two.

**Keys.** Insert is Help, Num Lock and Scroll Lock are the keypad's parentheses,
and the Menu key doubles as the right Amiga key. Ctrl and both Amiga keys reset
the machine. The first pad is a joystick in port 2. The second takes port 1 from
the mouse when it is pressed, and the next mouse movement gives it back.

**Hard disk.** `fes.media.ata-disk`, served sector by sector through FES's paged
window. An A600 has it on its IDE port. With a disk the others get the [controller](../../../cores/fes-amiga/README.md#hard-disk)
and 8 MiB of fast RAM, for what starts from it. Without one it is a plain A500, as
games on floppies expect. The disk goes in while the machine is held. It needs
Kickstart 1.3 or later.

**Floppy.** DF0 and DF1 read and write their ADF in the host's memory. DF1 is
connected only when it holds a disk as the machine starts, because Kickstart 1.3's
poll of an empty DF1 can spoil a read of DF0: it steps the head without waiting for
its turn at the drives, and AmigaDOS then asks for DF0's disk back. FES has
no media interface that fits an ADF: the Atari ST's ends at 839,680 bytes and an
ADF has 901,120. So packages are built with `FLOPPY = 0`, without the drives'
units. The NTSC simulation runs with `FLOPPY = 1`.

## Run

These need an assembled FES tree, which `fes/core.toml` pins to one commit of
fes. With a clone of [fes](https://github.com/fes-system/fes) that contains it:

```sh
python3 fes/scripts/native_core.py assemble --repo fes-amiga \
  --commit $(git -C fes-amiga rev-parse HEAD) --output /new/tree
cd /new/tree/sources/misteross
python3 -m unittest tests.test_amiga_de25        # project, package and clock contracts
make -C boards/de25nano/amiga sim                # needs Verilator, takes a few minutes
make -C boards/de25nano/amiga build MODEL=a500-pal QUARTUS_ROOTDIR=/absolute/altera_pro/26.3 \
  VENDOR_ARCHIVE=/absolute/DE25-Nano_revB_v.1.0.0_ResourcePackage.zip OUTPUT=/new/private/path
```

`sim` checks the memory controller against FES's SDRAM chip model with its
timing, the way of the disks' data under random load, the input mapping, and then
the whole component. That last bench plays the
host: it uploads the open diagnostic ROM through the mailbox, releases the
machine, and compares every picture and every sound sample that arrives in the
host's memory with what the machine sent. It serves a hard disk, which the
diagnostic reads and writes, and in the NTSC run a floppy as well. The A500+ and the A600 run in PAL.

## Open

- **Quartus.** No build exists. The Yosys synthesis for Cyclone V that stands in
  for one gives about 13,000 look-up tables and 6,200 registers for
  `fes_amiga_core`, with no latches. It says nothing about timing.
- **Clock review.** `parent_sha256` in `model_clocks.py` is empty until Quartus has
  generated the peripheral subsystem. In fes, `scanout/audio_reference.py` needs
  a `PER_MODEL_PLLS` entry for each of the six core ids that points to
  `model_clocks.py`, and all six in `STEREO_AUDIO_CORES`. Without them the
  package producer only passes with `--compile-only`.
- **Sign-off.** `signoff_bases.py` holds the reviewed bases of the Atari ST, which
  has the same shared modules under the same constraints. The first fit of the
  Amiga has to be held against them.
- **SDRAM pins.** The controller meets the chip's data sheet with half a clock,
  17 ns, on either side of the read capture. That is unproven on the board.
- **Floppy interface, runtime and catalogue.** An Amiga disk interface, the
  admission of the six ids and their catalogue rows belong in fes.
