# DE25-Nano standard Amiga 500, 500 Plus, 600, 1200, 4000 and CD32

This directory puts the [FES Amiga 500](../../../cores/fes-amiga/README.md) on
the DE25-Nano behind the same shell as FES's other computers there: the board
recipe's computer mailbox, the Kickstart uploaded at launch, the machine in
the board's SDRAM, and pictures and sound handed to the host's CPU.

Every machine has been through Quartus and has run on a board:
[What has run on a board](#what-has-run-on-a-board). What is left is under [Open](#open).

Each machine is one core that runs in PAL or in NTSC. Its Standard setting
(`fes.machine.model`) chooses at launch, and PAL is the default:

| Core | Model | Machine |
| --- | --- | --- |
| `fes.amiga` | `a500` | A500: original chips, 512 KiB of chip RAM and 512 KiB of slow RAM, Kickstart 1.2 or 1.3 |
| `fes.amiga-500plus` | `a500plus` | A500+: ECS chips, 1 MiB of chip RAM, Kickstart 2.04 or 3.1 |
| `fes.amiga-600` | `a600` | A600: ECS chips, 1 MiB of chip RAM, Gayle, Kickstart 2.05 or 3.1 |
| `fes.amiga-1200` | `a1200` | [A1200](../../../cores/fes-amiga/docs/a1200.md): 68EC020, AGA chips, 2 MiB of chip RAM, Gayle, Kickstart 3.0 or 3.1 |
| `fes.amiga-1200-030` | `a1230` | [A1200 with a 68030 card](../../../cores/fes-amiga/docs/a1200-68030.md): the same with a 28 MHz 68030 and 64 MiB of fast RAM |
| `fes.amiga-1200-030-fpu` | `a1230fpu` | The same with a 68882 FPU beside the 68030 |
| `fes.amiga-cd32` | `cd32` | [CD32](../../../cores/fes-amiga/docs/cd32.md): an A1200 with Akiko and a CD drive, without disks, Kickstart 3.1 and its extended ROM |
| `fes.amiga-4000` | `a4000` | [A4000](../../../cores/fes-amiga/docs/a4000.md): a 28 MHz 68030 with a 68882, AGA chips, 2 MiB of chip RAM, 16 MiB of fast RAM and 48 on a Zorro III board, the A4000's Kickstart 3.0 or 3.1 |
| `fes.amiga-4000-fast` | `a4000fast` | [A4000 with FES's fast 680x0](../../../cores/fes-amiga/docs/a4000-fast.md): the same with a 68040-compatible processor at 170 MHz and 128 KiB of second-level cache, without an FPU |
| `fes.amiga-next` | `amiganext` | [AmigaNext](../../../cores/fes-amiga/docs/amiganext.md): that A4000 with AROS's two ROMs and a board for graphics and 16-bit sound |

## What is here

| File | Contents |
| --- | --- |
| `fes_de25_amiga_standard.sv` | The component for Platform Designer: clocks, host window, HDMI scanout. Follows the Atari ST's |
| `fes_amiga_core.sv` | The machine, its processor and everything below, on the machine clock |
| `amiga_sdram.sv`, `a1200_sdram.sv` | The machine's memories in one SDRAM chip; the A1200's at three times the clock |
| `a1230_sdram.sv`, `fast_card_sdram.sv` | The processor cards' fast RAM in the other SDRAM chip: the 68030's and the fast 680x0's |
| `amiga_memory_clear.sv` | Zeros for the RAM before the machine starts |
| `amiga_firmware.sv` | The Kickstart on its way into the first chip |
| `amiga_disks.sv` | The host's Disk operations: what is in each drive |
| `amiga_disk_link.sv` | The disks' data between the machine and the host's memory |
| `amiga_cd_unit.sv`, `amiga_cd_link.sv` | The same two for a CD32's disc |
| `amiga_window.sv` | Picture, sound, disks and the AmigaNext's graphics board on the one way into the host's memory |
| `amiga_picture.sv` | The visible part of the picture, as RGB565 for FES's capture |
| `amiga_screen.sv` | The AmigaNext's choice of picture: the Amiga's frames or its graphics board's, which stay where they are |
| `amiga_input.sv` | Keyboard, mouse and two pads on the A500's connectors |
| `model_clocks.py`, `machine_pll_*.ip` | The clocks of each model, for both standards |
| `build.py`, `signoff_bases.py`, `amiga-clocks.sdc` | The Quartus project on FES's shared builder |
| [`../producers/build_amiga_package.py`](../producers/build_amiga_package.py) | The package producer that `fes/core.toml` names |

**PAL and NTSC.** The two standards differ in the machine clock and in the lines of a picture. One PLL
makes the clock, and the core retunes it over the PLL's reconfiguration bus with fes's
`fes_pll_reconfig_hvio`. A new core starts on the PLL's NTSC clocks, because that is what Quartus fits, and sets PAL
itself. The host writes the setting while it holds the machine. Then the core waits until the machine has been
still for 0.3 ms, puts the SDRAM into self refresh, retunes, waits for the lock, and answers.
So a change needs a restart of the machine and no second bitstream. Timing is signed off at NTSC's clocks, the faster ones.

**Clocks.** The machine clock is 28.375000 MHz for PAL, 5.6 ppm below the A500's,
and exactly 28.636364 MHz for NTSC. The SDRAM uses it too. The host's side runs at
100 MHz and HDMI at 74.25 MHz; everything that crosses is in FES's shared modules.

An A1200's SDRAM needs a clock of exactly three times the machine's, from the same
PLL, which leaves less choice: 28.373016 MHz (76 ppm slow) and 85.1 MHz for PAL,
28.645833 MHz (331 ppm fast) and 85.9 MHz for NTSC. The audio master clock is 226 and
913 ppm low, and HDMI allows 1,000. The machine's samples still reach the host at 48 kHz.
The 68030 card adds a fourth clock of twice the machine's.

**Memory.** Every chip-bus slot has an SDRAM access of its own at a fixed place, so
nothing else can delay the machine. A second access per slot serves the ROM, fast
RAM, refresh and the Kickstart's upload. There is room for 2 MiB of chip RAM and then
slow RAM from 0, for the ROM at 3 MiB, and for 8 MiB of fast RAM at 8 MiB. Disk images stay in the
host's memory.

An A1200 has the same two accesses per slot and the same map, but each is a burst of
64 bits: Alice reads four words at once, and the 68EC020 gets its 32 bits. The 68030 card's fast RAM
is the board's second SDRAM chip, which the other models but the A4000 leave alone. The A4000 has its
main board's 16 MiB in the last quarter of that chip and its Zorro III board in the others.

All RAM is cleared each time the core is loaded, because the SDRAM keeps its contents through that and
Kickstart would run what the last game left resident. It takes 0.8 s, on an A1200 0.4 s and with the
68030 card 0.6 s. The Kickstart arrives meanwhile, and the machine is held until both are done. A reset
from the keyboard keeps the memory, as on a real Amiga.

**Kickstart.** The host uploads 256 KiB, the size of 1.2 and 1.3, or for the other machines
the 512 KiB of the later ones, before it releases the machine. A CD32 takes 1 MiB: the
Kickstart, and behind it the extended ROM. The package contains no ROM.

**Picture.** Each field goes to the host as one frame of 14 MHz pixels, 52 µs by
286 lines for PAL and 52.5 µs by 240 lines for NTSC. The host scales it. When software
switches an ECS or AGA machine to the other of the two (`BEAMCON0`), the frames follow.
A mode with its own line length (`VARBEAMEN`) gives no proper picture. Super high
resolution has twice as many pixels, and each frame pixel is the mean of two. The
frame is RGB565, so an A1200's 24-bit colours lose their low bits on the way.

**Keys.** Insert is Help, Num Lock and Scroll Lock are the keypad's parentheses,
and the Menu key doubles as the right Amiga key. Ctrl and both Amiga keys reset
the machine. The first pad is a joystick in port 2. The second takes port 1 from
the mouse when it is pressed, and the next mouse movement gives it back.

A CD32's pad has seven buttons and FES's has four: the first is red, the second blue and Start is
play. With Select held, the first two are green and yellow, and left and right the shoulders.

**Hard disk.** `fes.media.ata-disk`, served sector by sector through FES's paged
window. An A600, A1200 or A4000 has it on its IDE port, the A1200 with 8 MiB of fast RAM beside it.
With a disk the others get the [controller](../../../cores/fes-amiga/README.md#hard-disk)
and 8 MiB of fast RAM, for what starts from it. Without one it is a plain A500, as
games on floppies expect. The disk goes in while the machine is held. It needs
Kickstart 1.3 or later. With `fes.fabric.de25-ata-paged-large` it takes images
under 128 GiB. Kickstart 3.1's driver addresses a disk by cylinder, so 65,535 cylinders of
16 heads and 63 sectors, 31.5 GiB, are what it reaches. Past 4 GB the file system
must also use SCSI commands, as PFS3 can, because the driver's own have 32-bit byte
offsets.

**Floppy.** DF0 and DF1 are `fes.media.pc-floppy`'s drives with
`fes.media.pc-floppy-adf` beside it, which makes them take ADF images of 901,120
bytes. They read and write the image in the host's memory. With the optional
`fes.media.pc-floppy-tracks` they also play
[raw tracks](https://github.com/fes-system/fes/blob/main/sources/mister-packages/docs/computer-io.md#images-of-raw-tracks-fesmediapc-floppy-tracks-10),
which the host makes from an IPF file. Such a disk is always write-protected. DF1 is
connected only when it holds a disk as the machine starts, because Kickstart 1.3's
poll of an empty DF1 can spoil a read of DF0: it steps the head without waiting for
its turn at the drives, and AmigaDOS then asks for DF0's disk back.

**CD.** `fes.media.atapi-cd`, on the CD32 alone. The host answers an ATAPI drive's commands and fills a
ring in the window. The link asks for the table of contents when a disc goes in, and for
raw sectors from where the machine reads to the end of the disc; a new read ends the one before.
Music comes the same way as data, so it needs no other path. A disc can be changed at any time.

**Saves.** `fes.fabric.de25-save-memory`, on the CD32 alone. The host puts a game's 1 KiB into the
window before the machine starts, and `amiga_save_memory.sv` loads the EEPROM with it. After each
transfer that the machine ends with a stop, the unit copies the whole EEPROM into the window, 0.1 ms
or more, and names the copy. So the host always finds a complete one, and stores it when the core
stops. If the machine writes again during a copy, the copy begins anew after that. A transfer that a
hold cuts off is not copied. If it wrote during the copy of the transfer before, that one is lost too
and the older copy stays. The host keeps one
save memory for each game and disc, where a real CD32 has one for all.

## What has run on a board

As of 30 December 2026. A package is only built if it meets timing at every corner and passes
FES's sign-off, and every model has had one. "Diagnostic" is the
[open ROM](../../../cores/fes-amiga/README.md#tests) reporting "Every test passed" on a
DE25-Nano. A result belongs to the build that ran, so a later change to the RTL has to earn it again.

All of these ran on the builds that had a core for each standard, which is what `-pal` and `-ntsc` name here
and in the table of sizes. The cores with both standards have not run on a board yet.

| Model | Diagnostic | Other software |
| --- | --- | --- |
| `a500-pal` | Passed | Kickstart 1.2 and 1.3, Workbench 1.3 from floppy and hard disk, 13 floppy games |
| `a500-ntsc` | Passed | Kickstart 1.2, Workbench 1.3 from floppy and hard disk, two floppy games |
| `a500plus-pal` | Passed | Workbench 2.0 from floppy and hard disk, 3.1 from floppy, three floppy games |
| `a500plus-ntsc` | Passed | The same Workbenches, one floppy game |
| `a600-pal` | Passed | The same Workbenches, two floppy games |
| `a600-ntsc` | Passed | The same Workbenches, one floppy game |
| `a1200-pal` | Passed | Kickstart 3.0 and 3.1, Workbench 3.1 from floppy and hard disk, four floppy games, a WHDLoad game and a 10.3 GB disk image |
| `a1200-ntsc` | Not noted | Kickstart 3.0 and 3.1, Workbench 3.1 from floppy and hard disk, two floppy games |
| `a1230-pal` | Passed, with all 64 MiB of fast RAM | Kickstart 3.1, Workbench 3.1 from floppy and hard disk, four floppy games, two WHDLoad games |
| `a1230-ntsc` | Passed, with all 64 MiB of fast RAM | Workbench 3.1 from hard disk, one floppy game |
| `a1230fpu-pal` | Passed, with the FPU and all 64 MiB of fast RAM | The same as `a1230-pal`, and benchmarks and demos that use the FPU |
| `a1230fpu-ntsc` | Passed, with the FPU and all 64 MiB of fast RAM | Workbench 3.1 from hard disk, one floppy game |
| `cd32-pal` | Passed | Seven discs with the pad or the mouse, CD music, and a high score kept in the save memory |
| `cd32-ntsc` | Not noted | The start screen, four discs and a high score kept in the save memory |
| `a4000-pal` | Passed, with the FPU and 16 and 48 MiB of fast RAM | Kickstart 3.0 and 3.1, Workbench 3.1 from hard disk and floppy, three floppy games, a WHDLoad game |
| `a4000-ntsc` | Passed, with the FPU and 16 and 48 MiB of fast RAM | Workbench 3.1 from hard disk, one floppy game |
| `a4000fast-pal` | Passed, with the FPU | Workbench 3.1 from hard disk, two floppy games, a WHDLoad game, benchmarks and demos that use the FPU |
| `a4000fast-ntsc` | Passed, with the FPU | Workbench 3.1 from hard disk, one floppy game, a demo that uses the FPU |
| `amiganext-pal` | Passed, with the FPU | AROS from hard disk, with its desktop at 1280 x 720 on the graphics board, mouse, keyboard and shell |

[Real software on a DE25-Nano](../../../cores/fes-amiga/docs/tested-software.md) lists every title,
how far it was played, what failed and which build ran. Those builds have the 68000 and the 68EC020 from
fes. Three fixes that came out of the tests are in all models' RTL since 51cfe14, and every model
has run a build with them.

Pictures and sound were checked in the stream that the host sends over the network, the AmigaNext's desktop on HDMI as well.

The whole design takes this much of the device's 46,800 ALMs:

| Model | ALMs | Built from |
| --- | --- | --- |
| `a500-pal`, `a500-ntsc` | 14,712 and 14,720 | 627efd3 |
| `a600-pal` | 15,016 | 627efd3 |
| `a1200-pal` | 19,017 | eddb1c3 |
| `a1230-pal`, `a1230-ntsc` | 22,057 and 22,031 | 989dc92 |
| `a1230fpu-pal`, `a1230fpu-ntsc` | 27,826 and 27,831 | e80c6e8 |
| `cd32-pal` | 18,957 | eddb1c3 |
| `a4000-pal`, `a4000-ntsc` | 27,984 and 28,045 | c388d6d |
| `a4000fast-pal`, `a4000fast-ntsc` | 32,802 and 32,700 | 42727c1 |
| `amiganext-pal` | 35,004 | 8f9c881 |

## Run

These need an assembled FES tree, which `fes/core.toml` pins to one commit of
fes. With a clone of [fes](https://github.com/fes-system/fes) that contains it:

```sh
python3 fes/scripts/native_core.py assemble --repo fes-amiga \
  --commit $(git -C fes-amiga rev-parse HEAD) --output /new/tree
cd /new/tree/sources/misteross
python3 -m unittest tests.test_amiga_de25        # project, package and clock contracts
make -C boards/de25nano/amiga sim                # needs Verilator, takes a few minutes
make -C boards/de25nano/amiga build MODEL=a500 QUARTUS_ROOTDIR=/absolute/altera_pro/26.3 \
  VENDOR_ARCHIVE=/absolute/DE25-Nano_revB_v.1.0.0_ResourcePackage.zip OUTPUT=/new/private/path
```

`sim` checks the memory controller against FES's SDRAM chip model with its
timing, the way of the disks' data under random load, the input mapping, and then
the whole component. That last bench plays the
host: it uploads the open diagnostic ROM through the mailbox, releases the
machine, and compares every picture and every sound sample that arrives in the
host's memory with what the machine sent. It serves a hard disk, which the
diagnostic reads and writes, and a floppy. The A500, the A1200 and the CD32 run in PAL and in NTSC, the other models in PAL, and the
CD32 without disks. At the end of every run the machine starts again in the other standard. The
CD32 also gets a save memory from the host, and a small program changes a page of it.

## Open

- **Not tried on a board.** Picture and sound at the HDMI connector, except the AmigaNext's desktop, and any game for
  longer than about a minute.
- **The end of a hard disk.** On an A600, A1200 or A4000 the last sectors of an image whose size is not a whole
  number of 516,096 bytes can't be read until [fes PR 1490](https://github.com/fes-system/fes/pull/1490)
  is in the host's software.
- **The 68030's clock.** Without the FPU it has 0.70 ns to spare in PAL and 0.62 ns in NTSC, with it
  0.63 and 0.47 ns, and in the A4000 0.65 and 0.61 ns. The FPU isn't what limits it. That changes from fit to fit: an earlier one had 0.003 ns.
- **The fast 680x0's clock.** It has 0.10 ns to spare in PAL and 0.39 ns in NTSC; which of the two is tighter changes from fit to fit. The AmigaNext has 0.23 ns.
- **Clock review.** `parent_sha256` in `model_clocks.py` is still empty for every model. Packages are
  built without it.
- **SDRAM pins.** The controller meets the chip's data sheet with half a clock,
  17 ns, on either side of the read capture. The A1200's
  has 5.9 ns from a command to the chip's clock edge, 2 of them for its setup time, and
  samples 17.5 ns after a word leaves the chip, where FES's RAM tester found the data
  valid. Both work on the boards that ran them; the margin there has not been measured.
- **Catalogue.** The rows for the A500, A500+, A600 and A1200 are in fes-distribution, held back
  from users. The CD32 has none.
