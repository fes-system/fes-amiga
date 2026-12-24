#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Write the board component's files into a directory as Quartus gets them, and sources.f, which lists
them for Verilator in Platform Designer's order.

usage: stage.py DIRECTORY
"""
from pathlib import Path
import importlib.util
import re
import sys

BOARD = Path(__file__).resolve().parents[1]


def main(directory):
    spec = importlib.util.spec_from_file_location("de25_amiga_build", BOARD / "build.py")
    build = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(build)
    files, _, _ = build.board.component_files(build, build.board.capture(build))
    directory.mkdir(parents=True, exist_ok=True)
    for name, data in files.items():
        path = directory / name
        path.parent.mkdir(exist_ok=True)
        if not path.is_file() or path.read_bytes() != data:      # its age tells make what to build
            path.write_bytes(data)
    lists = re.findall(r"foreach file \{([^}]*)\}", files[build.COMPONENT + "_hw.tcl"].decode())
    sources = [name for names in lists for name in names.split() if name.endswith((".v", ".sv"))]
    text = "".join(f"{directory / name}\n" for name in [*sources, build.COMPONENT + ".sv"])
    listing = directory / "sources.f"
    if not listing.is_file() or listing.read_text() != text:
        listing.write_text(text)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__.strip().rpartition("\n")[2])
    main(Path(sys.argv[1]).resolve())
