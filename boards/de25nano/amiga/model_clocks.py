# SPDX-License-Identifier: GPL-3.0-or-later
"""The DE25 Amiga's clocks, one set for each television standard, and the pins reviewed with them.

A PAL Amiga runs on 28.375160 MHz and an NTSC one on 28.636364 MHz, so each standard is a model with a
bitstream and a PLL of its own. The PLL sits on CLOCK1_50. Its output 0 is the machine clock, which
also leaves inverted as DRAM_CLK, and its output 1 is the audio master clock.

For each model:
- m, n, c0, c1: the dividers that make the two clocks, 50 MHz * m / n / c0 and / c1. The VCO is at
  2,837.5 MHz for PAL and 2,520 MHz for NTSC. The IP asks for the frequencies, not for the dividers.
- pll_ip and pll_ip_sha256: the model's PLL IP (amiga/<pll_ip>), which is machine/machine_pll.ip with
  the two frequencies changed. scanout/audio_reference.py reviews the audio master against this digest.
- parent_sha256: the reviewed digest of the Qsys peripheral-subsystem parent that the model's clock
  generates. It is known once Quartus has generated that parent, so it is None until then.

amiga/build.py and scanout/audio_reference.py both read this file. It holds data alone, so either can
load it by path.
"""

REFERENCE_HZ = 50_000_000

MODEL_CLOCKS = {
    # 28.375000 MHz, 5.6 ppm slow, and 12.283550 MHz, 362 ppm below 256 * 48 kHz.
    "a500-pal": {"m": 227, "n": 4, "c0": 100, "c1": 231, "pll_ip": "machine_pll_pal.ip",
                 "pll_ip_sha256": "c9ec485124d0703e8b9c8d3ac57f63357b6d75608f135883b72b0bdc0054918f",
                 "parent_sha256": None},
    # 28.636364 MHz, exact, and 12.292683 MHz, 381 ppm above 256 * 48 kHz.
    "a500-ntsc": {"m": 252, "n": 5, "c0": 88, "c1": 205, "pll_ip": "machine_pll_ntsc.ip",
                  "pll_ip_sha256": "3c802461b6fe9d1dfc319b17692375470598f0a16bd5d64acaf1a664614c5d1c",
                  "parent_sha256": None},
}
# An A500+ and an A600 have the clocks of an A500, and the same PLL.
MODEL_CLOCKS.update({"%s-%s" % (machine, tv): dict(MODEL_CLOCKS["a500-" + tv])
                     for machine in ("a500plus", "a600") for tv in ("pal", "ntsc")})
