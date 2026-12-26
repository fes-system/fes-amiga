"""scenarios.py MODEL > scenarios.json: Kickstart, Workbench and games for one model."""
import json, sys
games_only = "--games-only" in sys.argv
if games_only:
    sys.argv.remove("--games-only")
model = sys.argv[1]
machine, tv = model.rsplit("-", 1)
core = "fes.amiga" + {"a500": "", "a500plus": "-500plus", "a600": "-600", "a1200": "-1200", "cd32": "-cd32"}[machine] \
    + ("-ntsc" if tv == "ntsc" else "")
def shots(*times):
    last, out = 0, []
    for t in times:
        out.append({"wait": t - last, "shot": f"s{t:03}"}); last = t
    return out
def scene(name, rom, times=(5, 15, 30, 45, 60), live=None, **media):
    steps = shots(*times)
    if live:
        steps.append({"live": {"total": live, "idle": 120}})
    return {"name": name, "core": core, "rom": rom + ".rom", **media, "steps": steps}
R = "amiga-os-"
if machine == "a500":
    k = R + "130"
    out = [scene("kick12", R + "120", (5, 15)),
           scene("wb13-floppy", k, (5, 30, 60, 90), 120, floppies=[R + "134-workbench.adf", R + "134-extras.adf"]),
           scene("wb13-hd", k, (10, 25, 40), hard_disk="wb13.hdf")]
elif machine == "a500plus":
    k = R + "204"
    out = [scene("wb204-floppy", k, (5, 30, 60, 90), 120, floppies=[R + "204-workbench.adf", R + "204-extras.adf"]),
           scene("wb204-hd", k, (10, 25, 40), hard_disk="wb204.hdf"),
           scene("wb31-floppy", R + "310-a600", (5, 30, 60, 90), floppies=[R + "310-workbench.adf"])]
elif machine == "a600":
    k = R + "205-a600"
    out = [scene("wb204-floppy", k, (5, 30, 60, 90), 120, floppies=[R + "204-workbench.adf", R + "204-extras.adf"]),
           scene("wb204-hd", k, (10, 25, 40), hard_disk="wb204.hdf"),
           scene("wb31-floppy", R + "310-a600", (5, 30, 60, 90), floppies=[R + "310-workbench.adf"])]
elif machine == "a1200":
    k = R + "310-a1200"
    out = [scene("wb31-kick30", R + "300-a1200", (5, 30, 60, 90), floppies=[R + "310-workbench.adf"]),
           scene("wb31-floppy", k, (5, 30, 60, 90), 120, floppies=[R + "310-workbench.adf", R + "310-extras.adf"]),
           scene("wb31-hd", k, (10, 25, 40), hard_disk="wb31.hdf")]
else:
    k = "cd32"
    out = [scene("no-disc", k, (5, 15, 30))]
if games_only:
    out = []
# games/<name>/<file> below AMIGA_FILES, named on the command line: NAME=DISK1[,DISK2] or, on a CD32, NAME=IMAGE
for arg in sys.argv[2:]:
    name, _, files = arg.partition("=")
    files = ["games/" + name + "/" + f for f in files.split(",")]
    out.append(scene(name, k, (10, 25, 40), 420, **({"cd": files[0]} if machine == "cd32" else {"floppies": files[:2]})))
json.dump(out, sys.stdout, indent=1)
