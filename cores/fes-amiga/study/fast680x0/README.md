# Trial pipeline for a fast 680x0 on the DE25

A design study, not a core: nothing in the Amiga uses it. It exists to measure what clock and how many clocks per
instruction a 68040-compatible processor of our own can reach on the DE25-Nano. It runs compiled user code, and has no
exceptions, supervisor state, MMU or FPU. No source of another processor was opened for it.

| File | Contents |
| --- | --- |
| `trial_*.sv` | The pipeline: fetch with branch prediction, decode, ten stages, two 16 KiB caches |
| `bench/` | Nine integer programs. `b.bin` is `bench.c` built with gcc 13.3, `-O2 -m68020-60 -mno-bitfield` |
| `build.sh`, `tb.cpp` | The simulation, with a model of the memory: `bash build.sh && obj/Vtrial_core bench/b.bin --lat 30 --beat 2` |
| `lock.py` | Compares the registers after every instruction with Unicorn (QEMU's 68040): `--trace t.bin`, then `lock.py bench/b.bin t.bin 9999999` |
| `s030/` | The same programs on today's 68030 card with its SDRAM controller and FES's model of the chip |
| `fit.sh` | A compile-only fit with virtual pins, for the Quartus queue |
