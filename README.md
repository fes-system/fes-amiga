# fes-amiga

A from-scratch Amiga core for [FES](https://github.com/fes-system/fes). It is
not a fork or a port of an existing core.

It is a cycle-accurate [Amiga 500](cores/fes-amiga/README.md) with the original
chip set, PAL and NTSC, and fes's
[shared 68000](https://github.com/fes-system/fes/blob/main/sources/misteross/cores/fes-common/rtl/m68000/README.md).
The A500+, the A600, the [Amiga 1200](cores/fes-amiga/docs/a1200.md) and the [CD32](cores/fes-amiga/docs/cd32.md)
are built from the same parts.
[How accurate it is](cores/fes-amiga/docs/accuracy.md) has a page of its own. The
[DE25-Nano layer](boards/de25nano/amiga/README.md) puts it on the first board.

The A1200 has passed a kit test on the DE25-Nano. The README of each machine says what
has only run in simulation.

| Directory | Contents |
| --- | --- |
| `cores/fes-amiga/rtl` | The machine |
| `cores/fes-amiga/sim` | Its tests |
| `cores/fes-amiga/diagnostic` | An open ROM that tests the machine from inside |
| `boards/de25nano` | The DE25-Nano layer and its package producer |
| `tests` | Tests of the build files |
| `fes` | What fes needs to build and test this family |

This is a native core family repository. Its layout, its `fes/core.toml`
contract and how fes builds it are described in
[native core family repositories](https://github.com/fes-system/fes/blob/main/docs/native-core-repos.md).

Kickstart and Workbench images are not part of this repository and must not be
committed to it.

## Licence

GPL-3.0-or-later, the same as fes. See [LICENSE](LICENSE).
