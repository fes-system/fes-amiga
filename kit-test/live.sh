#!/bin/bash
# live.sh RUN SCENARIO N 'JSON steps' [shot names...], on the Mac: hand over step list N, wait, fetch the shots.
run=$1 s=$2 n=$3; D=$HOME/tmp/amiga-software-frames/$run/$s; mkdir -p -m 700 "$D"
printf %s "$4" | python3 -m json.tool >/dev/null || exit 1
B="fes-amiga-software/$run/live/$s"; O=(-o BatchMode=yes -o ControlMaster=auto -o ControlPath=/tmp/amiga-%C -o ControlPersist=600)
printf %s "$4" | ssh "${O[@]}" powerboat "cd $B && cat > $n.tmp && mv $n.tmp $n.json && until [ -e $n.done ] || [ -e ended ]; do sleep .1; done; ls $n.done ended 2>/dev/null; cat ready" | tee /dev/stderr | tail -1 > /tmp/amiga-dest
shift 4; dest=$(cat /tmp/amiga-dest)
for f in "$@"; do scp -q "${O[@]}" "powerboat:$dest/$f.png" "$D/"; done
