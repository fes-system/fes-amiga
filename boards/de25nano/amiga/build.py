#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Integrate the standard Amiga 500 into the managed DE25 GHRD (see ../machine/board.py)."""

QUARTUS_NEEDS_VENDOR = "de25"
from fractions import Fraction
from pathlib import Path
import importlib.util
import sys

HERE = Path(__file__).resolve().parent
BOARD = "sources/misteross/boards/de25nano/"
LOCAL = BOARD + "amiga/"
CORE = "sources/misteross/cores/fes-amiga/rtl/"
CPU = "sources/misteross/cores/fes-common/rtl/"
NAME = "Amiga"
DIRECTORY = "amiga"
CORE_ID = "fes.amiga"
COMPONENT = "fes_de25_amiga_standard"
SDC = LOCAL + "amiga-clocks.sdc"
# Each is a PAL and an NTSC machine in one bitstream: the core retunes its PLL (model_clocks.py).
MODELS = {"a500": None, "a500plus": "FES_AMIGA_500PLUS", "a600": "FES_AMIGA_600", "a1200": "FES_AMIGA_1200",
          "a1230": "FES_AMIGA_1200_030", "a1230fpu": "FES_AMIGA_1200_030_FPU", "cd32": "FES_AMIGA_CD32",
          "a4000": "FES_AMIGA_4000", "a4000fast": "FES_AMIGA_4000_FAST", "amiganext": "FES_AMIGA_NEXT"}
WINDOW = True
MINIMAL_SCANOUT = True
STEREO_AUDIO = True
# The Kickstart image that the upload endpoint takes: 1.2 or 1.3, or the core's own diagnostic, and
# 2.04, 2.05 or 3.1 for the A500+ and the A600, 3.0 or 3.1 for the A1200 and the A4000, and the CD32's 3.1 with
# its extended ROM after it. The AmigaNext takes AROS's two ROMs in the same way.
FIRMWARE_BYTES = {model: {"a500": 262144, "cd32": 1048576, "amiganext": 1048576}.get(model, 524288) for model in MODELS}
# The reset register of the whole machine: without copies its fan-out trips the sign-off's Design
# Assistant rule TMC-20602, as the Atari ST's did.
ASSIGNMENTS = (("MAX_FANOUT", "256", "core|machine_reset"),)
# The shared 68000 leaves its data registers out of the reset branch. Quartus then uses the CPU's reset as a
# clock enable for some and as a synchronous clear for others (LNT-30010), and opcode bits as clears in both
# polarities (LNT-30023). These keep both in look-up tables, as in the Atari ST. An A1200 and a CD32 have no 68000.
CPU_ASSIGNMENTS = (("AUTO_CLOCK_ENABLE_RECOGNITION", "OFF", "core|a500.cpu"),
                   ("ALLOW_SYNCH_CTRL_USAGE", "OFF", "core|a500.cpu"))
# The 68030 card's enable for its processor's clock has the same trouble as the reset.
CARD_ASSIGNMENTS = (("MAX_FANOUT", "64", "core|a1200.card.card|en_p"),)
# Beside an FPU, Quartus uses that enable as a synchronous clear in the processor, too, and in the FPU one
# state of its sequencer as both (LNT-30010 again). Without clear pins there are only enables.
FPU_ASSIGNMENTS = CARD_ASSIGNMENTS + (("ALLOW_SYNCH_CTRL_USAGE", "OFF", "core|a1200.card.card|cpu"),
                                      ("ALLOW_SYNCH_CTRL_USAGE", "OFF", "core|a1200.card.card|fpu.chip"))
# The fast 680x0's dividers, the FPU's too, have the same trouble with their enables.
FAST_ASSIGNMENTS = (("ALLOW_SYNCH_CTRL_USAGE", "OFF", "core|a1200.fast.card|cpu|md"),
                    ("ALLOW_SYNCH_CTRL_USAGE", "OFF", "core|a1200.fast.card|cpu|fpu|fpa"))
# Its clock needs more of the compiler than the others do.
FAST_EFFORT = (("OPTIMIZATION_MODE", '"HIGH PERFORMANCE EFFORT"'), ("ROUTER_TIMING_OPTIMIZATION_LEVEL", "MAXIMUM"))


def effort_assignments(model=None):
    """One model's settings for the whole compile, as machine/board.py takes them."""
    return FAST_EFFORT if model in ("a4000fast", "amiganext") else ()


