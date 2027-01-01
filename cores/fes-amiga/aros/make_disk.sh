#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Makes the AmigaNext's two files from AROS's m68k boot ISO: aros.rom, both ROMs in one file of 1 MiB, and aros.hdf, a
# hard disk of 300 MiB that starts to the desktop.
#   make_disk.sh AROS-<date>-amiga-m68k-boot-iso.zip NEW-DIRECTORY
# Needs unzip, a tar that reads ISO images (bsdtar, macOS's tar) or xorriso, and amitools (pip install amitools).
set -euo pipefail
zip=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
driver=$(cd "$(dirname "$0")" && pwd)/driver
mkdir "$2"; cd "$2"
unzip -q "$zip" '*.iso' -d zip
iso=$(find zip -name '*.iso')
mkdir system
if command -v xorriso > /dev/null; then xorriso -osirrox on -indev "$iso" -extract / system > iso.log 2>&1
elif command -v bsdtar > /dev/null; then bsdtar -xf "$iso" -C system
else tar -xf "$iso" -C system; fi
chmod -R u+w system
cat "$(find system -name aros-rom.bin | head -n 1)" "$(find system -name aros-ext.bin | head -n 1)" > aros.rom
[ "$(wc -c < aros.rom)" -eq 1048576 ] || { echo "the ROMs are not 512 KiB each"; exit 1; }
# Not needed to start, and large. FFS takes names of up to 30 characters: a few fonts have longer ones.
rm -rf system/Developer* system/Emergency* system/boot system/Locale/Help
find system -depth -name '???????????????????????????????*' -exec rm -rf {} +
# Wanderer, the desktop, needs more stack than the shell gives it: the build of 2026-12-29 crashes, in FS-UAE too.
startup=system/S/Startup-Sequence
grep -q '^    WANDERER:Wanderer$' "$startup"
awk '/^    WANDERER:Wanderer$/ {print "    Stack 200000"} {print}' "$startup" > startup.new
mv startup.new "$startup"
# The graphics board's driver. AROS's monitor P96 loads the Picasso96 driver that has the monitor's own name.
mkdir -p system/Libs/Picasso96
cp "$driver/AmigaNext.card" system/Libs/Picasso96/
cp system/Devs/Monitors/P96 system/Devs/Monitors/AmigaNext
cp "$driver/ScreenMode.prefs" system/Prefs/Env-Archive/SYS/
# The sound driver, its modes, and AHI's settings, which choose it. AROS knows WAV files but leaves them switched off.
cp "$driver/amiganext.audio" system/Devs/AHI/
cp "$driver/AMIGANEXT" system/Devs/AudioModes/
cp "$driver/ahi.prefs" system/Prefs/Env-Archive/SYS/
cp system/Storage/DataTypes/WAVE system/Devs/DataTypes/
rdbtool aros.hdf create size=300Mi + init > /dev/null
rdbtool aros.hdf add size=95% name=DH0 dostype=DOS3 bootable=True > /dev/null
files=()
for f in system/*; do files+=(write "$f" +); done
xdftool aros.hdf open part=DH0 + format AROS DOS3 + "${files[@]}" info
rm -rf zip system
