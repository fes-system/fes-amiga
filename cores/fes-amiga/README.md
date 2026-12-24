# FES Amiga 500

A cycle-accurate Amiga 500 with the original chip set, PAL and NTSC, written for
this repository. It contains no RTL from another core.

It has only run in simulation. It has not been through Quartus and has not been
on a board.

| Part | What is there |
| --- | --- |
| Processor | [FES 68000](rtl/cpu68000/README.md) on the standard bus, 7.09 MHz PAL or 7.16 MHz NTSC. Any other CPU with a 68000 bus can take its place |
| Agnus | OCS 8371 (PAL) or 8370 (NTSC): beam, DMA slots, Copper, blitter, sprites, bitplanes |
| Denise | OCS 8362: up to 6 planes, hires, hold-and-modify, extra half-brite, dual playfield, 8 sprites, collisions |
| Paula | 8364: 4 audio channels, disk controller, serial port, pots, interrupts |
| CIAs, Gary | Two 8520s; address decoding, DTACK and VPA |
| Memory | 512 KiB of chip RAM, 512 KiB of slow RAM at C00000 if wanted, Kickstart at F80000, an extension ROM at E00000 if wanted |
| Expansion | Two boards beside the machine, if wanted: 2, 4 or 8 MiB of fast RAM, and a hard disk controller that Kickstart 1.3 and later start from |
| Around it | Keyboard controller with its handshake, 1 to 4 floppy drives that read and write ADF images, the analogue audio filters |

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
- **Chip and slow RAM.** One port of 1 MiB, 16 bits wide, with at most one
  access per slot. `ram_req` lasts one clock, in phase 1, and the data of a read
  has to be there from the end of phase 5 to the end of phase 7. That leaves an
  SDRAM on the same clock four cycles, and phases 0, 6 and 7 for something else.
- **ROM.** 1 MiB, the Kickstart in the lower half. `rom_req` lasts one clock, in
  phase 5, and the data has to be there from the end of the next phase 1. A
  256 KiB Kickstart goes in twice.
- **Floppy images.** Each drive asks for one word of its ADF at a time and holds
  the request until `fd_ack`. The 256 words of a sector have to arrive within
  25,000 clocks, while its header passes the head. What Paula writes goes back to
  the image the same way; `fd_writing` is set while a track is on its way in.
- **Expansion.** `exp_sel` claims a CPU cycle for a board by its address alone,
  and `exp_ready` ends it. `rtl/zorro.sv` goes there, with `rtl/ata_drive.sv`
  behind it. The drive asks for one sector at a time and passes it through a
  buffer of 256 words, in the order in which the bytes lie in the image.
- **Picture.** `rgb` holds one 14 MHz pixel for two clocks. Take it while bit 0 of
  `phase` is set; `video_x` and `video_y` are its place. The blanking and sync
  signals belong to the same pixel.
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
| `gary.sv` | Address decoding and bus cycles |
| `agnus.sv` | DMA slots, arbitration, addresses, bitplane and sprite control |
| `agnus_beam.sv`, `agnus_copper.sv`, `agnus_blitter.sv` | Beam counters and sync, Copper, blitter |
| `denise.sv` | Bitplane shifters, sprites, priorities, collisions, colours, mouse counters |
| `paula.sv`, `paula_audio.sv`, `paula_disk.sv` | Interrupts, serial, pots; one audio channel; disk |
| `cia8520.sv` | One CIA |
| `zorro.sv`, `disk_rom.sv` | Fast RAM and the disk controller, which configure themselves; the controller's boot ROM |
| `ata_drive.sv` | An ATA hard disk, for that controller or an IDE port |
| `a500_keyboard.sv`, `floppy_drive.sv`, `a500_audio.sv` | The parts around the chips |

Notes on the timing are at the head of each file and next to the rule they
explain.

## Hard disk

An A500 has no port for one, so the disk is on a Zorro II controller of our own.
Its ROM holds `fesdisk.device`, written for it in [`diskrom/`](diskrom/).
Kickstart 1.3 and later find it, mount what the disk's Rigid Disk Block describes
and start from it, file system included. An image that begins with `DOS`, as
emulators make them without a Rigid Disk Block, is one partition, DH0. Kickstart
1.2 doesn't look into the ROMs of boards, so it only sees the fast RAM.

`disk_rom.sv` is generated and committed. After a change to the driver, run
`make -C cores/fes-amiga/diskrom rom`, which needs a 68000 compiler.

## Tests

They need Verilator and a C++ compiler.

```sh
make -C cores/fes-amiga/sim test      # lint, chips, ata and machine
make -C cores/fes-amiga/sim chips     # each chip against a software model
make -C cores/fes-amiga/sim ata       # the hard disk behind a driver's bus cycles
make -C cores/fes-amiga/sim machine   # the diagnostic ROM on the whole machine
make -C cores/fes-amiga/sim vats VATS=<a clone of vAmigaTS>   # needs a 68000 assembler and half an hour
```

`chips_tb.cpp` takes the processor's place on the bus. It compares random blits,
display scenes, audio, disk tracks and so on with models written from the
Hardware Reference Manual.

`machine_tb.cpp` boots a ROM on the machine with the FES 68000. By default that is
the open diagnostic in [`diagnostic/`](diagnostic/), which needs no Kickstart. It
tests the chips from inside, measures DMA, timers, the disk and the blitter, and
lets you try mouse, joystick, keyboard and sound. It should run on a real A500 as
well, but nobody has tried: `make -C cores/fes-amiga/diagnostic rom` makes a
256 KiB image for an EPROM.

`vats.py` runs the test disks of [vAmigaTS](https://github.com/dirkwhoffmann/vAmigaTS)
and compares the pictures pixel by pixel. `vats.txt` lists what is known to differ.

To run a Kickstart of your own, build with `make machine` and start the bench by
hand. It saves pictures as PPM files.

```sh
build/machine/Va500_sim_top --rom kick13.rom --adf disk.adf --frames 600 --every 50 --picture boot.ppm
build/machine/Va500_sim_top --rom kick13.rom --adf none --hdf disk.hdf --fast 8 --frames 1200 --every 100 --picture hd.ppm
```

Never commit a Kickstart or Workbench image.