def assignments(model=None):
    """One model's synthesis assignments, as machine/board.py takes them."""
    return ASSIGNMENTS + {"a1200": (), "cd32": (), "a4000fast": FAST_ASSIGNMENTS, "amiganext": FAST_ASSIGNMENTS, "a1230": CARD_ASSIGNMENTS, "a1230fpu": FPU_ASSIGNMENTS,
                          "a4000": FPU_ASSIGNMENTS}.get(model, CPU_ASSIGNMENTS)


# In the order they compile in: a package comes before the files that use it.
CPU_FILES = ("m68000/m68000_pkg.sv", "m68000/m68000_ucode.sv", "m68000/m68000_decode.sv",
             "m68000/m68000_alu.sv", "m68000/m68000_muldiv.sv", "m68000/m68000_bus.sv", "m68000/m68000.sv",
             "m68020/m68020_pkg.sv", "m68020/m68020_decode.sv", "m68020/m68020_alu.sv",
             "m68020/m68020_muldiv.sv", "m68020/m68020_bus.sv", "m68020/m68020_fetch.sv", "m68020/m68030_clocks.sv",
             "m68020/m68030_ram.sv", "m68020/m68030_mmu.sv", "m68020/m68030_bus.sv", "m68020/m680x0.sv", "m68020/m68020.sv",
             "m68020/m68030.sv", "m68882/m68882_rom.sv", "m68882/m68882_engine.sv", "m68882/m68882.sv",
             "fast68k/fast68k_pkg.sv", "fast68k/fast68k_ram.sv", "fast68k/fast68k_fpa.sv", "fast68k/fast68k_fpu.sv",
             "fast68k/fast68k_front.sv", "fast68k/fast68k_decode.sv", "fast68k/fast68k_alu.sv", "fast68k/fast68k_slow.sv",
             "fast68k/fast68k_mem.sv", "fast68k/fast68k_seq.sv", "fast68k/fast68k.sv")
CORE_FILES = ("amiga_pkg.sv", "agnus_beam.sv", "agnus_copper.sv", "agnus_blitter.sv",
              "agnus.sv", "denise.sv", "lisa.sv", "paula_audio.sv", "paula_disk.sv", "paula.sv", "cia8520.sv",
              "gary.sv", "gayle.sv", "a500_keyboard.sv", "floppy_drive.sv", "floppy_tracks.sv", "a500_audio.sv", "a500_machine.sv",
              "ata_drive.sv", "disk_rom.sv", "zorro.sv", "akiko.sv", "cd32_drive.sv", "eeprom_24c08.sv", "cd32_pad.sv",
              "fat_gary.sv", "a1200_machine.sv", "a1200_fast_ram.sv", "a1230_card.sv", "fast_card.sv",
              "gfx_port.sv", "gfx_board.sv", "board_sound.sv")
BOARD_FILES = ("amiga_board_pkg.sv", "amiga_sdram.sv", "a1200_sdram.sv", "a1230_sdram.sv", "fast_card_sdram.sv", "amiga_memory_clear.sv", "amiga_firmware.sv",
               "amiga_standard.sv", "amiga_picture.sv", "amiga_input.sv", "amiga_disks.sv", "amiga_disk_link.sv", "amiga_window.sv", "amiga_screen.sv", "amiga_cd_link.sv", "amiga_cd_unit.sv",
               "amiga_save_memory.sv", "fes_amiga_core.sv", "fes_de25_amiga_standard.sv",
               "fes_de25_amiga_standard_hw.tcl")
SHARED_FILES = ("fes_de25_hps_window_capture.v", "fes_de25_hps_window_control.v",
                "fes_de25_raw_capture_dyn.v", "fes_de25_pcm_capture.v",
                "generated/fes_de25_hps_window.vh")
ATA_PAGED = BOARD + "pc386/generated/fes_de25_ata_paged.vh"
ATAPI_CD = "sources/misteross/cores/fes-common/generated/fes_pc386_atapi_cd.vh"
SAVE_MEMORY = "sources/misteross/cores/fes-common/generated/fes_de25_save_memory.vh"
PLL_BRIDGE = "sources/misteross/cores/fes-common/rtl/clock/fes_pll_reconfig_hvio.v"
MACHINE_MODEL = "sources/misteross/cores/fes-common/rtl/fes_machine_model.sv"
WINDOW_GUARD = "sources/misteross/cores/fes-common/rtl/fes_hps_ddr_guard.v"


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


