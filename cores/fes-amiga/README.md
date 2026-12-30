# FES Amiga 500, 500 Plus and 600

A cycle-accurate Amiga 500 with the original chip set, and the A500+ and A600 with
the Enhanced Chip Set (ECS), PAL and NTSC, written for this repository. It contains
no RTL from another core.

All three have run on a DE25-Nano, in PAL and NTSC, and passed the diagnostic ROM there. They
also started Workbench and ran games: [the list](docs/tested-software.md). [What has run on a board](../../boards/de25nano/amiga/README.md#what-has-run-on-a-board)
says what that covers.

| Part | What is there |
| --- | --- |
| Processor | [FES 68000](https://github.com/fes-system/fes/blob/main/sources/misteross/cores/fes-common/rtl/m68000/README.md), which fes keeps for all its cores, on the standard bus, 7.09 MHz PAL or 7.16 MHz NTSC. Any other CPU with a 68000 bus can take its place |
| Agnus | OCS 8371 (PAL) or 8370 (NTSC): beam, DMA slots, Copper, blitter, sprites, bitplanes. ECS 8372A or 8375: up to 2 MiB of chip RAM, blits of up to 32768 by 32768, a beam that programs can set up |
| Denise | OCS 8362: up to 6 planes, hires, hold-and-modify, extra half-brite, dual playfield, 8 sprites, collisions. ECS 8373: super high resolution, a blank border, DIWHIGH |
| Paula | 8364: 4 audio channels, disk controller, serial port, pots, interrupts |
| CIAs, Gary | Two 8520s; address decoding, DTACK and VPA |
| Gayle | The A600's address map, IDE port with its interrupt, and ID. The PCMCIA slot is empty |
| Memory | 512 KiB to 2 MiB of chip RAM, 512 KiB of slow RAM at C00000 if wanted, Kickstart at F80000, an extension ROM at E00000 if wanted |
| Expansion | Two boards beside the machine, if wanted: 2, 4 or 8 MiB of fast RAM, and a hard disk controller that Kickstart 1.3 and later start from |
| Around it | Keyboard controller with its handshake, 1 to 4 floppy drives that read and write ADF images and play images of raw tracks, the analogue audio filters |

`rtl/a1200_machine.sv` is an Amiga 1200 with the AGA chips, for the
[shared 68EC020](https://github.com/fes-system/fes/blob/main/sources/misteross/cores/fes-common/rtl/m68020/README.md): [docs/a1200.md](docs/a1200.md). It is a CD32 too:
[docs/cd32.md](docs/cd32.md). `rtl/a1230_card.sv` gives it a 68030 instead, with or without a 68882 FPU: [docs/a1200-68030.md](docs/a1200-68030.md).
The two together also make an Amiga 4000: [docs/a4000.md](docs/a4000.md), and with
fes's own fast processor for a 68040's programs: [docs/a4000-fast.md](docs/a4000-fast.md).
The AmigaNext, for AROS, starts from that: [docs/amiganext.md](docs/amiganext.md).

Not there: the real-time clock of the A501, the light pen and genlock. [docs/accuracy.md](docs/accuracy.md) says what the timing is
based on and where it is known to differ from a real A500.

## Using it

`rtl/a500_machine.sv` is the machine without its processor. Its ports are
commented there; these are the ones that need more than a line.

- **Clock.** One `clk`, 28.37516 MHz for PAL and 28.63636 MHz for NTSC. It runs
  everything. A slot of the chip bus is one colour clock, or 8 cycles of `clk`,
  and `phase` counts them. The machine gives the CPU its clock as two enables.
- **CPU bus.** The pins of a 68000. Everything the CPU sends has to come from
  registers on `clk`.
- **Model.** Agnus, Denise, the chip RAM's size, slow RAM and Gayle are inputs that stand
  still while the machine runs. An A500 has OCS chips, or an ECS Agnus in later ones. An
  A500+ has two ECS chips, 1 MiB of chip RAM and no slow RAM; an A600 is the same with
  Gayle.
- **Chip and slow RAM.** One port of 2.5 MiB, slow RAM last, 16 bits wide, with at most one
  access per slot. `ram_req` lasts one clock, in phase 1, and the data of a read
  has to be there from the end of phase 5 to the end of phase 7. That leaves an
  SDRAM on the same clock four cycles, and phases 0, 6 and 7 for something else.
- **ROM.** 1 MiB, the Kickstart in the lower half. `rom_req` lasts one clock, in
  phase 5, and the data has to be there from the end of the next phase 1. A
  256 KiB Kickstart goes in twice.
- **Floppy images.** Each drive asks for one word of its ADF at a time and holds
  the request until `fd_ack`. The 256 words of a sector have to arrive within
  23,000 clocks, while its header passes the head, also when the head changed
  sides just before the sync words. What Paula writes goes back to the image the
  same way; `fd_writing` is set while a track is on its way in.
  With `fd_raw` the image is raw tracks: MFM cells with how long they last, noise
  included, for disks that no list of sectors can hold. The drive reads those only.
- **Expansion.** `exp_sel` claims a CPU cycle for a board by its address alone,
  and `exp_ready` ends it. `rtl/zorro.sv` goes there, with `rtl/ata_drive.sv`
  behind it. The drive asks for one sector at a time and passes it through a
  buffer of 256 words, in the order in which the bytes lie in the image.
- **IDE port.** `ide_cs_n` to `ide_irq` are the A600's. An `ata_drive` fits there as it is.
- **Picture.** `rgb` holds one 14 MHz pixel for two clocks. Take it while bit 0 of
  `phase` is set; `video_x` and `video_y` are its place. In super high resolution the two
  clocks have different pixels. The blanking and sync signals belong to the same pixel.
- **Sound.** `audio_l` and `audio_r` are signed 16-bit samples behind the A500's
  two filters, new every eight slots, so about 443,000 times a second.
- **Keyboard.** Raw Amiga key codes with `key_up`, taken when `key_ready` is set.

## How it works

Agnus decides in phase 0 who gets the slot. The address is out in phase 1, read
data arrives by the end of phase 5, and the register write that goes with it is
in phase 7. All of the chips see the register address bus and the data bus, as in
the original, so a Copper MOVE or a bitplane fetch is one transfer from RAM to a
register.

| File | Contents |
| --- | --- |
| `a500_machine.sv` | Top level: data bus, ports, ROM, reset |
| `gary.sv`, `gayle.sv` | Address decoding and bus cycles, the A600's too; Gayle's registers |
| `agnus.sv` | DMA slots, arbitration, addresses, bitplane and sprite control |
| `agnus_beam.sv`, `agnus_copper.sv`, `agnus_blitter.sv` | Beam counters and sync, Copper, blitter |
| `denise.sv` | Bitplane shifters, sprites, priorities, collisions, colours, mouse counters |
| `paula.sv`, `paula_audio.sv`, `paula_disk.sv` | Interrupts, serial, pots; one audio channel; disk |
| `cia8520.sv` | One CIA |
| `zorro.sv`, `disk_rom.sv` | Fast RAM and the disk controller, which configure themselves; the controller's boot ROM |
| `ata_drive.sv` | An ATA hard disk, for that controller or an IDE port |
| `a500_keyboard.sv`, `floppy_drive.sv`, `floppy_tracks.sv`, `a500_audio.sv` | The parts around the chips |

Notes on the timing are at the head of each file and next to the rule they
explain.

## Hard disk

An A600 has it on its IDE port, where Kickstart 2.05 and later find it. An A500 or A500+
has no such port, so there the disk is on a Zorro II controller of our own.
Its ROM holds `fesdisk.device`, written for it in [`diskrom/`](diskrom/).
Kickstart 1.3 and later find it, mount what the disk's Rigid Disk Block describes
and start from it, file system included. An image that begins with `DOS`, as
emulators make them without a Rigid Disk Block, is one partition, DH0. Kickstart
1.2 doesn't look into the ROMs of boards, so it only sees the fast RAM.

`disk_rom.sv` is generated and committed. After a change to the driver, run
`make -C cores/fes-amiga/diskrom rom`, which needs a 68000 compiler.

## Tests

They need Verilator and a C++ compiler. `machine` and `vats` also need the 68000 from
fes, and `a1200`, `boot`, `boot-030`, `boot-030fpu`, `boot-a4000` and `boot-cd32` its 68EC020 or 68030: run them in an
[assembled tree](../../boards/de25nano/amiga/README.md#run), or add
`M68000=<a clone of fes>/sources/misteross/cores/fes-common/rtl/m68000` and
`M68020=` with the `m68020` folder beside it.

```sh
make -C cores/fes-amiga/sim test      # everything but vats
make -C cores/fes-amiga/sim chips     # each chip against a software model
make -C cores/fes-amiga/sim ata       # the hard disk behind a driver's bus cycles
make -C cores/fes-amiga/sim cd32      # what a CD32 has beside an A1200
make -C cores/fes-amiga/sim gary      # an A4000's Fat Gary and Ramsey
make -C cores/fes-amiga/sim fast      # the A4000's fast processor card, in an assembled tree
make -C cores/fes-amiga/sim machine   # the diagnostic ROM on the whole machine
make -C cores/fes-amiga/sim vats VATS=<a clone of vAmigaTS>   # needs a 68000 assembler and more than an hour
```

`chips_tb.cpp` takes the processor's place on the bus. It compares random blits,
display scenes, audio, disk tracks and so on with models written from the
Hardware Reference Manual.

`machine_tb.cpp` boots a ROM on the machine with the FES 68000. By default that is
the open diagnostic in [`diagnostic/`](diagnostic/), which needs no Kickstart. It
tests the chips from inside, measures DMA, timers, the disk and the blitter, and
lets you try mouse, joystick, keyboard and sound. It should run on a real A500 as
well, but nobody has tried: [`fes/smoke.rom`](fes/smoke.rom) is the 256 KiB image for
an EPROM. FES's kit test starts every model with that file. After a change to the
diagnostic, `make -C cores/fes-amiga/diagnostic hex rom` builds both forms.

`vats.py` runs the test disks of [vAmigaTS](https://github.com/dirkwhoffmann/vAmigaTS)
and compares the pictures pixel by pixel, for an A500, for one with an ECS Agnus and for
an A500+. `vats.txt`, `vats-ecs.txt` and `vats-plus.txt` list what is known to differ.

To run a Kickstart of your own, build with `make machine` and start the bench by
hand. It saves pictures as PPM files.

```sh
build/machine/Va500_sim_top --rom kick13.rom --adf disk.adf --frames 600 --every 50 --picture boot.ppm
build/machine/Va500_sim_top --rom kick13.rom --adf none --hdf disk.hdf --fast 8 --frames 1200 --every 100 --picture hd.ppm
build/machine/Va500_sim_top --rom kick205.rom --ecs --gayle --chip-ram 1024 --no-slow-ram --frames 460 --every 60 --picture a600.ppm
```

Never commit a Kickstart or Workbench image.
