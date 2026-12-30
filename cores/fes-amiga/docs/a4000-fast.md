# The Amiga 4000 with FES's fast 680x0

The [A4000](a4000.md) with another processor card: fes's
[fast 680x0](https://github.com/fes-system/fes/blob/main/sources/misteross/cores/fes-common/rtl/fast68k/README.md), a pipelined
processor that runs programs for a 68040 and copies no real one. The main board, the chips and the disks are
the same modules, and run as they do with the 68030. That A4000 stays as it is, as a core of its own.

| Part | What is there |
| --- | --- |
| Processor | The 68040's instructions, MMU and FPU, two caches of 16 KiB, at 170.24 MHz PAL or 171.88 MHz NTSC |
| Second-level cache | 128 KiB for fast RAM and the Kickstart, in `rtl/fast_card.sv` |
| Memory | The A4000's: 2 MiB of chip RAM, 16 MiB at 07000000 and 48 MiB on a Zorro III board |

## Clocks

One PLL makes the machine's clock, three times that for the SDRAM and six times that for the card. They all rise
together, so there are no crossings between unrelated clocks: a signal leaves a register on one and ends in a
register on another, and the timing analyser checks every such path.

## Memory

- **Fast RAM** is the DE25-Nano's second SDRAM chip, which shares all its pins but one with the first. The first has the
  machine's chip RAM, at fixed times that nothing may move. `boards/de25nano/amiga/fast_card_sdram.sv` uses the
  clocks that are left. It moves lines of 32 bytes; a read starts with the eight bytes that the processor waits for.
- **The second-level cache** is direct mapped and writes back. It survives a reset of the processor. When the machine
  starts anew, the Kickstart's lines go.
- **Chip RAM and registers** are not cached, because the chips write to memory behind the processor's back. These cycles
  go to the main board at the speed of a 68EC020's, with its bus sizing.
- **Interrupts.** The processor goes on while a write to a chip register is under way, so it could leave an interrupt
  handler before Paula has taken the request away, and enter it again. The card hides requests until such
  a write has had its effect.

## Software for a 68040

As on an A4000 with a 68040, the hard disk should have Commodore's `68040.library` in `LIBS:`; Workbench 3.1's Install
disk has it. It also does the FPU instructions that a 68040 leaves to software, such as FSIN, FETOX and packed decimal numbers. Without it Kickstart 3.1 passes every bus error to the illegal instruction vector, which ends the program.
WHDLoad 20.0 needs it: while it unpacks itself it can read two bytes past the end of the memory at 07000000.

The card's memory gives FE50 as its manufacturer in the autoconfiguration, a number that no maker has. 2011, which the
other models use, is the emulator UAE's. WHDLoad looks for UAE's debugger when it finds that number, at an address where an
A4000 answers with a bus error.

## Tests

| Where | What it checks |
| --- | --- |
| `fast` in `sim` | 2000 random programs on the card with a model of the board that has ports of 8, 16 and 32 bits, the SDRAM chips' own rules, other traffic on them, interrupts, and an MMU that puts every second page into fast RAM. The memory afterwards must be the 68020's |
| `fast` in the board layer | The open diagnostic ROM on the whole board |
| `boot-a4000fast` in `sim` | A Kickstart: `make boot-a4000fast ROM=<file>` |

In simulation Kickstart 3.1 (40.68) starts Workbench 3.1 from a hard disk; its desktop is complete after 1.6 seconds.
On a DE25-Nano it runs Workbench and games: see [the list](tested-software.md#the-amiga-4000-with-fess-fast-680x0).
A benchmark of integer code (Dhrystone, a sort, CRC, chunky to planar, Doom's drawing loops) takes a ninth to an
eleventh of the 28 MHz 68030's time there, the better figure with an operating system that turns the MMU's copyback
pages on. Anything that waits for the chips, such as drawing into chip RAM, gains far less.

## In the FPGA

The PAL machine takes 70 % of a DE25-Nano's logic and half of its block RAM; the FPU is 8 % of the logic. The processor's clock is the tight one: it
keeps 0.1 to 0.4 ns, and only with Quartus's high performance effort and its router's maximum timing effort, which `build.py`
asks for in this model alone.
