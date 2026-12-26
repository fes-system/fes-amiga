#!/usr/bin/env python3
"""Run real Amiga software on a leased DE25 kit.

Runs in place of scripts/de25_conformance.py inside hil-de25-core.sh (same
command line, same JSON on stdout). AMIGA_SCENARIOS names a JSON list:
  {"name": "wb13", "core": "fes.amiga", "rom": "kick13.rom",
   "floppies": ["wb13.adf"], "hard_disk": "x.hdf", "cd": "x.cue", "steps": [...]}
Steps (one object may hold several; "wait" always comes first):
  {"wait": s, "shot": name}        picture
  {"mouse": [dx, dy, buttons]}     one relative report; {"click": 1} left, {"click": 2} right
  {"key": "space", "hold": s}      a key; {"text": "dir"} types letters and digits
  {"pad": ["right", "a"], "hold": s}  joystick in port 2; a is fire
  {"audio": s, "label": name}      records the sound and logs its level
  {"swap": [drive, "disk2.adf"]}   puts another floppy into DF0 (0) or DF1 (1)
  {"live": {"total": s, "idle": s}}  takes step lists from AMIGA_LIVE/<scenario>/N.json
"same_as": name  instead of the files: launch an earlier scenario's game again.
File names are relative to AMIGA_FILES, a private folder.
Everything the run stages on the kit is deleted from it again; a file that was
there before the run is left alone.

  amiga_software_kit.py --snapshot KIT FILE   list the kit's files, change nothing
  amiga_software_kit.py --clean-only KIT OUT  delete what is still ours
AMIGA_KIT_BEFORE is that list, taken before the runner's own first launch.
AMIGA_GAMES collects our library entries.
"""
import argparse, array, hashlib, io, json, os, shlex, subprocess, sys, tarfile, time, tomllib, traceback
import struct, urllib.error, urllib.parse, urllib.request, wave, zlib
from pathlib import Path

PNG = b"\x89PNG\r\n\x1a\n"
KEYS = {**{chr(97 + i): 4 + i for i in range(26)}, **{str(i): 0x1D + i for i in range(1, 10)}, "0": 0x27,
        "enter": 0x28, "escape": 0x29, "backspace": 0x2A, "tab": 0x2B, "space": 0x2C, ".": 0x37,
        **{f"f{i}": 0x39 + i for i in range(1, 11)}, "delete": 0x4C, "help": 0x49,
        "right": 0x4F, "left": 0x50, "down": 0x51, "up": 0x52,
        "ctrl": 0xE0, "shift": 0xE1, "alt": 0xE2, "lamiga": 0xE3, "ralt": 0xE6, "ramiga": 0xE7}
PAD = {"up": 100, "down": 101, "left": 102, "right": 103, "a": 104, "b": 105, "start": 106, "select": 107}
KSSH = "/home/deano/lander-hilq/kits/kssh"
OPEN = urllib.request.build_opener(urllib.request.ProxyHandler({}))


# The kit keeps a disk's changed sectors in core-data/media/<this name>/
# (MediaDataNamespace in libmister-runtime/src/native/media_data.cpp).
def namespaces(core, game, media):
    return {hashlib.sha256("\0".join(["fes-media-data-v1", core, game, str(unit), media]).encode()).hexdigest()
            for unit in range(256)}


def digest(path, seen={}):
    """SHA-256 of a file of any size, read once."""
    if path not in seen:
        with open(path, "rb") as f:
            seen[path] = hashlib.file_digest(f, "sha256").hexdigest()
    return seen[path]


