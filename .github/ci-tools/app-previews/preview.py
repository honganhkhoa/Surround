#!/usr/bin/env python3
"""Review, place and verify App Store preview videos on an existing editable version."""
import argparse
import fcntl
import json
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))

from bundle import DEVICES, digest, media, read, require, save, validate
from connect import CATEGORY, Connect, upload


def slot_id(key, slot):
    return f"{key}/{slot}"


def ready(target, movie, v):
    return (not v.get("issues") and v["state"] == "PREPARE_FOR_SUBMISSION" and v["frame"] == "COMPLETE"
            and v["image"] and v["category"] == CATEGORY and v["bytes"] == movie["bytes"]
            and v["poster"] == movie["poster"] and v["size"] == list(DEVICES[movie["device"]][2:])
            and v["spec"] == target["specs"][movie["device"]])


def filename(movie):
    # Distinguish retries with changed media, locales, devices and poster edits.
    stamp = movie["poster"].replace(":", "")
    return (f'{movie["locale"]}-{movie["device"]}-{movie["slot"]}-'
            f'{stamp}-{movie["sha256"]}.mp4')


def current(api, target, key):
    locale, device = key.split("/")
    return api.group(target["locales"][locale], device)


def plan_publish(api, manifest, doc, groups, receipt=None):
    target = api.target(doc, groups)
    inventory = api.library(target)
    if receipt:
        require(all(target[k] == receipt["target"][k] for k in ("app", "library")),
                "Previous verification belongs to another app or library")
    original, reuse = {}, {}
    for key, pair in groups.items():
        before = current(api, target, key)
        require(len(before) <= 2, f"{key} contains a third preview. Review manually.")
        require(all(inventory.get(p["video"]["id"]) == p["video"] for p in before),
                f"{key} contains an unknown video")
        original[key] = before
        for movie in pair:
            slot = slot_id(key, movie["slot"])
            old = receipt["slots"].get(slot) if receipt else None
            if old and old["sha256"] == movie["sha256"]:
                v = inventory.get(old["video"]["id"])
                if v == old["video"] and ready(target, movie, v):
                    reuse[slot] = v["id"]
                    continue
            require(not any(v["name"] == filename(movie) for v in inventory.values()),
                    f"{slot} already has a reservation. Resume its plan or supply the verified receipt.")
    api.guard(target)
    return dict(schemaVersion=1, target=target, manifest=str(manifest.resolve()),
                manifestSHA256=digest(manifest.read_bytes()), original=original, reuse=reuse)


def review(plan, keys):
    total_new = total_remove = total_add = 0
    for key in keys:
        before = plan["original"][key]
        keep = [plan["reuse"].get(slot_id(key, n)) for n in (1, 2)]
        retained = sum(p["video"]["id"] in keep for p in before)
        remove = len(before) - retained
        new = keep.count(None)
        add = 2 - retained
        total_new += new
        total_remove += remove
        total_add += add
        names = ", ".join(p["video"]["name"] for p in before) or "(empty)"
        print(f"{key}  {new} uploads, +{add} / -{remove} placements  was {names}")
    print(f'{plan["target"]["version"]}  {len(keys)} pairs, {total_new} uploads, '
          f'{total_add} placements to add, {total_remove} to remove. No video deletions.')


