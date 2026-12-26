#!/usr/bin/env python3
"""Start CD32 discs on a leased DE25 kit.

Runs in place of scripts/de25_conformance.py inside hil-de25-core.sh (same
command line, same JSON on stdout). AMIGA_SCENARIOS names a JSON list of
{"name", "core", "rom", "cd", "steps"}. Steps: {"wait": s, "shot": name},
{"pad": ["select", "a"], "hold": s}, {"audio": s, "label": name} and
{"live": {"total": s, "idle": s}}, which takes step lists from AMIGA_LIVE/<scenario>.
File names are relative to AMIGA_FILES, a private folder.
Everything the run stages on the kit is deleted from it again; a file that was
there before the run is left alone.
  amiga_cd32_kit.py --snapshot KIT FILE   list the kit's files, change nothing
  amiga_cd32_kit.py --clean-only KIT OUT  delete what is still ours
AMIGA_KIT_BEFORE is that list. AMIGA_GAMES collects our library entries.
"""
import argparse, array, hashlib, json, os, shlex, subprocess, sys, tarfile, time, tomllib, traceback
import urllib.error, urllib.parse, urllib.request
from pathlib import Path

PNG = b"\x89PNG\r\n\x1a\n"
PAD = {"up": 100, "down": 101, "left": 102, "right": 103, "a": 104, "b": 105, "start": 106, "select": 107}
KSSH = "/home/deano/lander-hilq/kits/kssh"
OPEN = urllib.request.build_opener(urllib.request.ProxyHandler({}))


# The kit keeps a disk's changed sectors in core-data/media/<this name>/
# (MediaDataNamespace in libmister-runtime/src/native/media_data.cpp).
def namespaces(core, game, media):
    return {hashlib.sha256("\0".join(["fes-media-data-v1", core, game, str(unit), media]).encode()).hexdigest()
            for unit in range(256)}


class Run:
    def __init__(self, a):
        self.a, self.api = a, a.api.rstrip("/")
        self.out = Path(a.out)
        self.out.mkdir(parents=True, exist_ok=True)
        self.files = Path(os.environ["AMIGA_FILES"])
        self.log, self.media, self.games, self.checks = [], {}, [], {}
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

    def install(self, name, cd=False):
        """The media ID. A CD's is the digest of the image that the CLI makes, not of the file."""
        if name not in self.media:
            path = self.files / name
            got = self.cli("core-cd-install" if cd else "core-media-install", path).get("media_id")
            if not got or not cd and got != hashlib.sha256(path.read_bytes()).hexdigest():
                raise RuntimeError(f"{name}: host answered media {got}")
            self.media[name] = got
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

    def pad(self, buttons, hold):
        self.input_session()
        for action, order in ((1, buttons), (0, buttons[::-1])):
            for b in order:
                self.req("/api/v1/session/input/event", {"event": {
                    "Player": 0, "Device": 1, "Kind": 1, "Action": action, "Code": PAD[b], "Value": 0}})
                time.sleep(0.05)
            time.sleep(hold)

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
        rom = self.install(s["rom"])
        media = ["3:cd", self.install(s["cd"], True)] if s.get("cd") else []
        with self.games_file.open("a") as f:
            for m in media[1::2] + [rom]:
                f.write(f"{self.a.core} - {m}\n")
        game = self.cli("core-entry", f"Amiga test {name}", self.a.package_id, *media)["game_id"]
        self.games.append(game)
        with self.games_file.open("a") as f:
            for m in media[1::2] + [rom]:
                f.write(f"{self.a.core} {game} {m}\n")
        self.req(f"/api/v1/library/core-entries/{urllib.parse.quote(game)}/rom",
                 {"package_id": self.a.package_id, "rom_id": rom_id, "expected_media_id": "", "media_id": rom},
                 method="PUT")
        if not launch:
            return "entry created"
        self.stop()
        t0 = time.monotonic()
        self.note(name + " launch", self.req("/api/v1/session/launch", {"game_id": game, "target": "de25"}, timeout=330))
        self.note(name + " launch seconds", round(time.monotonic() - t0, 1))
        shas, notes = set(), []
        for step in s["steps"]:
            self.step(step, name, dest, t0, shas, notes)
        session = self.req("/api/v1/session")
        self.note(name + " session at end", session)
        self.stop()
        if session.get("state") == "idle" or not shas - {""}:
            raise RuntimeError(f"no running session or no picture at the end; {notes}")
        return f"{len(shas - {''})} different pictures; " + "; ".join(notes)

    def step(self, step, name, dest, t0, shas, notes):
        time.sleep(step.get("wait", 0))
        try:
            if "shot" in step:
                sha = self.frame(dest / (step["shot"] + ".png"))
                self.note(f"{name} shot {step['shot']}", {"after": round(time.monotonic() - t0, 1), "sha": sha})
                shas.add(sha)
            if "pad" in step:  # buttons go down in order and up in reverse
                self.pad(step["pad"], step.get("hold", 0.2))
            if "audio" in step:
                seen = self.audio(step["audio"], dest, step["label"], step.get("format", "wav"))
                notes.append(f"{seen['label']} peak {seen.get('peak')}")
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
        ids = {hashlib.sha256(f.read_bytes()).hexdigest() for f in self.files.rglob("*") if f.is_file()}
        for line in self.games_file.read_text().splitlines() if self.games_file.exists() else []:
            core, game, media = line.split()
            ids |= {media} | ({game} | namespaces(core, game, media) if game != "-" else set())
        # Copies under a name of their own are found by content.
        copies = set()
        if new:
            quoted = " ".join(shlex.quote(p) for p in new)
            for line in self.on_kit(f"sha256sum {quoted} 2>/dev/null; true", 600).splitlines():
                sha, _, path = line.partition("  ")
                if sha in ids:
                    copies.add(path)
        ours = [p for p in new if p in copies or any(i in p for i in ids)]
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
            check("kit_clean", lambda: run.kit_clean(before))
    ok = all(c["ok"] for c in run.checks.values())
    print(json.dumps({"verdict": "PASS" if ok else "FAIL", "checks": run.checks, "pending": []}))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