def picture(path):
    """Rows of raw RGB(A) bytes of an 8-bit PNG, and the bytes per pixel."""
    d, p, z = Path(path).read_bytes(), 8, b""
    while p < len(d):
        n, kind = struct.unpack(">I4s", d[p:p + 8])
        if kind == b"IHDR":
            w, h, depth, colour = struct.unpack(">IIBB", d[p + 8:p + 18])
        elif kind == b"IDAT":
            z += d[p + 8:p + 8 + n]
        p += 12 + n
    c, raw = {2: 3, 6: 4}[colour], zlib.decompress(z)
    size, rows, up = w * c, [], bytearray(w * c)
    for y in range(h):
        f, row = raw[y * (size + 1)], bytearray(raw[y * (size + 1) + 1:(y + 1) * (size + 1)])
        for i in range(size if f else 0):
            a, b, e = (row[i - c] if i >= c else 0), up[i], (up[i - c] if i >= c else 0)
            if f == 4:
                x, q, v = abs(b - e), abs(a - e), abs(a + b - 2 * e)
                g = a if x <= q and x <= v else b if q <= v else e
            else:
                g = (0, a, b, (a + b) // 2)[f]
            row[i] = (row[i] + g) & 255
        rows.append(row)
        up = row
    return rows, c


def same_part(one, two, box):
    """Share of equal pixels inside box (x0, y0, x1, y1)."""
    (a, c), (b, e) = picture(one), picture(two)
    if c != e or len(a) != len(b) or len(a[0]) != len(b[0]):
        return 0.0
    x0, y0, x1, y1 = box
    hit = sum(a[y][x * c:x * c + 3] == b[y][x * c:x * c + 3] for y in range(y0, y1) for x in range(x0, x1))
    return hit / ((x1 - x0) * (y1 - y0))


class Run:
    def __init__(self, a):
        self.a, self.api = a, a.api.rstrip("/")
        self.out = Path(a.out)
        self.out.mkdir(parents=True, exist_ok=True)
        self.files = Path(os.environ["AMIGA_FILES"])
        self.log, self.media, self.games, self.named, self.checks = [], {}, [], {}, {}
        # Kits other than CBL and D25 are reached by the last letters too.
        self.kit = a.kit
        self.games_file = Path(os.environ["AMIGA_GAMES"])

    def note(self, what, value):
        self.log.append({"t": round(time.time(), 1), "what": what, "value": value})
        (self.out / "amiga-log.json").write_text(json.dumps(self.log, indent=1))

    def req(self, path, data=None, method=None, timeout=60):
        body = None if data is None else json.dumps(data).encode()
        r = urllib.request.Request(self.api + path, data=body, method=method,
                                   headers={"Content-Type": "application/json"} if body else {})
        try:
            with OPEN.open(r, timeout=timeout) as f:
                raw = f.read(1 << 22)
        except urllib.error.HTTPError as e:
            raise RuntimeError(f"{path}: HTTP {e.code} {e.read(2000).decode(errors='replace')}") from None
        return json.loads(raw) if raw else {}

    def cli(self, *args, timeout=600):
        end = time.monotonic() + 180
        while True:
            r = subprocess.run([self.a.fogcast, "--api", self.api, "--json", *map(str, args)],
                               capture_output=True, text=True, timeout=timeout)
            text = (r.stdout + r.stderr).strip()
            if r.returncode == 0 or '"code":"BUSY"' not in text or time.monotonic() > end:
                break
            time.sleep(2)
        self.note("cli " + args[0], {"rc": r.returncode, "out": text[:1500]})
        if r.returncode:
            raise RuntimeError(f"{args[0]}: {text[:600]}")
        return json.loads(r.stdout) if r.stdout.strip().startswith("{") else {}

    def install(self, name, hard=False, cd=False):
        if name not in self.media and cd:  # its ID is the digest of the image that the CLI makes
            self.media[name] = self.cli("core-cd-install", self.files / name, timeout=1800)["media_id"]
        if name not in self.media:
            path = self.files / name
            sha = digest(path)
            got = self.cli("core-hard-disk-install" if hard else "core-media-install", path, timeout=1800).get("media_id")
            if got != sha:
                raise RuntimeError(f"{name}: host answered media {got}, file is {sha}")
            self.media[name] = sha
        return self.media[name]

    def stop(self):
        try:
            self.req("/api/v1/session/stop", {"target": "de25"}, timeout=180)
        except RuntimeError as e:
            self.note("stop", str(e))
        for _ in range(60):
            if self.req("/api/v1/session").get("state") == "idle":
                return
            time.sleep(1)
        raise RuntimeError("the session did not become idle")

    def frame(self, dest):
        for _ in range(8):
            try:
                with OPEN.open(self.a.video if self.a.video.startswith("http") else
                               self.api + "/api/v1/session/frame?source=auto&format=png", timeout=20) as f:
                    d = f.read(1 << 24)
                if d[:8] == PNG:
                    dest.write_bytes(d)
                    return hashlib.sha256(d).hexdigest()
            except (urllib.error.URLError, OSError, TimeoutError) as e:
                self.note("frame", str(e))
            time.sleep(1.5)
        return ""

    def audio(self, seconds, dest, label, fmt="wav"):
        """Record the core's sound; logs the level and the headers, which name the source of the first block."""
        data, end = b"", time.monotonic() + seconds
        with OPEN.open(self.api + f"/api/v1/session/audio/stream?format={fmt}", timeout=20) as f:
            headers = dict(f.headers.items())
            while time.monotonic() < end:
                part = f.read1(65536)
                if not part:
                    break
                data += part
        (dest / f"sound-{label}.{fmt}").write_bytes(data)
        seen = {"label": label, "format": fmt, "bytes": len(data)}
        if fmt == "wav":
            pcm = array.array("h", data[44:44 + (len(data) - 44 & ~1)] if len(data) > 44 else b"")
            seen.update(seconds=round(len(pcm) / 96000, 2), peak=max(map(abs, pcm), default=0),
                        nonzero=round(sum(map(bool, pcm)) / max(1, len(pcm)), 4))
        self.note("audio", {**seen, "headers": headers})
        return seen

    def agent_audio(self):
        """What the kit's agent says itself: response headers only. The token stays on the kit."""
        out = self.on_kit("T=$(grep '^token' /media/fat/fogcast/agent.toml | cut -d= -f2 | xargs); "
                          "curl -sS -m 3 -D - -o /dev/null -H \"Authorization: Bearer $T\" "
                          "'http://127.0.0.1:8182/v1/audio/stream?format=wav' 2>/dev/null; true")
        self.note("agent audio headers", [x for x in out.splitlines() if x and "bearer" not in x.lower()])

    def kit_audio_log(self):
        out = self.on_kit("grep -hiE 'audio|pcm|sound|alsa' /run/fogcast/software/supervisor.log.1 "
                          "/run/fogcast/software/supervisor.log 2>/dev/null | grep -viE 'token|bearer' | tail -n 60; true")
        self.note("kit log lines about audio", out.splitlines())

    def events(self, device, codes, hold):
        """Press in order, hold, release in reverse."""
        self.input_session()
        for action, order in ((1, codes), (0, codes[::-1])):
            for code in order:
                self.req("/api/v1/session/input/event", {"event": {
                    "Player": 0, "Device": device, "Kind": device, "Action": action, "Code": code, "Value": 0}})
                time.sleep(0.03)
            time.sleep(hold if action else 0.05)

    def entry(self, title, *media, ids=()):
        """A library entry. What it can leave on the kit is written down for the sweep, first without its ID."""
        ids = [*media[1::2], *ids]
        with self.games_file.open("a") as f:
            f.writelines(f"{self.a.core} - {m}\n" for m in ids)
        game = self.cli("core-entry", title, self.a.package_id, *media)["game_id"]
        self.games.append(game)
        with self.games_file.open("a") as f:
            f.writelines(f"{self.a.core} {game} {m}\n" for m in ids)
        return game

    def input_session(self):
        for _ in range(10):
            i = self.req("/api/v1/session/input")
            if i.get("state") == "attached" and i.get("ready") and i.get("session_id"):
                return i["session_id"]
            time.sleep(1)
        raise RuntimeError(f"input not attached: {i}")

    def scenario(self, s, rom_id, launch=True):
        name, dest = s["name"], self.out / s["name"]
        dest.mkdir(exist_ok=True)
        if "same_as" in s:  # the library game of an earlier scenario, with what it has saved
            game = self.named[s["same_as"]]
        else:
            rom = self.install(s["rom"])
            media = []
            if s.get("hard_disk"):
                media += ["0:hard-disk", self.install(s["hard_disk"], True)]
            for unit, adf in enumerate(s.get("floppies", []), 1):
                media += [f"{unit}:floppy", self.install(adf)]
            if s.get("cd"):
                media += ["3:cd", self.install(s["cd"], cd=True)]
            game = self.entry(f"Amiga test {name}", *media, ids=[rom])
            self.req(f"/api/v1/library/core-entries/{urllib.parse.quote(game)}/rom",
                     {"package_id": self.a.package_id, "rom_id": rom_id, "expected_media_id": "", "media_id": rom},
                     method="PUT")
            self.named[name] = game
        if not launch:
            return "entry created"
        self.stop()
        t0 = time.monotonic()
        self.note(name + " launch", self.req("/api/v1/session/launch", {"game_id": game, "target": "de25"}, timeout=2400))
        self.note(name + " launch seconds", round(time.monotonic() - t0, 1))
        shas, notes = set(), []
        for step in s["steps"]:
            self.step(step, name, dest, t0, shas, notes)
        session = self.req("/api/v1/session")
        self.note(name + " session at end", session)
        self.stop()
        self.note(name + " session after stop", self.req("/api/v1/session"))
        if session.get("state") == "idle" or not shas - {""}:
            raise RuntimeError(f"no running session or no picture at the end; {notes}")
        return f"{len(shas - {''})} different pictures; " + "; ".join(notes)

    def step(self, step, name, dest, t0, shas, notes):
        time.sleep(step.get("wait", 0))
        try:
            if "if_same" in step:  # only while the fixed part of the picture is still that shot's
                self.frame(dest / "now.png")
                share = same_part(dest / (step["if_same"] + ".png"), dest / "now.png", step["box"])
                self.note(f"{name} same as {step['if_same']}", round(share, 4))
                if share < 0.9:
                    return
            if "shot" in step:
                sha = self.frame(dest / (step["shot"] + ".png"))
                self.note(f"{name} shot {step['shot']}", {"after": round(time.monotonic() - t0, 1), "sha": sha})
                shas.add(sha)
            if "mouse" in step:
                self.cli("mouse", *step["mouse"])
            if "key" in step:  # "ramiga+b" holds the first while the second is down
                self.events(0, [0x1000 + KEYS[k] for k in step["key"].split("+")], step.get("hold", 0.12))
            for c in step.get("text", ""):
                self.events(0, [0x1000 + KEYS["space" if c == " " else c]], 0.08)
            if "pad" in step:
                self.events(1, [PAD[b] for b in step["pad"]], step.get("hold", 0.2))
            if "click" in step:
                self.cli("mouse", 0, 0, step["click"])
                time.sleep(0.2)
                self.cli("mouse", 0, 0, 0)
            if "swap" in step:
                drive, adf = step["swap"]
                disk = self.install(adf)
                title = f"Amiga disk {adf} for DF{drive}"  # a second entry of one title is refused (STALE_REVISION)
                if title not in self.named:
                    self.named[title] = self.entry(title, f"{drive + 1}:floppy", disk)
                game = self.named[title]
                self.cli("eject-floppy", "AB"[drive])
                time.sleep(2)
                self.cli("insert-floppy", "AB"[drive], game, disk)
            if "audio" in step:
                seen = self.audio(step["audio"], dest, step["label"], step.get("format", "wav"))
                notes.append(f"{seen['label']} peak {seen.get('peak')}")
            if "agent_audio" in step:
                self.agent_audio()
            if "kit_state" in step:  # sizes only: free space, staged disks, the disk's own changes
                self.note("kit state", self.on_kit(
                    "df -k /media/fat /media/fat/fogcast/disk-images 2>/dev/null; "
                    "find /media/fat/fogcast/disk-images /media/fat/fogcast/core-data -type f -exec ls -ln {} \\; "
                    "2>/dev/null; free; true").splitlines())
            for sub in step.get("steps", []):
                self.step(sub, name, dest, t0, shas, notes)
            if "live" in step:
                self.live(step["live"], name, dest, t0, shas, notes)
        except Exception as e:  # one failed step must not lose the later pictures
            self.note(f"{name} step failed", {"step": step, "error": str(e)})
            notes.append(f"{step}: {str(e)[:120]}")

    def live(self, limits, name, dest, t0, shas, notes):
        """Run step lists 1.json, 2.json, ... from AMIGA_LIVE until {"end": 1} or a limit in seconds."""
        box = Path(os.environ["AMIGA_LIVE"]) / name
        box.mkdir(parents=True, exist_ok=True)
        (box / "ready").write_text(str(dest))
        stop, idle, n = time.monotonic() + limits["total"], time.monotonic() + limits["idle"], 1
        while time.monotonic() < min(stop, idle):
            todo = box / f"{n}.json"
            if not todo.exists():
                time.sleep(0.2)
                continue
            steps = json.loads(todo.read_text())
            for step in steps:
                if "end" in step or time.monotonic() > stop:
                    break
                self.step(step, name, dest, t0, shas, notes)
            (box / f"{n}.done").touch()
            if any("end" in x for x in steps):
                break
            n, idle = n + 1, time.monotonic() + limits["idle"]
        (box / "ended").touch()

    # --- the kit's own copies
    def on_kit(self, command, timeout=300):
        r = subprocess.run([KSSH, self.kit, command], capture_output=True, text=True, timeout=timeout,
                           stdin=subprocess.DEVNULL)
        if r.returncode:
            raise RuntimeError(f"kit command failed: {(r.stdout + r.stderr)[-400:]}")
        return r.stdout

    def kit_files(self):
        return set(self.on_kit("find /media/fat/fogcast /tmp -type f 2>/dev/null; true").splitlines())

    def kit_clean(self, before):
        """Delete what this run left on the kit, by file digest and by game ID."""
        new = sorted(self.kit_files() - before)
        ids = {digest(f) for f in self.files.rglob("*") if f.is_file()}
        for line in self.games_file.read_text().splitlines() if self.games_file.exists() else []:
            core, game, media = line.split()
            ids |= {media} | ({game} | namespaces(core, game, media) if game != "-" else set())
        # Copies under a name of their own are found by content.
        copies, named = set(), [p for p in new if any(i in p for i in ids)]
        if other := [p for p in new if p not in named]:
            quoted = " ".join(shlex.quote(p) for p in other)
            for line in self.on_kit(f"sha256sum {quoted} 2>/dev/null; true", 600).splitlines():
                sha, _, path = line.partition("  ")
                if sha in ids:
                    copies.add(path)
        ours = [p for p in new if p in copies or p in named]
        if ours:
            self.on_kit("rm -f -- " + " ".join(shlex.quote(p) for p in ours) + " && sync")
        left = [p for p in self.kit_files() - before if p in ours]
        self.note("kit clean", {"new": new, "deleted": ours, "still_there": left,
                                "other_new": [p for p in new if p not in ours]})
        if left:
            raise RuntimeError(f"still on the kit: {left}")
        return f"deleted {len(ours)}; other new files {len(new) - len(ours)}"


def main():
    if len(sys.argv) == 4 and sys.argv[1] in ("--snapshot", "--clean-only"):
        mode, kit, dest = sys.argv[1:]
        run = Run(argparse.Namespace(api="", kit=kit, out=dest if mode == "--clean-only" else str(Path(dest).parent)))
        if mode == "--snapshot":
            Path(dest).write_text("\n".join(sorted(run.kit_files())) + "\n")
        else:
            print(run.kit_clean(set(Path(os.environ["AMIGA_KIT_BEFORE"]).read_text().splitlines())))
        return 0
    p = argparse.ArgumentParser()
    for n in ("core", "package", "api", "fogcast", "video", "out", "kit", "package-id"):
        p.add_argument("--" + n, required=n not in ("kit", "video"), default="")
    p.add_argument("--audio-url")
    p.add_argument("--skip-hdmi-audio", action="store_true")
    p.add_argument("--prepare-only", action="store_true", help="create the entries, no kit")
    a = p.parse_args()
    run = Run(a)
    todo = [s for s in json.loads(Path(os.environ["AMIGA_SCENARIOS"]).read_text()) if s["core"] == a.core]
    if not todo:  # rc 3 would read as "this core has no steps" and pass unseen
        print(json.dumps({"verdict": "FAIL", "checks": {"scenarios": {"ok": False, "detail": f"none for {a.core}"}}}))
        return 1
    with tarfile.open(a.package) as t:
        manifest = tomllib.loads(t.extractfile("manifest.toml").read().decode())
    roms = manifest["rom"] if "rom" in manifest else manifest["roms"]
    rom_id = (roms[0] if isinstance(roms, list) else roms)["id"]
    before = None if a.prepare_only else set(Path(os.environ["AMIGA_KIT_BEFORE"]).read_text().splitlines())

    def check(name, call):
        try:
            run.checks[name] = {"ok": True, "detail": call()}
        except Exception as e:
            run.note(name + " failed", traceback.format_exc()[-1500:])
            run.checks[name] = {"ok": False, "detail": str(e)[:380]}
    try:
        for s in todo:
            check(s["name"], lambda: run.scenario(s, rom_id, not a.prepare_only))
    finally:
        if before is not None:
            check("stopped", run.stop)
            try:
                run.kit_audio_log()
            except Exception as e:
                run.note("kit log failed", str(e))
            check("kit_clean", lambda: run.kit_clean(before))
    ok = all(c["ok"] for c in run.checks.values())
    print(json.dumps({"verdict": "PASS" if ok else "FAIL", "checks": run.checks, "pending": []}))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
