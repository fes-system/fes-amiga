#!/bin/bash
# submit.sh RUN, on Powerboat: queue one kit job for RUN/build with RUN/scenarios.json and wait for it.
# ~/fes-amiga-software holds fes (checkout), kit (make_runner.py's output), files (licensed) and the run folders.
S=/home/deano/fes-amiga-software; R=$S/$1 HEAD=$(git -C $S/fes rev-parse HEAD)
[ -s "$R/build/core-build.result" ] && [ -s "$R/scenarios.json" ] && mkdir "$R/evidence" || exit 2
E=$R/evidence; mkdir -p -m 700 "$R/live"
env AMIGA_FILES=$S/files AMIGA_SCENARIOS=$R/scenarios.json AMIGA_LIVE=$R/live \
  HIL_KIND=core LW_REPO=fes-system/fes LW_PR=main LW_HEAD=$HEAD C_HEAD=$HEAD C_OUT="$E/out" \
  C_VID=/dev/v4l/by-id/fes-ms2109-hil DE25_VIDEO_MODE=network DE25_RUN_DIR="$E" \
  FES_NIGHTLY_SOFTWARE_HEAD=$HEAD FES_NIGHTLY_HIL_DE25_CORE="$S/kit/hil-de25-core.sh" \
  python3 /home/deano/lander-hilq/de25_pool.py --owner amiga-software --needs-video network --joined-kits \
  --wait --run -- bash /home/deano/lander-hilq/hil-de25-watch.sh POOL main $HEAD "$R/build" "$E" > "$R/worker.log" 2>&1
echo $? > "$R/exit"
