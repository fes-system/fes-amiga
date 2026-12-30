# How accurate the A500 is

The goal is that every slot of the chip bus goes to the same owner as in a real
Amiga 500 with the original chips, and that every register write acts at the
same pixel. This page says what that rests on, where it is known to fail, and
what had to be guessed. Most of it is about the original chips; the
[A500+ and the A600](#the-ecs-chips) have a section of their own.

The core has not been compared side by side with an A500: the evidence below is
material that others have published, and the comparisons with it ran in simulation.
[What has run on a board](../../../boards/de25nano/amiga/README.md#what-has-run-on-a-board)
is listed with the DE25-Nano layer. In simulation the core has booted AROS, and
Kickstart 1.3 from a hard disk. Kickstart 2.04 and 3.1 on the A500+ and 2.05 on the A600 reach the screen that asks for a disk.

## The evidence

| Source | What it settles |
| --- | --- |
| Amiga Hardware Reference Manual and other published descriptions of the chips | What the registers do, the DMA slots, the blitter's cycles, disk and keyboard formats |
| Photographs of real A500s running the [vAmigaTS](https://github.com/dirkwhoffmann/vAmigaTS) test disks | Timing. They win over everything else |
| Commodore's patent on Paula's data separator, [US 4,780,844](https://patents.google.com/patent/US4780844) | How the bits of a disk track are recovered, step by step |
| A [logic analyzer's trace](https://www.techtravels.org/2026/08/from-flux-to-filenames-335ms-inside-paula/) of the Paula in a PAL A500 | How Paula asks Agnus for its slots, and which slots a disk transfer takes |
| Pictures that the vAmiga emulator made of the same disks | Timing where there is no photograph |
| The AROS boot floppy | That an operating system starts from a floppy, opens its windows and runs its startup script. The script ends by asking for the AROS CD |

vAmigaTS is GPL-3.0 and not part of this repository. `make -C
cores/fes-amiga/sim vats VATS=<a clone of it>` runs its tests on the core and
compares the pictures, which takes more than an hour for all three
machines. The tests start without a
Kickstart, in the state in which one would leave the chips. The numbers here are
for its commit 119af0ad.

- **1,494 tests have a picture from the emulator for this machine.** 1,255 come out
  identical to the last pixel. [`sim/vats.txt`](../sim/vats.txt) lists the other 239 with
  the reason for each. 27 of those pictures show an A1200.
- **152 of those 239 have a photograph of an A500 that shows the difference**, and
  it agrees with the core, not with the emulator. This was measured: the core's
  picture was fitted to the photograph, and the pixels in dispute were compared
  with both.
- **100 more tests have only photographs**, most of them of the CIAs. They were
  compared by eye. Six differ, all of them tests of the CIAs' event counter; they are
  among the [known differences](#known-differences).

There are two limits. Most photographs show an A500 with the later ECS Agnus and
an OCS Denise; for the blitter, the audio channels, the disk and the CIAs there are
no others. And all of them show PAL machines. The NTSC timing rests on the manual
and on six pictures from the emulator.

## What the photographs settled

The manual does not say these things, or the emulator does them differently.

| Subject | What the core does | Tests |
| --- | --- | --- |
| Blitter lines | A line with a BLTSIZE width other than 2 takes the time of ordinary words, row by row | `irqtim1l`, `irqtim11l1`, `timing11l3`, `line12` |
| Blitter without BLTPRI | A CPU that has missed three slots stops the whole blitter, idle steps included. The count only runs while BLTPRI is clear | `toggle1` |
| Copper waiting for the blitter | It sees the busy flag two slots late | `waitblt3` |
| Copper DMA switched in mid-list | The restart, and the steps after a strobe, go by while the DMA is off. A fetch that is under way when it goes off still takes place, but its word is lost | `vblank1`, `lc2`, `dmatoggle1` |
| Bitplane DMA switched in mid-line | A fetch sequence can go on or start again in the same line | `bpoffbug1`, `reenable2`, `reenable3` |
| Sprite DMA switched off | The sprite whose turn it is three slots later still keeps its slot, without fetching | `sprdiscop1`, `sprdiscop2`, `sprdiscpu2` |
| Sprites next to bitplanes | Bitplane DMA locks sprites out from one slot before its first unit, also from the slots that it leaves idle. With an ECS Agnus the sprite still gets that one slot | `blocked4` |
| Fewer bitplanes in mid-line | BPLCON0 decides which serialisers load; what is in them runs out | `hilo`, `overscan5` |
| High resolution in mid-line | It goes off at once. When it comes on, the serialisers move by a single bit once more, and two pixels have an empty second half | `hilo`, `resmod1`, `resmod3` |
| Six planes in high resolution | None of them is fetched, but what a program writes to plane 6 halves the colour, as in low resolution | `copbpl1h`, `copbpl2h` |
| Dual playfield in mid-line | For one low-resolution pixel the colour index and the choice of playfield disagree | `sprites1`, `sprites5`, `sprcoll8d` |
| Collisions | Bit 15 of CLXDAT reads 1. The detector sees the display window one pixel late. With a single playfield, playfield 1 only matches where playfield 2 does | `sprcoll2` to `sprcoll8d` |
| Audio | The interrupt comes one slot after the state change. Switching DMA on costs one word from the old address. An interrupt that is still due when the DMA goes off comes when it is switched on again | `dmatim1` to `dmatim6`, `audtim3`, `audtim4` |
| Disk | A read ends when its last word leaves for memory, in the third slot. If no other word was waiting when that one was complete, it ends right there and the word is lost | `read3`, `read5` to `read8` |
| Serial output | Between two characters SERDATR shows the shift register empty for one slot | `tsre1` |
| CIA | Three cycles from the timer's input to its count; the alarm fires on a match by writing; the event counter's carry into the upper 12 bits comes a cycle late | `timer1` to `timer5c`, `cnt1` to `cnt6`, `1alarm`, `todbug1`, and the suite's table of results for `latch1` to `latch9` |

## The ECS chips

vAmigaTS has more pictures for an A500 with an ECS Agnus and for an A500+, and
photographs of both. The core runs those tests too.

- **582 tests have a picture of the first.** 482 come out identical, and
  [`sim/vats-ecs.txt`](../sim/vats-ecs.txt) gives a reason for the rest.
- **109 tests have one of an A500+.** 44 are identical;
  [`sim/vats-plus.txt`](../sim/vats-plus.txt) has the others. Most of those are super high
  resolution, where the emulator picks other colours. The photographs agree with the core.
- **An independent check.** Four pictures in the A500's own list (`newclip2`, `newclip4`,
  `newclip6`, `newclip8`) were made with ECS chips. The photographs of an OCS machine agree
  with the core's A500. With an ECS Agnus the core comes within 120 of 200,000 pixels of
  those pictures.

What the photographs settled, and for `hwstop` and `single` the emulator:

| Subject | What the core does | Tests |
| --- | --- | --- |
| Bitplane fetches | DDFSTRT and DDFSTOP work a latch that the end of a line leaves alone. If both match at once while it is set, a fetch that runs ends, and otherwise one begins | `hwstop1` to `hwstop8`, `single1` to `single5`, `reenable1` |
| Bitplane DMA switched on in mid-line | The fetch begins in an even slot. If the Copper switched it on, its first slot fetches nothing, which costs plane 4 a word in high resolution | `bplen3`, `bploncop1`, `bploncpu1`, `bplon1h` to `bplon4h` |
| A line without bitplane DMA | It leaves its fixed stop behind, so the next fetch that is switched on in mid-line ends after two units. One that starts at DDFSTRT with its DMA on doesn't: a guess, but AROS needs it | `onoff1` |
| VPOSW | Any write to it makes the line a short one, whatever bit 7 says | `ntsc1`, `ntsc2`, `ntsc5` |
| Reading a register that nobody drives | An A500+ returns the last word that was on the bus | `rdram` |
| The border's edge with BRDRBLNK | Two high-resolution pixels to the left of what a Copper write of the same slot does | `brdcop` |
| Super high resolution | A sprite pixel is as wide as one of high resolution, and sprites 4 to 7 do not show. The colour is looked up for two pixels at a time | `spralign`, `diwclip1` |

There is no evidence for these:

- That sprites 4 to 7 are off in super high resolution, not merely behind the
  playfield.
- Gayle's ID below its upper four bits, and that the IDE port adds no wait states.
- The programmable beam beyond the manual's description: no test uses it.

The A600's address map, Gayle's registers and the port's layout are those that
Kickstart 2.05's and 3.1's own drivers use. The PCMCIA slot is always empty. Nothing
of the A600 has been compared with a real one.

## Where real machines disagree

When the 68000 fetches the vector number of an interrupt, one of the photographed
OCS machines waits for a free slot on the chip bus. Another OCS machine and the
ECS one read it from the ROM without waiting. The core does the latter, so it is
a few slots early compared with the first machine wherever an interrupt arrives
while the bus is busy (`dmatoggle1`, `sprdiscpu1`, `stack1`).

## Known differences

- **CIA event counter.** `todcntA1`, `todcntB1`, `todirqB1`, `todint3`, `todpulse1b`
  and `todpulse2b` print the beam position at which a program notices that the
  counter has moved. It is 2 to 18 slots away from the photographed one, in both
  directions. The cause is probably the phase between the program's loop and the
  CIA's clock, not the counter, but that is not proven.
- **TAS on chip RAM.** The core loses the write if DMA wants the slot that belongs to
  it, which is what the Hardware Reference Manual warns of. The emulator lets the
  write wait. Photographs of two other tests (`Timing/TAS`) agree with neither: the
  real machine loses the write in more places than the core.
- **Interrupts during a division.** The 68000 looks for them at its last prefetch and
  the emulator at the start of the instruction (`DIVS1`, `DIVU1`). No photograph
  either; the 68000's own [notes](https://github.com/fes-system/fes/blob/main/sources/misteross/cores/fes-common/rtl/m68000/README.md) say what its timing
  is based on.
- **Interrupts during STOP.** The 68000 looks for them every four clocks, as in
  Motorola's patent [US 4,325,121](https://patents.google.com/patent/US4325121), and
  the emulator every two. No photograph (`cpucol`, `cpucol2`, `cpucol3`).
- **Reading a register that nobody drives** gives the word that DMA has left on the bus
  in the slot before, or `$FFFF` after a slot without DMA. The emulator returns a
  constant for Denise's ID register (`deniseid`).

## Guesses

These have no evidence at all, or only the emulator's pictures.

- A display window that is still open closes at the start of the last line of the
  frame.
- The collision detector's extra pixel is on the right side of the window.
- Hold-and-modify goes on underneath a sprite.
- Step pulses less than 40 µs apart do not move a drive's head.
- When a track is written, the free places of Paula's queue ask for the slots, the
  first two before the third. The write gate opens with the first word. If memory
  is late, zeros go to the disk.

## Left out

- A line drawn with a BLTSIZE width other than 2 takes the right time, but what it
  draws is only right for a width of 2.
- What happens to the blitter's pointers when the CPU restarts a waiting Copper.
- An audio volume is a product, not the original's pulse-width modulation.
- Write precompensation and MSBSYNC: these bits of ADKCON do nothing.
- The serrations in the composite sync, and the external sync and light pen inputs.
- The A501's real-time clock, and the A600's PCMCIA cards.
- Autoconfiguration answers in the Zorro II way, but the boards' cycles are always
  the shortest: no wait states, and no bus errors for boards that collide.
- A floppy revolution is a fixed number of slots: 300 rpm PAL, 302 rpm NTSC. Real
  drives keep their speed.
