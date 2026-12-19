#!/usr/bin/env python3
"""Record two offline App Store preview takes per locale and booted simulator."""
import argparse
import contextlib
import datetime
import hashlib
import json
import mmap
import os
from pathlib import Path
import plistlib
import re
import signal
import struct
import subprocess
import sys
import tempfile
import time
import uuid

TOOLS = Path(__file__).resolve().parents[2]
REPO = TOOLS.parents[1]
RELEASE = json.loads((TOOLS / "app-store-release-locales.json").read_text())
APP = RELEASE["bundleId"]
CONFIGS = {row["name"]: row["options"] for row in
           json.loads((REPO / "AppStoreScreenshots.xctestplan").read_text())["configurations"]}
LOCALES = {row["appStoreLocale"]: CONFIGS[row["screenshotConfiguration"]]
           for row in RELEASE["localizations"]}
SIZES = {"phone": (1320, 2868), "pad": (2752, 2064), "duo": (2853, 2007)}
SIMCTL = ["xcrun", "simctl"]


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n")


def simctl(*args):
    return subprocess.check_output([*SIMCTL, *args], text=True, timeout=25).strip()


def language_args(locale):
    options = LOCALES[locale]
    language = options["language"]
    region = language.split("-")[0] + "_" + options["region"]
    return ["-AppleLanguages", "(" + language + ")", "-AppleLocale", region]


def device_info(devices, udid, kind):
    for runtime, rows in devices.items():
        for device in rows:
            if device["udid"] != udid:
                continue
            if device["state"] != "Booted" or not device.get("isAvailable", True):
                raise ValueError(f"{udid} must be available and already booted")
            model = device["deviceTypeIdentifier"].split(".")[-1]
            expected = {"phone": "iPhone-", "duo": "iPhone-Duo", "pad": "iPad-"}[kind]
            if not model.startswith(expected) or (kind == "phone" and "Duo" in model):
                raise ValueError(f"{model} cannot be used as {kind}")
            return dict(udid=udid, kind=kind, runtime=runtime, model=model, name=device["name"])
    raise ValueError(f"Simulator not found: {udid}")


def installed_app(udid):
    app = Path(simctl("get_app_container", udid, APP, "app"))
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != APP or info["DTPlatformName"] != "iphonesimulator":
        raise ValueError(f"Unexpected app in {app}")
    name = info["CFBundleExecutable"]
    # Recent Debug builds have a stub executable and load the app from a dylib.
    binary = app / (name + ".debug.dylib")
    if not binary.is_file():
        binary = app / name
    with binary.open("rb") as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as image:
        if any(image.find(flag) < 0 for flag in
               [b"--surround-preview-device", b"--surround-preview-intro", b"--surround-preview-opening"]):
            raise ValueError(f"Install a current Debug build with the preview fixture on {udid}")
        digest = hashlib.sha256(image).hexdigest()
    return dict(binary=binary.name, sha256=digest, version=info["CFBundleShortVersionString"],
                build=info["CFBundleVersion"], sdk=info.get("DTSDKName"))


