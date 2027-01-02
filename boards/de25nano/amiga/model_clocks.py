# SPDX-License-Identifier: GPL-3.0-or-later
"""The DE25 Amiga's clocks for both television standards, and the pins reviewed with them.

A PAL Amiga runs on 28.375160 MHz and an NTSC one on 28.636364 MHz. One PLL on CLOCK1_50 makes either: its IP
asks for the NTSC machine's clocks, the faster ones, and amiga_standard.sv retunes it. Its output 0 is the
machine clock, which also leaves inverted as DRAM_CLK, and its output 1 is the audio master clock.

For each machine:
- pal and ntsc: the dividers m, n, c0 and c1 that make the two clocks, 50 MHz * m / n / c0 and / c1, and those of
  further clocks. fes_de25_amiga_standard.sv has them too, as the core writes them to the PLL. The IP asks
  for the frequencies, not for the dividers.
- pll_ip and pll_ip_sha256: the machine's PLL IP (amiga/<pll_ip>), which is another of FES's PLL IPs with the
  frequencies changed and with the reconfiguration bus. scanout/audio_reference.py reviews the audio master
  against this digest.
- pll_outputs: what the board's top wires to the PLL beside the audio (machine/board.py).
- parent_sha256: the reviewed digest of the Qsys peripheral-subsystem parent that the machine's clock
  generates. It is known once Quartus has generated that parent, so it is None until then.

amiga/build.py and scanout/audio_reference.py both read this file. It holds data alone, so either can
load it by path.
"""

REFERENCE_HZ = 50_000_000

# The bus that retunes the PLL, on the host's 100 MHz.
BUS = (".core_avl_clk(system_clk_100_internal), .core_avl_address(capture_pll_avl_address),"
       " .core_avl_read(capture_pll_avl_read), .core_avl_readdata(capture_pll_avl_readdata),"
       " .core_avl_write(capture_pll_avl_write), .core_avl_writedata(capture_pll_avl_writedata),")

A500 = {
    # 28.375000 MHz, 5.6 ppm slow, and 12.283550 MHz, 362 ppm below 256 * 48 kHz. The VCO is at 2,837.5 MHz.
    "pal": {"m": 227, "n": 4, "c0": 100, "c1": 231},
    # 28.636364 MHz, exact, and 12.292683 MHz, 381 ppm above 256 * 48 kHz; 2,520 MHz.
    "ntsc": {"m": 252, "n": 5, "c0": 88, "c1": 205},
    "pll_ip": "machine_pll_a500.ip",
    "pll_ip_sha256": "7d3d30e8d32065099d0035455e390107e2d81a8748ee3c5fec82a8983b5d182c",
    "pll_outputs": BUS, "parent_sha256": None,
}
# An A1200 needs a third clock for its SDRAM, at exactly three times the machine clock
# (a1200_sdram.sv), and one PLL cannot make that as close to an Amiga's as the two above.
# c2 is its divider. The IP is ramtest_managed/machine_pll_sweep100.ip with other frequencies.
A1200 = {
    # 28.373016 MHz, 76 ppm slow, 85.119048 MHz, and 12.285223 MHz, 226 ppm below 256 * 48 kHz; 3,575 MHz.
    "pal": {"m": 143, "n": 2, "c0": 126, "c1": 291, "c2": 42},
    # 28.645833 MHz, 331 ppm fast, 85.937500 MHz, and 12.276786 MHz, 913 ppm below; 2,750 MHz. An exact machine
    # clock would put the audio master 1,243 ppm off, and HDMI allows 1,000.
    "ntsc": {"m": 55, "n": 1, "c0": 96, "c1": 224, "c2": 32},
    "pll_ip": "machine_pll_a1200.ip",
    "pll_ip_sha256": "8a1c1d2b70004e6217241adda3dc9879d3e4930d32e79660e9054a472e01f778",
    "pll_outputs": ".outclk_2(machine_sdram_mem_clk), " + BUS, "parent_sha256": None,
}


def with_processor(pal, ntsc, pll_ip, pll_ip_sha256):
    """An A1200's clocks and a fourth, c3, for a processor card."""
    return {**A1200, "pal": {**A1200["pal"], "c3": pal}, "ntsc": {**A1200["ntsc"], "c3": ntsc},
            "pll_ip": pll_ip, "pll_ip_sha256": pll_ip_sha256,
            "pll_outputs": ".outclk_2(machine_sdram_mem_clk), .outclk_3(machine_sdram_cpu_clk), " + BUS}


# Twice the machine clock for the 68030, 56.746032 and 57.291667 MHz: it runs at 28.4 and 28.6 MHz.
CARD = with_processor(63, 48, "machine_pll_a1230.ip", "27db712456d54a5966689c10e8f4edbba913a989138eaf66fed1428e897cca6b")
# Six times for the fast 680x0, 170.238095 and 171.875000 MHz.
FAST = with_processor(21, 16, "machine_pll_a4000fast.ip", "4fd230d51e176ae7774aa76b2b9937b0c420a18bf0ab9a1248c773826ae77fc9")

MODEL_CLOCKS = {"a500": A500, "a500plus": A500, "a600": A500, "a1200": A1200, "a1230": CARD, "a1230fpu": CARD,
                "cd32": A1200, "a4000": CARD, "a4000fast": FAST, "amiganext": FAST}