class Publisher:
    """One owner. Record intent before a write and its result before any other write."""

    def __init__(self, api, plan, groups, directory, plan_hash):
        self.api = api
        self.plan = plan
        self.target = plan["target"]
        self.groups = groups
        self.directory = directory
        self.path = directory / "journal.json"
        self.j = read(self.path) if self.path.exists() else {
            "plan": plan_hash, "groups": plan["original"].copy(), "videos": plan["reuse"].copy(),
            "pending": None, "operations": []}
        require(self.j["plan"] == plan_hash, "Journal belongs to a different plan")
        require(not self.j["pending"], f'Unresolved operation {self.j["pending"]}. Reconcile before continuing.')

    def begin(self, action, key):
        self.j["pending"] = [action, key, time.time()]
        save(self.path, self.j)

    def finish(self, result):
        self.j["operations"].append(self.j["pending"] + [result])
        self.j["pending"] = None
        save(self.path, self.j)

    def check_group(self, key):
        actual = current(self.api, self.target, key)
        require(actual == self.j["groups"][key], f"Remote preview drift for {key}")
        return actual

    def stage(self, key, movie):
        slot = slot_id(key, movie["slot"])
        if slot in self.j["videos"]:
            return
        data = media(Path(self.plan["manifest"]).parent, movie)
        name = filename(movie)
        self.api.guard(self.target)
        self.begin("reserve", slot)
        vid, ops = self.api.reserve(self.target, movie, name)
        # An interrupted PUT may already have reached Apple. Never replay blindly.
        self.j["pending"] = ["upload", slot, vid, time.time()]
        save(self.path, self.j)
        upload(data, ops)
        self.begin("commit", f"{slot} {vid}")
        self.api.commit(vid)
        self.j["videos"][slot] = vid
        self.finish(vid)
        print(f"Uploaded {slot}", flush=True)

    def desired(self, key, inventory):
        result = []
        for n, movie in enumerate(self.groups[key], 1):
            slot = slot_id(key, n)
            vid = self.j["videos"].get(slot)
            v = inventory.get(vid)
            if not v or v["state"] == "UPLOAD_COMPLETE" or (
                    v["state"] == "PREPARE_FOR_SUBMISSION" and v["frame"] in (None, "PROCESSING")):
                return None
            require(ready(self.target, movie, v), f"Unexpected video or poster for {slot}")
            if slot not in self.plan["reuse"]:
                require(v["name"] == filename(movie), f"Changed video for {slot}")
            result.append(v)
        require(result[0]["id"] != result[1]["id"], "Duplicate video IDs")
        return result

    def confirm(self, key, expected, result):
        self.j["groups"][key] = expected
        self.finish(result)
        # Wait for both Asset Library and the ordered legacy projection.
        for delay in (0, 2, 5, 10, 20, 30):
            time.sleep(delay)
            try:
                self.check_group(key)
                return
            except ValueError:
                if delay == 30:
                    raise

    def place(self, key, desired):
        locale, device = key.split("/")
        lid = self.target["locales"][locale]
        items = self.check_group(key)
        remove = [p for p in items if p["video"] not in desired]
        missing = [v for v in desired if not any(p["video"] == v for p in items)]
        # The third slot lets us attach and verify a replacement before retiring
        # the corresponding original. A resume can start with that slot occupied.
        while missing or remove:
            if len(items) == 3:
                require(remove, "No reviewed placement to retire")
                prior = remove.pop(0)
                require(prior in self.plan["original"][key], "Unreviewed placement")
                self.api.guard(self.target)
                self.check_group(key)
                self.begin("detach", f'{key} {prior["id"]}')
                self.api.detach(prior["id"])
                items = [p for p in items if p != prior]
                self.confirm(key, items, prior["id"])
            else:
                require(missing and len(items) < 3, "Unexpected preview group")
                v = missing.pop(0)
                self.api.guard(self.target)
                self.begin("attach", f'{key} {v["id"]}')
                pid = self.api.place(lid, device, v["id"])
                items = items + [dict(id=pid, video=v)]
                self.confirm(key, items, pid)
                print(f"Attached {key} {v['name']}", flush=True)
        require(len(items) == 2, "Expected two placements")
        if [p["video"] for p in items] != desired:
            ordered = sorted(items, key=lambda p: desired.index(p["video"]))
            self.api.guard(self.target)
            self.begin("order", key)
            self.api.order(lid, device, ordered)
            self.confirm(key, ordered, [p["id"] for p in ordered])

    def publish(self, keys):
        for key in keys:
            self.check_group(key)
        inventory = self.api.library(self.target)
        for key in keys:
            for movie in self.groups[key]:
                slot = slot_id(key, movie["slot"])
                if slot not in self.j["videos"]:
                    require(not any(v["name"] == filename(movie) for v in inventory.values()),
                            f"Unexpected reservation for {slot}")
                    self.stage(key, movie)
        # Apple processes independent reservations concurrently.
        pending = list(keys)
        for _ in range(60):
            inventory = self.api.library(self.target)
            for key in pending.copy():
                pair = self.desired(key, inventory)
                if pair:
                    self.place(key, pair)
                    pending.remove(key)
                    print(f"Verified {key}", flush=True)
            if not pending:
                return
            print(f"Waiting for Apple to process {len(pending)} pairs", flush=True)
            time.sleep(15)
        raise RuntimeError("Processing still pending. Resume with the same plan and journal.")

    def verify(self, keys):
        inventory = self.api.library(self.target)
        slots = {}
        for key in keys:
            desired = self.desired(key, inventory)
            items = self.check_group(key)
            require(desired and [p["video"] for p in items] == desired, f"Incomplete {key}")
            for movie, item in zip(self.groups[key], items):
                slots[slot_id(key, movie["slot"])] = dict(sha256=movie["sha256"],
                    placement=item["id"], video=item["video"])
        self.api.guard(self.target)
        receipt = dict(target=self.target, plan=self.j["plan"], slots=slots, verifiedAt=time.time())
        name = "verified.json" if len(keys) == len(self.groups) else "verified-subset.json"
        save(self.directory / name, receipt)
        print(f"Verified {len(slots)} ordered videos and posters. Receipt {self.directory / name}")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(dest="command", required=True)
    for command in ("validate", "prepare", "publish", "verify"):
        sub = commands.add_parser(command)
        if command in ("validate", "prepare"):
            sub.add_argument("--manifest", type=Path, required=True)
        else:
            sub.add_argument("--plan", type=Path, required=True)
            sub.add_argument("--locales", help="Comma-separated manifest locales, e.g. en-US,ja")
        if command == "prepare":
            sub.add_argument("--output", required=True, type=Path, help="New plan directory")
            sub.add_argument("--receipt", type=Path, help="Reuse videos from a verified receipt")
        if command == "publish":
            sub.add_argument("--confirm-version", required=True)
            sub.add_argument("--confirm-plan-sha256", required=True)
            sub.add_argument("--dry-run", action="store_true")
    args = cli.parse_args()
    if args.command in ("validate", "prepare"):
        doc, groups = validate(args.manifest)
        print(f'{doc["bundleId"]} iOS {doc["version"]}, {doc["mix"]}, {len(groups)} pairs')
        if args.command == "prepare":
            args.output.mkdir(parents=True)
            plan = plan_publish(Connect(), args.manifest, doc, groups,
                                read(args.receipt) if args.receipt else None)
            require(read(args.manifest) == doc, "Manifest changed during preparation")
            path = args.output / "plan.json"
            save(path, plan)
            review(plan, groups)
            print(path, digest(path.read_bytes()))
        return
    raw = args.plan.read_bytes()
    plan_hash = digest(raw)
    plan = json.loads(raw)
    if args.command == "publish":
        require(args.confirm_plan_sha256 == plan_hash and args.confirm_version == plan["target"]["version"],
                "Version or plan digest mismatch")
    manifest = Path(plan["manifest"])
    require(digest(manifest.read_bytes()) == plan["manifestSHA256"], "Manifest changed since preparation")
    doc, groups = validate(manifest)
    require(doc["version"] == plan["target"]["version"] and groups.keys() == plan["original"].keys(),
            "Plan scope changed")
    locales = set(args.locales.split(",")) if args.locales else set(plan["target"]["locales"])
    require(locales and locales <= set(plan["target"]["locales"]), "Unknown locale")
    keys = [k for k in groups if k.split("/")[0] in locales]
    if args.command == "publish" and args.dry_run:
        review(plan, keys)
        print("Selected", ", ".join(keys))
        return
    with (args.plan.parent / "publish.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        api = Connect()
        publisher = Publisher(api, plan, groups, args.plan.parent, plan_hash)
        require(api.target(doc, groups) == plan["target"], "App, version, locales or catalog changed")
        if args.command == "publish":
            publisher.publish(keys)
        publisher.verify(keys)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, RuntimeError) as error:
        sys.exit(str(error))