def verify_screen(device, folder):
    # simctl's default display can be the Duo cover. Discard the preflight
    # screenshot immediately after reading the PNG header.
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        image = Path(temp) / "screen.png"
        simctl("io", device["udid"], "screenshot", "--mask=ignored", *device["display"], str(image))
        with image.open("rb") as file:
            header = file.read(24)
    expected = SIZES[device["kind"]]
    if len(header) != 24 or header[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Could not read the simulator screenshot")
    actual = struct.unpack(">II", header[16:])
    if actual != expected:
        raise ValueError(f"{device['kind']} screen is {actual}, expected {expected}. Check orientation and display.")
    return actual


def child_atom(file, start, end, wanted):
    """Seek over media payloads when reading a simctl single-track QuickTime file."""
    while start + 8 <= end:
        file.seek(start)
        size, name = struct.unpack(">I4s", file.read(8))
        header = 8
        if size == 1:
            size, = struct.unpack(">Q", file.read(8))
            header = 16
        elif size == 0:
            size = end - start
        if size < header or start + size > end:
            raise ValueError("Invalid QuickTime atom length")
        if name == wanted:
            return start + header, start + size
        start += size
    raise ValueError(f"Missing {wanted!r} atom in recording")


def verify_movie(path, kind):
    # simctl writes sensor dimensions and a track rotation. H.264 rounds
    # the two odd dimensions of the Duo down to the nearest even pixel.
    with path.open("rb") as file:
        span = (0, path.stat().st_size)
        for atom in (b"moov", b"trak", b"tkhd"):
            span = child_atom(file, *span, atom)
        if span[1] - span[0] < 84:
            raise ValueError("Short QuickTime track header")
        file.seek(span[1] - 44)
        a, b, _, c, d, _, _, _, _, w, h = struct.unpack(">9i2I", file.read(44))
    size = ((abs(a) * w + abs(c) * h) >> 32, (abs(b) * w + abs(d) * h) >> 32)
    expected = tuple(n - n % 2 for n in SIZES[kind])
    if size != expected:
        raise ValueError(f"{path} displays at {size}, expected {expected}")
    return dict(encoded=[w >> 16, h >> 16], displayed=size, bytes=path.stat().st_size)


def timeline(mode):
    cues = ["Launch", "Home"]
    if mode == "intro":
        cues += ["Open", "Ready", "Searching"]
    else:
        cues += ["Game", "Move1", "Move2", "Zen"]
        cues += [f"Move{i}" for i in range(3, 19)]
        cues += ["Reveal"]
        for i in range(1, 9):
            cues += [f"Theme{i}", f"Move{18+i}"]
    return cues + ["End"]


def read_cues(log, epoch, mode):
    marks = {}
    expected = timeline(mode)
    # Ignore a partial line while the simulator is still writing it.
    for name, stamp in re.findall(r"\[Preview\] (\w+) (\d+\.\d+)\r?\n", log):
        value = round(float(stamp) - epoch, 5)
        if name in ("Landscape", "OtherLandscape"):  # older iPad recordings
            continue
        if not expected or expected.pop(0) != name:
            raise ValueError(f"Unexpected {mode} cue {name} after {list(marks)}")
        if value <= max(marks.values(), default=0):
            raise ValueError(f"Non-increasing {mode} timestamp at {name}")
        marks[name] = value
    return marks


def ensure_stopped(udid):
    listing = simctl("spawn", udid, "launchctl", "list")
    for line in listing.splitlines():
        fields = line.split(None, 2)
        if len(fields) == 3 and fields[0].isdigit() and re.search(
                r"(?:^|:)" + re.escape(APP) + r"(?:\[|$)", fields[2]):
            raise RuntimeError(f"Surround is already running on {udid}. Use an idle dedicated simulator.")


def owned(pid, token):
    result = subprocess.run(["ps", "-ww", "-p", str(pid), "-o", "command="],
                            capture_output=True, text=True, timeout=5)
    return result.returncode == 0 and f"--surround-preview-session {token}" in result.stdout


def stop_app(pid, token):
    # Never terminate by bundle ID. A relaunch could have changed ownership.
    if not owned(pid, token):
        raise RuntimeError(f"Cannot verify ownership of PID {pid}. Left it untouched.")
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    deadline = time.monotonic() + 8
    while owned(pid, token):
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Captured app PID {pid} has not exited")
        time.sleep(0.1)


@contextlib.contextmanager
def recorder(command, log):
    with log.open("xb") as stream:
        process = subprocess.Popen(command, stdout=stream, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            deadline = time.monotonic() + 15
            while "Recording started" not in log.read_text(errors="replace"):
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError(f"Recorder failed to start. See {log}")
                time.sleep(0.01)
            yield process
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
            try:
                process.wait(timeout=55)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                raise
        if process.returncode != 0:
            raise RuntimeError(f"Recorder exited {process.returncode}. See {log}")


def launch_app(command, udid):
    # RunningBoard can briefly return ESRCH when launching immediately after
    # the previous take exits. Keep recording so all cues share the same epoch.
    for attempt in range(2):
        result = subprocess.run(command, timeout=20, capture_output=True, text=True)
        if not result.returncode:
            return result.stdout
        if attempt or result.returncode != 3 or "No such process" not in result.stderr:
            raise RuntimeError(f"Simulator launch failed: {result.stderr}")
        time.sleep(2)
        ensure_stopped(udid)


def record(device, locale, mode, dest):
    udid, kind = device["udid"], device["kind"]
    ensure_stopped(udid)
    stdout = dest / f"{mode}-out.log"
    stderr = dest / f"{mode}-err.log"
    movie = dest / f"{mode}.mov"
    source = dest / f"{mode}-source.json"
    token = str(uuid.uuid4())
    special = (["--surround-preview-intro", "--surround-compatibility-screenshots",
                "--surround-compatibility-scene", "home"] if mode == "intro"
               else ["--surround-preview-opening"])
    command = [*SIMCTL, "launch", f"--stdout={stdout}", f"--stderr={stderr}", udid, APP,
               "--surround-ui-testing", "--surround-ui-appearance", "light",
               "--surround-ui-theme", "surroundStudio", "--surround-ui-theme-access", "supporter",
               *language_args(locale), "--surround-preview-device", kind,
               "--surround-preview-session", token, *special]
    video = [*SIMCTL, "io", udid, "recordVideo", "--codec=h264", "--mask=ignored",
             *device["display"], str(movie)]
    pid = None
    try:
        with recorder(video, dest / f"{mode}-recorder.log") as process:
            start, epoch = time.monotonic(), time.time()
            metadata = dict(epoch=epoch, code=locale, dev=udid, app=APP, command=command,
                            recorder=video, simulator=device)
            write_json(source, metadata)
            launch = launch_app(command, udid)
            match = re.search(re.escape(APP) + r": (\d+)", launch)
            if not match:
                raise RuntimeError(f"Unexpected simctl launch response: {launch}")
            pid = int(match.group(1))
            while True:
                log = stdout.read_text(errors="ignore") if stdout.exists() else ""
                marks = read_cues(log, epoch, mode)
                if "End" in marks:
                    break
                elapsed = time.monotonic() - start
                if process.poll() is not None or elapsed > (85 if mode == "play" else 35) or (
                        not marks and elapsed > 18):
                    raise RuntimeError(f"{mode} stalled after {list(marks)}. See {dest}")
                time.sleep(0.1)
    finally:
        if pid is not None:
            stop_app(pid, token)
            time.sleep(1)
    metadata["movie"] = verify_movie(movie, kind)
    write_json(source, metadata)
    write_json(dest / f"{mode}.json", marks)
    print(f"{locale} {kind} {mode} {marks['End']:.2f}s, {len(marks)} cues", flush=True)


@contextlib.contextmanager
def status_bar(udid):
    date = datetime.datetime(2007, 1, 9, 9, 41).astimezone().isoformat(timespec="milliseconds")
    try:
        simctl("status_bar", udid, "override", "--time", date, "--batteryState", "charged",
               "--batteryLevel", "100", "--wifiMode", "active", "--wifiBars", "3",
               "--cellularMode", "active", "--cellularBars", "4")
        yield
    finally:
        simctl("status_bar", udid, "clear")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="new output directory")
    parser.add_argument("--locale", choices=LOCALES, action="append", required=True, help="repeatable")
    for kind in SIZES:
        parser.add_argument("--" + kind, type=uuid.UUID, metavar="UDID")
    parser.add_argument("--duo-display", type=int, help="inner screen ID from simctl io UDID enumerate")
    args = parser.parse_args()
    selected = {k: str(v).upper() for k, v in vars(args).items() if k in SIZES and v}
    if not selected or len(set(selected.values())) != len(selected):
        parser.error("select at least one simulator, with a distinct UDID for each device")
    if bool(args.duo) != (args.duo_display is not None) or (args.duo_display or 0) < 0:
        parser.error("--duo and a nonnegative --duo-display must be supplied together")
    if len(set(args.locale)) != len(args.locale):
        parser.error("duplicate locale")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    available = json.loads(simctl("list", "devices", "--json"))["devices"]
    devices = []
    for kind, udid in selected.items():
        device = device_info(available, udid, kind)
        device["display"] = [f"--display={args.duo_display}"] if kind == "duo" else []
        ensure_stopped(udid)
        device["installation"] = installed_app(udid)
        device["screen"] = verify_screen(device, output)
        devices.append(device)
    write_json(output / "capture.json", dict(devices=devices, locales=args.locale,
               recorderSHA256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
               xcode=subprocess.check_output(["xcodebuild", "-version"], text=True).strip()))
    for device in devices:
        with status_bar(device["udid"]):
            for locale in args.locale:
                dest = output / locale / device["kind"]
                dest.mkdir(parents=True)
                for mode in ("intro", "play"):
                    record(device, locale, mode, dest)


def interrupted(*_):
    raise KeyboardInterrupt


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, interrupted)
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
    except (ValueError, RuntimeError, subprocess.SubprocessError, OSError) as error:
        sys.exit(f"Capture failed: {error}")
