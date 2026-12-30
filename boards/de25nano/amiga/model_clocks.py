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
# An A1200 needs a third clock for its SDRAM, at exactly three times the machine clock
# (a1200_sdram.sv), and one PLL cannot make that as close to an Amiga's as the two above.
# c2 is its divider; the VCO is at 3,575 MHz for PAL and 2,750 MHz for NTSC. The IP is
# ramtest_managed/machine_pll_sdram100c3.ip with other frequencies and no phase shift.
MODEL_CLOCKS.update({
    # 28.373016 MHz, 76 ppm slow, 85.119048 MHz, and 12.285223 MHz, 226 ppm below 256 * 48 kHz.
    "a1200-pal": {"m": 143, "n": 2, "c0": 126, "c1": 291, "c2": 42, "pll_ip": "machine_pll_a1200_pal.ip",
                  "pll_ip_sha256": "63c03b26115a9ad858769c503caad8e455b72b89e38ea44b7705740107153fdf",
                  "pll_outputs": ".outclk_2(machine_sdram_mem_clk),", "parent_sha256": None},
    # 28.645833 MHz, 331 ppm fast, 85.937500 MHz, and 12.276786 MHz, 913 ppm below. An exact machine
    # clock would put the audio master 1,243 ppm off, and HDMI allows 1,000.
    "a1200-ntsc": {"m": 55, "n": 1, "c0": 96, "c1": 224, "c2": 32, "pll_ip": "machine_pll_a1200_ntsc.ip",
                   "pll_ip_sha256": "6ac18dd022f76c6995ca027335e4cd19f01b4958459794862b36b2b0e8bb4d8a",
                   "pll_outputs": ".outclk_2(machine_sdram_mem_clk),", "parent_sha256": None},
})
# The A1200 with the 68030 card needs a fourth, twice the machine clock, for that processor. The rest is
# the A1200's. c3 is its divider. The IP is the A1200's with a fourth output, as the CD-i's PLL has.
MODEL_CLOCKS.update({
    # 56.746032 MHz: the 68030 runs at 28.4 MHz.
    "a1230-pal": {**MODEL_CLOCKS["a1200-pal"], "c3": 63, "pll_ip": "machine_pll_a1230_pal.ip",
                  "pll_ip_sha256": "4baa839d4c7da3cbf5da3d60918b9004edb517d8e3864f2602c424c9b516682d",
                  "pll_outputs": ".outclk_2(machine_sdram_mem_clk), .outclk_3(machine_sdram_cpu_clk),"},
    # 57.291667 MHz: 28.6 MHz.
    "a1230-ntsc": {**MODEL_CLOCKS["a1200-ntsc"], "c3": 48, "pll_ip": "machine_pll_a1230_ntsc.ip",
                   "pll_ip_sha256": "6a891344632c148be8edf2099f11655ce71ebe02757e71d8ed7a500ad4876f19",
                   "pll_outputs": ".outclk_2(machine_sdram_mem_clk), .outclk_3(machine_sdram_cpu_clk),"},
})
# With an FPU beside the 68030 the clocks stay the same.
MODEL_CLOCKS.update({"a1230fpu-" + tv: dict(MODEL_CLOCKS["a1230-" + tv]) for tv in ("pal", "ntsc")})
# A CD32 is an A1200 with a CD drive.
MODEL_CLOCKS.update({"cd32-" + tv: dict(MODEL_CLOCKS["a1200-" + tv]) for tv in ("pal", "ntsc")})
# An A4000 has the A1200's clocks with the 68030 card.
MODEL_CLOCKS.update({"a4000-" + tv: dict(MODEL_CLOCKS["a1230-" + tv]) for tv in ("pal", "ntsc")})
# With the fast 680x0 its fourth clock is six times the machine clock instead of twice.
MODEL_CLOCKS.update({
    # 170.238095 MHz: six times 28.373016.
    "a4000fast-pal": {**MODEL_CLOCKS["a1230-pal"], "c3": 21, "pll_ip": "machine_pll_a4000fast_pal.ip",
                     "pll_ip_sha256": "5fdded335007d2bddc8445e724633c1bfb432865ec469a5f453a15aafc546d29"},
    # 171.875000 MHz.
    "a4000fast-ntsc": {**MODEL_CLOCKS["a1230-ntsc"], "c3": 16, "pll_ip": "machine_pll_a4000fast_ntsc.ip",
                      "pll_ip_sha256": "8ddbe48c9978e77be22cdfc10d150c24cf9f312a6ad1ce4c38e265faeef1497d"},
})
# The AmigaNext starts as that machine with a second ROM, in PAL only.
MODEL_CLOCKS["amiganext-pal"] = dict(MODEL_CLOCKS["a4000fast-pal"])
