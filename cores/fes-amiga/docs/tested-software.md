# Real software on a DE25-Nano

On 26 December 2026 all ten models ran a real Kickstart on DE25-Nano boards. The eight with disks
started Workbench from floppy and from hard disk and played games from floppy, and the two CD32s
played games from disc.
[`tested.toml`](../fes/tested.toml) holds the same results for the
[Games page](https://fes-system.org/games/), one entry per title. The PAL A1200 with a 68030 followed on
27 December, with Workbench only, and is not in that file yet.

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
  disks are not covered.
- "Fails" is said of one disk image. Most of these failures were compared with another emulator.

No ROM, disk image or picture of a game is in this repository.

## The packages

Every one met timing at every corner and passed FES's sign-off.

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

Of the first ten models, only the PAL A1200 and the PAL CD32 have run with all three of the
[fixes](#faults-found) below.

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

## Faults found

The games showed three faults in the core. All are fixed, and each fix was seen to work on a board.

| Seen in | Fault | Fix |
| --- | --- | --- |
| Sensible Soccer, which failed on the A1200 | The floppy drive sent a sector with an empty header after a change of head, on every model | [PR 26](https://github.com/fes-system/fes-amiga/pull/26) |
| The menu of Super Skidmarks 2, 8 pixels too far left | Lisa showed the three largest fine scrolls one fetch early | [PR 28](https://github.com/fes-system/fes-amiga/pull/28) |
| Lotus Trilogy, which took no input | Paula held the pad's data line low after a write to `POTGO` | [PR 29](https://github.com/fes-system/fes-amiga/pull/29) |

## Not faults of the core

### Populous

The first image was bad, and the one that ran is a repaired copy. When its demo is interrupted and the mouse
then moved or clicked, it can freeze: in 3 of 11 tries on boards, and in 2 of 28 with the same image
in FS-UAE.

### RoboCod on an A1200

This is the A500 version. It rewrites the blitter's registers without waiting for the blitter, which a
faster processor does not forgive, so the A1200 shows wrong colours, a doubled logo and
brown blocks. The A500 runs it cleanly. How a real A1200 shows it is not known.
