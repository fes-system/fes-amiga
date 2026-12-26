#!/bin/bash
# live.sh SCENARIO N 'JSON steps' [shot or sound files...]: hand over step list N, wait for it, fetch the files.
# LIVE is the folder on Powerboat that AMIGA_LIVE names, PICS a private folder here.
set -eu
s=$1 n=$2 steps=$3; shift 3
printf %s "$steps" | python3 -m json.tool >/dev/null
C="-o BatchMode=yes -o ControlMaster=auto -o ControlPath=/tmp/amiga-%C -o ControlPersist=600"
dest=$(printf %s "$steps" | ssh $C powerboat "until [ -e $LIVE/$s/ready ]; do sleep .5; done; cd $LIVE/$s && cat > $n.tmp && mv $n.tmp $n.json &&
  until [ -e $n.done ] || [ -e ended ]; do sleep .1; done; ls $n.done ended >&2 || true; cat ready")
mkdir -p -m 700 "$PICS/$s"
for f in "$@"; do scp -q $C "powerboat:$dest/$f" "$PICS/$s/"; done
