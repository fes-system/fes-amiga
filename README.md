# fes-amiga

A from-scratch Amiga core for [FES](https://github.com/fes-system/fes). It is
not a fork or a port of an existing core.

So far there is a cycle-accurate [68000](cores/fes-amiga/rtl/cpu68000/README.md).
It has only run in simulation.

This is a native core family repository. Its layout, its `fes/core.toml`
contract and how fes builds it are described in
[native core family repositories](https://github.com/fes-system/fes/blob/main/docs/native-core-repos.md).

Kickstart and Workbench images are not part of this repository and must not be
committed to it.

## Licence

GPL-3.0-or-later, the same as fes. See [LICENSE](LICENSE).