CLOCKS = load(HERE / "model_clocks.py", "de25_amiga_model_clocks")
board = load(HERE.parent / "machine/board.py", "de25_amiga_machine_board")
SOURCES = ({LOCAL + name for name in (*BOARD_FILES, "amiga-clocks.sdc", "signoff_bases.py",
                                      "model_clocks.py", "build.py")} |
           {LOCAL + clock["pll_ip"] for clock in CLOCKS.MODEL_CLOCKS.values()} |
           {CPU + name for name in CPU_FILES} | {CORE + name for name in CORE_FILES} |
           {BOARD + "shared-rtl/" + name for name in SHARED_FILES} | {ATA_PAGED, ATAPI_CD, SAVE_MEMORY, WINDOW_GUARD, PLL_BRIDGE, MACHINE_MODEL})


def model_clock(model=None):
    """One model's clocks as its PLL's IP and the fit have them, the NTSC machine's, as machine/board.py's clocks() takes them."""
    model = model or next(iter(MODELS))
    if model not in MODELS or model not in CLOCKS.MODEL_CLOCKS:
        raise ValueError("the Amiga has no model " + str(model))
    entry = CLOCKS.MODEL_CLOCKS[model]
    dividers = entry["ntsc"]
    vco = Fraction(CLOCKS.REFERENCE_HZ * dividers["m"], dividers["n"])
    machine, audio = vco / dividers["c0"], vco / dividers["c1"]
    megahertz = lambda hz: f"{float(hz / 1_000_000):.6f}"
    third, words, clocks = {}, "", ()
    if "c2" in dividers:
        memory = vco / dividers["c2"]
        third = {"gui_number_of_clocks": "3", "gui_output_clock_frequency2": megahertz(memory), "gui_phase_shift2": "0.0"}
        words = f"// Output 2, /{dividers['c2']}, is the {megahertz(memory)} MHz SDRAM clock, three times the machine's.\n"
        clocks = (("mem_clk", 2),)
    if "c3" in dividers:
        processor = vco / dividers["c3"]
        third.update({"gui_number_of_clocks": "4", "gui_output_clock_frequency3": megahertz(processor)})
        words += f"// Output 3, /{dividers['c3']}, is the {megahertz(processor)} MHz clock of the processor card, {dividers['c0'] // dividers['c3']} times the machine's.\n"
        clocks += (("cpu_clk", 3),)
    return {"hz": round(machine), "pll_ip": LOCAL + entry["pll_ip"],
            "pll_parameters": {"gui_number_of_clocks": "2", "gui_output_clock_frequency0": megahertz(machine),
                               "gui_output_clock_frequency1": megahertz(audio), "gui_en_hvio_reconf": "true", **third},
            "sdram_clocks": clocks, "pll_reconf": True, "pll_outputs": entry["pll_outputs"],
            "pll_comment": ("// One PLL on CLOCK1_50 in place of the stock audio PLL, whose pin can feed no\n"
                            f"// second one: x {dividers['m']}/{dividers['n']}, then /{dividers['c0']} for the {model}'s "
                            f"{megahertz(machine)} MHz machine\n"
                            f"// clock and /{dividers['c1']} for the {megahertz(audio)} MHz audio master clock, in NTSC. The core\n"
                            "// retunes it for PAL.\n" + words),
            "parent_sha256": entry["parent_sha256"]}


CONDUIT = b"foreach {port role direction width} {dram_clk clk Output 1 "


def with_clocks(tcl, roles):
    """The component's description with an A1200's further clocks in its SDRAM conduit."""
    if tcl.count(CONDUIT) != 1:
        raise ValueError("the component's SDRAM conduit has moved")
    return tcl.replace(CONDUIT, CONDUIT + b"".join(b"sdram_%s %s Input 1 " % (role, role) for role in roles))


def component_files(sources, model=None):
    """The machine's own component files; the board adds the shared shell."""
    files = {name: sources[LOCAL + name] for name in BOARD_FILES}
    files.update({Path(name).name: sources[CPU + name] for name in CPU_FILES})
    files.update({Path(name).name: sources[CORE + name] for name in CORE_FILES})
    files.update({name: sources[BOARD + "shared-rtl/" + name] for name in SHARED_FILES})
    for name in (WINDOW_GUARD, PLL_BRIDGE, MACHINE_MODEL):
        files[Path(name).name] = sources[name]
    files["generated/fes_de25_ata_paged.vh"] = sources[ATA_PAGED]
    files["generated/fes_pc386_atapi_cd.vh"] = sources[ATAPI_CD]
    files["generated/fes_de25_save_memory.vh"] = sources[SAVE_MEMORY]
    clocks = [role.encode() for role, _ in model_clock(model)["sdram_clocks"]]
    if clocks:
        name = COMPONENT + "_hw.tcl"
        files[name] = with_clocks(files[name], clocks)
    return files, {}


def project_files(sources):
    """No source reads a memory image."""
    return {}


if __name__ == "__main__":
    board.main(sys.modules[__name__])
