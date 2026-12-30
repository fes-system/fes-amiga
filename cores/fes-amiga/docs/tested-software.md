# Real software on a DE25-Nano

On 26 December 2026 all ten models ran a real Kickstart on DE25-Nano boards. The eight with disks
started Workbench from floppy and from hard disk and played games from floppy, and the two CD32s
played games from disc.
[`tested.toml`](../fes/tested.toml) holds the same results for the
[Games page](https://fes-system.org/games/), one entry per title. A [second round](#second-round) on 27 and
28 December ran the A1200 with a 68030, with and without its FPU, and repeated eight of the first ten
models with later builds. The [Amiga 4000](#the-amiga-4000) followed on 29 December,
first with a 68030, then with [FES's fast 680x0](#the-amiga-4000-with-fess-fast-680x0), and the
[AmigaNext](#the-amiganext) on 30 December.

## How it was tested

FES's host launched each title with its ROM and disks or disc, and a script pressed the pad, moved
the mouse, typed and changed disks through the host's input route. The pictures came from the
host's network stream and each one was looked at. "Played" means that the game was
controlled for the time given, and answered.

What this does not show:

- Nobody played a game through. The longest stretch is a minute.
- Nobody listened. "Sound" is the highest sample in the recording, out of 32,767. It says that the
  game was not silent, and nothing more.
- Nothing was looked at on a screen at the HDMI connector.
- The floppy games are ADF images, which cannot hold a copy-protected track. Original protected
  disks, which the drives play from IPF files, have not run on a board yet.
- "Fails" is said of one disk image. Most of these failures were compared with another emulator.

No ROM, disk image or picture of a game is in this repository.

## The packages

Every one met timing at every corner and passed FES's sign-off. Those of the second round are listed there.

| Key | Core | Commit | Package |
| --- | --- | --- | --- |
| P1 | `fes.amiga` | 740062b | `39215c3b76de00cf` |
| P2 | `fes.amiga` | e1331a5 | `14200cfa9a2691a2` |
| N1 | `fes.amiga-ntsc` | 740062b | `fe6d06dc0d6ca1c6` |
| Q1 | `fes.amiga-500plus` | 740062b | `cf68072be9bca5ab` |
| Q2 | `fes.amiga-500plus-ntsc` | 740062b | `4d06878fd5fd6c93` |
| S1 | `fes.amiga-600` | 740062b | `7e663392a11f617e` |
| S2 | `fes.amiga-600-ntsc` | e1331a5 | `d999ed1e43824a9f` |
| A0 | `fes.amiga-1200` | eddb1c3, the RTL of 740062b | `32d36c4a615c2801` |
| A1 | `fes.amiga-1200` | 51cfe14 | `6672afa9e0fb7728` |
| A2 | `fes.amiga-1200-ntsc` | e1331a5 | `2e07156f42b6cbf5` |
| D1 | `fes.amiga-1200-030` | 989dc92 | `8490c0778372d2f7` |
| C0 | `fes.amiga-cd32` | eddb1c3, the RTL of 740062b | `0b91d6b07193b08c` |
| CS | `fes.amiga-cd32` | 47884cd, the branch of PR 21 | `95f1a37db04c1dae` |
| C1 | `fes.amiga-cd32` | 51cfe14 | `c077b395c66462a7` |
| C2 | `fes.amiga-cd32-ntsc` | 740062b | `55c437f086abc031` |

In this round only the PAL A1200 and the PAL CD32 ran with all three of the [fixes](#faults-found)
below. The second round ran the other eight with them.

## Kickstart and Workbench

| Model | Floppy | Hard disk | Package |
| --- | --- | --- | --- |
| A500 PAL | Kickstart 1.2; Workbench 1.3.3 | Workbench 1.3 | P1 |
| A500 NTSC | Kickstart 1.2; Workbench 1.3 | Workbench 1.3 | N1 |
| A500+ PAL | Workbench 2.0 and 3.1 | Workbench 2.0 | Q1 |
| A500+ NTSC | Workbench 2.0 and 3.1 | Workbench 2.0 | Q2 |
| A600 PAL | Workbench 2.0 and 3.1 | Workbench 2.0 | S1 |
| A600 NTSC | Workbench 2.0 and 3.1 | Workbench 2.0 | S2 |
| A1200 PAL | Workbench 3.1, on Kickstart 3.0 (A0) and 3.1 (A1) | Workbench 3.1 | A0 |
| A1200 NTSC | Workbench 3.1, on Kickstart 3.0 and 3.1 | Workbench 3.1 | A2 |
| A1200 PAL with a 68030 | | Workbench 3.1, for a minute without input | D1 |
| CD32 PAL | The start screen that asks for a disc | | C0 |
| CD32 NTSC | The start screen that asks for a disc | | C2 |

Kickstart 1.2 was taken to the hand that asks for a disk. On the PAL A500 and A500+, the NTSC A600
and both A1200s the mouse also opened a window.

## Games on floppy

| Game | Model | Result | Sound | Package |
| --- | --- | --- | --- | --- |
| Alien Breed | A500 PAL | Played 25 s with the pad, after a disk change | 5,375 | P2 |
| The Chaos Engine | A500 PAL | Played 15 s with the pad | 16,209 | P1 |
| | A600 PAL | Played 20 s with the pad | 12,553 | S1 |
| | A1200 PAL | Played 25 s with the pad | 14,253 | A1 |
| | A1200 NTSC | Played 25 s with the pad | 12,251 | A2 |
| Defender of the Crown | A500 NTSC | A tournament with a joust, about 60 s with the mouse | 26,860 | N1 |
| | A500 PAL | Menus and map with the mouse | 1, on the map | P1 |
| Gloom Deluxe | A1200 PAL | Played 25 s with the pad | 8,911 | A1 |
| | A1200 NTSC | Played 25 s with the pad. The bottom of the menu is cut off | 12,838 | A2 |
| IK+ | A500 PAL | Played 15 s with the pad | 31,738 | P1 |
| | A500 NTSC | Fails. This copy needs PAL | | N1 |
| Lemmings | A500 PAL | Played 42 s with the mouse | 13,824 | P1 |
| | A500+ PAL | Played 45 s with the mouse | 13,824 | Q1 |
| Lotus Turbo Challenge II | A500 PAL | Played 30 s with the pad | 17,183 | P1 |
| | A500+ PAL | Played 30 s with the pad | 22,969 | Q1 |
| | A500+ NTSC | Played 30 s with the pad | 16,468 | Q2 |
| Populous | A500 PAL | Played 40 s with the mouse. [It can freeze](#populous) | 13,501 | P2 |
| Rainbow Islands | A500 PAL | Played 15 to 20 s with the pad | 8,530 | P1 |
| RoboCod | A500 PAL | Played 20 to 25 s with the pad | 11,217 | P1 |
| | A1200 PAL | First level with [wrong colours](#robocod-on-an-a1200) | 13,143 | A0 |
| Sensible Soccer 1.1 | A500 PAL | Played 25 s with the pad | 20,742 | P2 |
| | A500+ PAL | Played 20 s with the pad | 16,092 | Q1 |
| | A1200 PAL | Played 20 s with the pad | 20,283 | A1 |
| | A500 NTSC | Loads, with broken players. This copy needs PAL | 17,996 | N1 |
| Shadow of the Beast | A500 PAL | Played 15 s with the pad | 10,944 | P1 |
| Speedball 2 | A500 PAL | Played 15 s with the pad | 15,768 | P1 |
| | A600 PAL | Played 25 to 30 s with the pad | 19,606 | S1 |
| Stunt Car Racer | A500 NTSC | Played 30 s with the pad | 12,820 | N1 |
| | A500 PAL | A race for 25 s; the control used was not noted | 16,459 | P1 |
| Worms: The Director's Cut | A1200 PAL | Training for 35 s with the keyboard | 9,397 | A1 |
| | A500 PAL, A600 PAL | Fails. It needs an A1200 | | P1, S1 |
| Zool | A500 PAL | Played 25 s with the pad, after a disk change | 7,424 | P2 |
| | A600 NTSC | Played 20 s with the pad. The bottom of the PAL picture is cut off | 21,340 | S2 |
| | A500+ PAL | Only to "Get ready" of area 1.1 | | Q1 |

Some copies unpack behind a black picture. Sensible Soccer takes 75 to 90 seconds, and Zool about two
minutes after its second disk.

Alien Breed's copy does not run on the NTSC A500 either; it needs PAL. One image of The New Zealand
Story stops with a Guru on the PAL A500. It is a bad image, so it says nothing about the game.

## Games on CD

| Game | Model | Result | Sound | Package |
| --- | --- | --- | --- | --- |
| The Chaos Engine | PAL | Played 25 to 30 s with the pad | 14,407 | C1 |
| | NTSC | Played 25 s with the pad | 12,072 | C2 |
| Diggers | PAL | Starts. It was not played | | CS |
| Guardian, the demo on the disc of Super Skidmarks 2 | PAL | Played to 1,200 points with the pad. The high score was still there after another game had run | 7,936 | CS |
| Lemmings | PAL | Level 1 with the mouse, with CD music | 9,288 | C0 |
| Lotus Trilogy | PAL | Lotus Esprit Turbo Challenge for 33 s with the pad. The other two were not tried | 24,433 | C1 |
| More! Lemmings | PAL | Level 1, 35 s with the mouse | 18,701 | C1 |
| | NTSC | Level 1 with the mouse | 18,444 | C2 |
| Oscar | PAL | Played 15 to 20 s with the pad. The image has no music tracks | | C0 |
| Soccer Kid | PAL | Played 20 to 25 s with the pad | 11,009 | C1 |
| Super Skidmarks 2 | PAL | Played 22 s with the pad. It calls itself Skidmarks V2.2 | 3,047 | C1 |

## Second round

On 27 and 28 December 2026, tested the same way.

| Key | Core | Commit | Package |
| --- | --- | --- | --- |
| F1 | `fes.amiga-1200-030-fpu` | e80c6e8, the RTL of 13cc9a5 | `0b46b411fdebfd5c` |
| F2 | `fes.amiga-1200-030-fpu-ntsc` | e80c6e8, the RTL of 13cc9a5 | `fa0f8875b015617e` |
| D1 | `fes.amiga-1200-030` | 989dc92 | `8490c0778372d2f7` |
| D2 | `fes.amiga-1200-030-ntsc` | 989dc92 | `6f2dfb539c449d0f` |
| P3 | `fes.amiga` | 13cc9a5 | `9684589330100bb7` |
| N3 | `fes.amiga-ntsc` | 13cc9a5 | `84530ad5451c751f` |
| Q3 | `fes.amiga-500plus` | 13cc9a5 | `e931e48b49420d6d` |
| Q4 | `fes.amiga-500plus-ntsc` | 13cc9a5 | `cbf8242d0b1a431b` |
| S3 | `fes.amiga-600` | 13cc9a5 | `cca98f289bf652c5` |
| S4 | `fes.amiga-600-ntsc` | 13cc9a5 | `13f8c88b8df966cb` |
| A3 | `fes.amiga-1200-ntsc` | 13cc9a5 | `19feb45b87372ffd` |
| C3 | `fes.amiga-cd32-ntsc` | 13cc9a5 | `7ddfb554caf8474b` |

### The A1200 with a 68030

Every game was played for 20 to 35 seconds on both PAL versions. The figures are sound peaks.

| Software | Medium | With FPU (F1) | Without (D1) |
| --- | --- | --- | --- |
| Workbench 3.1 | Floppy, the mouse opened a window | Runs | Runs |
| Workbench 3.1 | Hard disk | Runs | Runs |
| The Chaos Engine | Floppy, pad | 15,422 | 14,401 |
| Gloom Deluxe | Floppy, pad | 16,223 | 13,787 |
| Lemmings | Hard disk with WHDLoad, with and without its MMU option, mouse | 13,824 | 13,824 |
| Sensible Soccer 1.1 | Floppy, pad | 20,133 | 18,467 |
| TFX | Hard disk with WHDLoad, pad | 11,008 | 11,008 |
| Worms: The Director's Cut | Floppy, keyboard | 9,723 | 9,210 |

In NTSC, both versions started Workbench 3.1 from hard disk and played The Chaos Engine from floppy, with
peaks of 11,354 with the FPU (F2) and 12,466 without (D2).

These report or use the FPU:

| Program | Result |
| --- | --- |
| Workbench's `CPU` command | Reports a 68030 and a 68882 |
| SysInfo 4.4 | 68030 at 27.90 MHz, 68882, 6.11 MIPS, 2.27 MFlops. 29.00 MHz and 2.29 MFlops in NTSC |
| AIBB 6.5 | Seven tests finish with FPU code. Savage takes 0.93 s, and 96.8 s with software arithmetic |
| Little Nell, a demo by The Black Lotus that needs an FPU | Two minutes watched, pictures clean, sound 6,731 |
| Magia, a demo by The Black Lotus that needs an FPU | Two and a half minutes watched, pictures clean, sound 31,141 |

A third demo, GBG by The Black Lotus and Up Rough, takes two and a half to three minutes to start and
then also shows clean pictures (sound 26,494). The demos were written for a 68060 and run slowly. TFX has a version of its program for an FPU; which
one WHDLoad started was not checked.

### The other models

Every title is a floppy except on the CD32.

| Model | Workbench | Games, with sound peaks | Package |
| --- | --- | --- | --- |
| A500 PAL | 1.3, floppy and hard disk | Alien Breed (5,375), The Chaos Engine (13,091), Lotus Turbo Challenge II (16,122), Sensible Soccer (20,044), Zool (7,424) | P3 |
| A500 NTSC | 1.3, floppy and hard disk | Defender of the Crown, a tournament to its result (29,137), Stunt Car Racer (10,529) | N3 |
| A500+ PAL | 2.0, floppy and hard disk; 3.1, floppy | Lemmings, level 1 finished (13,824), Sensible Soccer (8,011), Zool for 10 s (7,424) | Q3 |
| A500+ NTSC | 2.0, floppy and hard disk; 3.1, floppy | Lotus Turbo Challenge II (16,173) | Q4 |
| A600 PAL | 2.0, floppy and hard disk; 3.1, floppy | The Chaos Engine (11,161), Speedball 2 (15,407) | S3 |
| A600 NTSC | 2.0, floppy and hard disk; 3.1, floppy | Zool (7,424) | S4 |
| A1200 NTSC | 3.1, floppy and hard disk | The Chaos Engine (10,869), Gloom Deluxe for 10 s (22,734) | A3 |
| CD32 NTSC | Start screen | The Chaos Engine (15,842), Lotus Trilogy (30,057), More! Lemmings (17,748). The Guardian demo's high score was still there after a relaunch | C3 |

### The end of a hard disk

On the A600 and the A1200, the last sectors of some images could not be read, such as the last 32 of a
64 MiB one. Kickstart's driver addresses whole cylinders, and FES described the disk with cylinders
that left a rest. [fes PR 1490](https://github.com/fes-system/fes/pull/1490) picks a geometry without one;
set by hand, it read and wrote such an image to its end. An image of a whole number of 516,096 bytes is
not affected.

## The Amiga 4000

On 29 December 2026, tested the same way. Both packages passed the diagnostic, whose Fat Gary test was
corrected after a first run on a board ([PR 43](https://github.com/fes-system/fes-amiga/pull/43)).

| Key | Core | Commit | Package |
| --- | --- | --- | --- |
| B1 | `fes.amiga-4000` | c388d6d, the branch of PR 41 | `91b14d7d389bf99d` |
| B2 | `fes.amiga-4000-ntsc` | c388d6d, the branch of PR 41 | `e2cff8b99fefcd9a` |

| Software | Medium | PAL (B1) | NTSC (B2) |
| --- | --- | --- | --- |
| Workbench 3.1 on Kickstart 3.1 | Hard disk | The mouse opened a window. In a Shell, `CPU` reports a 68030 and a 68882 | The mouse opened a window |
| | Floppy | The mouse opened a window | |
| Workbench 3.1 on Kickstart 3.0 | Hard disk | Reaches the desktop, the pointer moves | |
| SysInfo 4.4 | Not noted | 68030 at 27.90 MHz, 68882, 6.39 MIPS, 2.27 MFlops | |
| The Chaos Engine | Floppy | Played 22 s with the pad, sound 14,419 | Played 22 s with the pad, sound 14,022 |
| Gloom Deluxe | Floppy | Played 26 s with the pad, sound 16,214 | |
| Lemmings | Hard disk with WHDLoad | Played 22 s with the mouse, sound 13,820 | |
| Worms | Floppy | Played 25 s with the keyboard, sound 9,202 | |

## The Amiga 4000 with FES's fast 680x0

On 29 and 30 December 2026, tested the same way. F5 and F6 are the first packages with the FPU. The games on
floppy ran on F1 and F2 and were not repeated.

| Key | Core | Commit | Package |
| --- | --- | --- | --- |
| F1 | `fes.amiga-4000-fast` | 4ff9cd9 | `47f5a53752f06a09` |
| F2 | `fes.amiga-4000-fast-ntsc` | 4ff9cd9 | `a9d8dca45958af86` |
| F3 | `fes.amiga-4000-fast` | 2a14d61 | `60467501fc4c5d28` |
| F4 | `fes.amiga-4000-fast-ntsc` | 2a14d61 | `acf03f320bbdf530` |
| F5 | `fes.amiga-4000-fast` | 42727c1, with the FPU | `3424e9df80a1fa16` |
| F6 | `fes.amiga-4000-fast-ntsc` | 42727c1, with the FPU | `5f2f1cadba0c50d7` |

The disks for Workbench, SysInfo, AIBB, the demos and Lemmings had Commodore's `68040.library`, which turns on the MMU and the copyback cache.

| Software | Medium | PAL | NTSC |
| --- | --- | --- | --- |
| Workbench 3.1 on Kickstart 3.1 | Hard disk | Desktop after a cold start and a warm reset; `CPU` reports a 68040 with copyback (F3), and its FPU (F5) | The same (F4, F6) |
| SysInfo | Hard disk | 160,631 Dhrystones, 167.67 MIPS, 8.80 times its A4000/040; without the library 112,311 and 117.23 (F1, and the build before it). With the FPU also 29.52 MFLOPS (F5) | |
| The Chaos Engine | Floppy | Played for at least 7 s with the joystick, sound 14,893 (F1) | Played about 24 s, sound 12,928 (F2) |
| Gloom Deluxe | Floppy, a copy without an added intro | Played about 66 s with the joystick, sound 13,780 (F1) | |
| AIBB 6.5 | Hard disk | Its seven FPU tests finish with FPU code (F5): Flops 11.39 MFLOPS, Savage 0.88 s, TranTest 1.12 s, FTrace 0.81 s, CplxTest 0.18 s, BeachBall 1.03 s, FMatrix 0.14 s | |
| Little Nell, a demo by The Black Lotus that needs an FPU | Hard disk | Two minutes watched, pictures clean, sound 8,349 (F5) | |
| Magia, a demo by The Black Lotus that needs an FPU | Hard disk | Two minutes watched, pictures clean, sound 32,744 (F5) | The same, sound 31,630 (F6) |
| Lemmings | Hard disk with WHDLoad | Finished level 1 with the mouse, sound 13,819 (F3); played level 1 (F5) | |

A 68040 has no sine or logarithm in hardware; `68040.library` calculates them. That is why Savage, which does little else,
is hardly faster than on the 28 MHz A1200 with a 68882 (0.93 s). AIBB and SysInfo show wrong clock rates for this processor.

The disk of Gloom Deluxe starts with an intro, `DLM`, that somebody added. It stops with error 80000008 before the game.
The cause is not known. Older builds failed in ways that the simulation had not shown: Workbench crashed from
hard disk with the caches on, and WHDLoad's Lemmings when a level began. Both are fixed in F3 and F4.

## The AmigaNext

On 30 December 2026: `fes.amiga-next` from 2a41bce, package `1cd7c76682389928`, PAL. A build without the FPU ran the same before it. The ROMs and the hard disk came from
AROS's nightly build of 29 December, as [`make_disk.sh`](../aros/make_disk.sh) makes them.

| Software | Medium | Result |
| --- | --- | --- |
| AROS | Hard disk | Desktop within 20 s. The mouse opened the disk's window, the keyboard a shell, where `version` says Kickstart 51.51 and `avail` shows 2 MB of chip and 64 MB of fast RAM |

## Faults found

The software showed four faults in the core. All are fixed, and each fix was seen to work on a board.

| Seen in | Fault | Fix |
| --- | --- | --- |
| Sensible Soccer, which failed on the A1200 | The floppy drive sent a sector with an empty header after a change of head, on every model | [PR 26](https://github.com/fes-system/fes-amiga/pull/26) |
| The menu of Super Skidmarks 2, 8 pixels too far left | Lisa showed the three largest fine scrolls one fetch early | [PR 28](https://github.com/fes-system/fes-amiga/pull/28) |
| Lotus Trilogy, which took no input | Paula held the pad's data line low after a write to `POTGO` | [PR 29](https://github.com/fes-system/fes-amiga/pull/29) |
| The desktop of AROS, 128 pixels too far left | After lines whose `DDFSTRT` and `DDFSTOP` are 0, Agnus ended the picture's first line after two fetches | [PR 48](https://github.com/fes-system/fes-amiga/pull/48) |

## Not faults of the core

### Super Skidmarks 2 on an NTSC CD32

It needs a PAL CD32. In NTSC the picture behind the cars is garbled in every race, in the packages of both
rounds (C2 and C3), while the menus and the cars are clean. FS-UAE as an NTSC CD32 garbles it in the same way,
and is clean as a PAL one.

### Populous

The first image was bad, and the one that ran is a repaired copy. When its demo is interrupted and the mouse
then moved or clicked, it can freeze: in 3 of 11 tries on boards, and in 2 of 28 with the same image
in FS-UAE.

### RoboCod on an A1200

This is the A500 version. It rewrites the blitter's registers without waiting for the blitter, which a
faster processor does not forgive, so the A1200 shows wrong colours, a doubled logo and
brown blocks. The A500 runs it cleanly. How a real A1200 shows it is not known.
