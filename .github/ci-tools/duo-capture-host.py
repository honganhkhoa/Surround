"""Answers the iPhone Duo App Store journey's handshake files.

Usage: duo-capture-host.py HANDSHAKE_DIR OUTPUT_DIR UDID SIMULATOR_NAME LOCALE

The UI test (AppStoreScreenshotTests.testDuoAppStoreScenes) writes
  <slot>.pose-<Closed|Open>  the host presses that pose in Device Hub, waits
                             for the display to settle and writes <slot>.pose-ok;
  <slot>.ready               the host saves the pose's native display with
                             `simctl io screenshot` and writes <slot>.captured.
A failed pose change writes no .pose-ok, so the test times out instead of
capturing the wrong pose. The host stops when HANDSHAKE_DIR/stop appears or the
test has written nothing for an hour, then writes OUTPUT_DIR/capture-manifest.json
from the last capture of each slot.
"""
import hashlib, json, os, subprocess, sys, time

DISPLAYS = {"Closed": "1", "Open": "3"}  # outer and inner display ids


def main():
    handshake, out, udid, name, locale = sys.argv[1:6]
    pose_script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "device-hub-pose.js")
    raw = os.path.join(out, "raw")
    evidence = os.path.join(out, "evidence")
    os.makedirs(raw, exist_ok=True)
    os.makedirs(evidence, exist_ok=True)
    log_path = os.path.join(out, "host-log.jsonl")
    log = open(log_path, "a")

    def note(**fields):
        fields["at"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
        log.write(json.dumps(fields) + "\n")
        log.flush()
        print(json.dumps(fields), flush=True)

    def run(command):
        result = subprocess.run(command, capture_output=True, text=True, timeout=180)
        return result.returncode, result.stdout.strip(), result.stderr.strip()

    pose_of, done, last = {}, set(), time.time()
    while not os.path.exists(os.path.join(handshake, "stop")) and time.time() - last < 3600:
        for entry in sorted(os.listdir(handshake)):
            if entry in done:
                continue
            slot, _, kind = entry.partition(".")
            if kind.startswith("pose-") and kind != "pose-ok":
                pose = kind[len("pose-"):]
                for attempt in range(3):
                    rc, stdout, stderr = run(["osascript", "-l", "JavaScript", pose_script, name, pose])
                    if rc == 0:
                        break
                    note(event="pose-retry", slot=slot, pose=pose, attempt=attempt, stderr=stderr)
                    # A closed Device Hub window comes back when the app is reopened.
                    run(["open", "-g", "-b", "com.apple.dt.Devices"])
                    time.sleep(5)
                done.add(entry)
                last = time.time()
                if rc != 0 or pose not in DISPLAYS:
                    note(event="pose-failed", slot=slot, pose=pose, stderr=stderr)
                    continue
                time.sleep(8)
                _, displays, _ = run(["xcrun", "simctl", "io", udid, "enumerate"])
                open(os.path.join(evidence, f"{slot}-pose-{pose}-enumerate.txt"), "w").write(displays)
                note(event="pose", slot=slot, pose=pose, press=stdout)
                pose_of[slot] = pose
                open(os.path.join(handshake, slot + ".pose-ok"), "w").close()
            elif kind == "ready":
                display = DISPLAYS[pose_of.get(slot, "Open")]
                png = os.path.join(raw, slot + ".png")
                command = ["xcrun", "simctl", "io", udid, "screenshot", "--type=png", "--mask=ignored",
                           "--display=" + display, png]
                rc, stdout, stderr = run(command)
                sha = hashlib.sha256(open(png, "rb").read()).hexdigest() if rc == 0 and os.path.exists(png) else None
                note(event="capture", slot=slot, pose=pose_of.get(slot), display=display, rc=rc,
                     stderr=stderr, sha256=sha)
                open(os.path.join(handshake, slot + ".captured"), "w").close()
                done.add(entry)
                last = time.time()
        time.sleep(0.5)
    note(event="stop")
    log.close()

    captures = {}
    for line in open(log_path):
        record = json.loads(line)
        if record["event"] == "capture" and record.get("sha256"):
            captures[record["slot"]] = record
    images = []
    for slot, record in sorted(captures.items()):
        png = os.path.join(raw, slot + ".png")
        if hashlib.sha256(open(png, "rb").read()).hexdigest() != record["sha256"]:
            sys.exit(f"{png} changed after capture")
        images.append({"screenshotConfiguration": locale, "slot": {"slotID": slot}, "pose": record["pose"],
                       "display": record["display"], "nativeSHA256": record["sha256"], "capturedAt": record["at"]})
    manifest = {"screenshotConfiguration": locale, "producer": "iPhone Duo handshake capture (XCTest + Device Hub + simctl io)",
                "simulator": {"udid": udid, "name": name}, "images": images}
    with open(os.path.join(out, "capture-manifest.json"), "w") as f:
        json.dump(manifest, f, indent=1)
        f.write("\n")


if __name__ == "__main__":
    main()
