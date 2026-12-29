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

## Results, 2026-12-29

| Fit (compile only, seed 1, worst corner) | Clock | ALMs |
| --- | --- | --- |
| ddb7b5f, 6.0 ns | 166.7 MHz | 6,164 |
| 13e1029, 5.0 ns, `BYPASS=0` | 201.4 MHz | 6,359 |
| 13e1029, 5.0 ns, `BYPASS=1` | 200.2 MHz | 6,459 |

At 170.25 MHz (`BYPASS=1`, `--lat 22 --beat 8 --l2 128 --l2lat 7`) the programs take 1.85 clocks per instruction and
run 14 times as fast as on the 28 MHz 68030, as a geometric mean. The memory behind the trial is a model.
