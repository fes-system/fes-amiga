#!/bin/bash
# make-workbench-disk.sh WORKBENCH.adf OUT.hdf [ofs|ffs]: a bootable 16 MB hard disk image with that Workbench.
# Needs amitools (rdbtool and xdftool) on the PATH. Licensed content: never commit the result.
set -e
adf=$1 out=$2 fs=${3:-ffs} w=$(mktemp -d); rm -f "$out"
xdftool "$adf" unpack "$w" >/dev/null
root=$(find "$w" -maxdepth 2 -iname s -type d | head -1); root=${root%/*}
rdbtool "$out" create size=16Mi + init + add size=100% dostype=$fs bootable=true name=DH0 >/dev/null
xdftool "$out" open part=DH0 + format Workbench $fs >/dev/null
a=(); for e in "$root"/*; do a+=(+ write "$e"); done
xdftool "$out" open part=DH0 "${a[@]}"
xdftool "$out" open part=DH0 + info
