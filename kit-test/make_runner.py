"""make_runner.py FES_CHECKOUT KIT_FOLDER: a private copy of the checkout's kit runner. Every edit must match exactly once."""
import sys
from pathlib import Path
F, K = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
T = Path(__file__).resolve().parent / "amiga_software_kit.py"
s = (F / "scripts/powerboat/hil-de25-core.sh").read_text()
def r(a, b):
    global s
    assert s.count(a) == 1, (s.count(a), a)
    s = s.replace(a, b)
# The helpers beside the original.
r('POLICY_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)', f'POLICY_DIR={F}/scripts/powerboat')
r('C_CONFORMANCE_TOOL="$SMOKE_TOOLS/de25_conformance.py"', f'C_CONFORMANCE_TOOL="{T}"')
# Our tool's own limit; the whole smoke gets a little more, so the tool stops first.
r('capture_output=True, text=True, timeout=1200)', 'capture_output=True, text=True, timeout=4000)')
r('timeout 1800 python3 "$SMOKE_DRIVER" >"$SMOKE_LOG" 2>&1', 'timeout 4200 python3 "$SMOKE_DRIVER" >"$SMOKE_LOG" 2>&1')
# List the kit's files while it is still the untouched baseline.
r('\nMUTATED=1\n', f'''
export AMIGA_KIT_BEFORE="$D/out/kit-files-before.txt" AMIGA_GAMES="$D/out/amiga-games.txt"
python3 "{T}" --snapshot "$KIT" "$AMIGA_KIT_BEFORE" 2>"$D/logs/amiga-snapshot.log" || {{ fail "could not list the kit files"; echo NOTSTARTED > "$D/verdict"; exit 3; }}
MUTATED=1
''')
# Sweep again after the last Stop of the packages, also when the tool died.
r('\nPASS=$ALL_PASS\n', f'''
python3 "{T}" --clean-only "$KIT" "$D/out/amiga-sweep" >"$D/logs/amiga-sweep.log" 2>&1 || {{ fail "licensed files may still be on the kit"; ALL_PASS=0; }}
PASS=$ALL_PASS
''')
out = K / "hil-de25-core.sh"
out.write_text(s); out.chmod(0o700)
