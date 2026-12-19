"""Tests run with a fake library and no Apple credentials."""
import contextlib
import copy
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import preview
from test_connect import movie


class FakeLibrary:
    def __init__(self):
        self.assets = {}
        self.placements = []
        self.operations = []
        self.editable = True

    def reserve(self, target, item, name):
        ident = "video" + str(len(self.assets))
        self.assets[ident] = dict(id=ident, name=name, size=[1920, 886], spec="spec",
            category=preview.CATEGORY, frame="COMPLETE", bytes=item["bytes"], poster=item["poster"],
            state="AWAITING_UPLOAD", image=True)
        self.operations.append("reserve")
        return ident, []

    def commit(self, vid):
        self.assets[vid]["state"] = "PREPARE_FOR_SUBMISSION"
        self.operations.append("commit")

    def library(self, target):
        return copy.deepcopy(self.assets)

    def group(self, lid, device):
        return copy.deepcopy(self.placements)

    def guard(self, target):
        if not self.editable:
            raise RuntimeError("No longer editable")

    def target(self, doc, groups):
        return dict(app="app", library="lib", version="1.0", versionId="v",
                    locales={"en-US": "US"}, specs={"duo": "spec"})

    def place(self, lid, device, vid):
        if len(self.placements) >= 3:
            raise ValueError("Attempted a fourth placement")
        pid = "p-" + vid
        self.placements.append(dict(id=pid, video=self.assets[vid]))
        self.operations.append("attach")
        return pid

    def detach(self, pid):
        self.placements = [p for p in self.placements if p["id"] != pid]
        self.operations.append("detach")

    def order(self, lid, device, items):
        self.placements = items
        self.operations.append("order")


class PublicationTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.folder = Path(work.name)
        self.path = self.folder / "Music.json"
        self.api = FakeLibrary()
        self.rows = []
        for slot, frames in enumerate([780, 720], 1):
            path = self.folder / str(slot) / "Music.mp4"
            path.parent.mkdir()
            data = movie((1920, 886), frames=frames)
            path.write_bytes(data)
            self.rows.append(dict(locale="en-US", device="duo", slot=slot,
                path=str(path.relative_to(self.folder)), sha256=preview.digest(data),
                bytes=len(data), poster="00:00:01:21"))
        self.manifest = dict(schemaVersion=1, bundleId="com.honganhkhoa.Surround",
                             mix="Music", version="1.0", previews=self.rows)
        self.refresh()
        for ctx in (patch("preview.upload"), contextlib.redirect_stdout(io.StringIO())):
            ctx.__enter__()
            self.addCleanup(ctx.__exit__, None, None, None)

    def refresh(self):
        preview.save(self.path, self.manifest)
        self.doc, self.groups = preview.validate(self.path)
        self.key = "en-US/duo"

    def make(self, subdir="first", receipt=None):
        plan = preview.plan_publish(self.api, self.path, self.doc, self.groups, receipt)
        target = self.folder / subdir
        target.mkdir()
        preview.save(target / "plan.json", plan)
        return preview.Publisher(self.api, plan, self.groups, target, "reviewed")

    def originals(self):
        for i, row in enumerate(self.rows):
            vid, _ = self.api.reserve({}, row, f"centered{i}.mp4")
            self.api.commit(vid)
            self.api.place("US", "duo", vid)
        self.api.operations.clear()

    def test_change_both_then_verify_second_plan_is_noop(self):
        self.originals()
        p = self.make()
        p.publish([self.key])
        p.verify([self.key])
        self.assertEqual(self.api.operations, ["reserve", "commit"] * 2 + ["attach", "detach"] * 2)
        self.assertEqual(len(self.api.assets), 4)
        receipt = preview.read(p.directory / "verified.json")
        self.api.operations.clear()
        q = self.make("next", receipt)
        q.publish([self.key])
        self.assertEqual(self.api.operations, [])

    def test_single_change_retains_other_and_restores_order(self):
        p = self.make()
        p.publish([self.key])
        p.verify([self.key])
        receipt = preview.read(p.directory / "verified.json")
        self.rows[0]["poster"] = "00:00:10:11"
        self.refresh()
        self.api.operations.clear()
        self.make("next", receipt).publish([self.key])
        self.assertEqual(self.api.operations, ["reserve", "commit", "attach", "detach", "order"])
        self.assertEqual(self.api.placements[1]["id"], receipt["slots"][self.key + "/2"]["placement"])

    def test_resume_at_third_placement(self):
        self.originals()
        p = self.make()
        check = p.confirm
        def interruption(*args):
            check(*args)
            raise KeyboardInterrupt()
        with patch.object(p, "confirm", side_effect=interruption), self.assertRaises(KeyboardInterrupt):
            p.publish([self.key])
        self.assertEqual(len(self.api.placements), 3)
        resumed = preview.Publisher(self.api, p.plan, self.groups, p.directory, "reviewed")
        resumed.publish([self.key])
        self.assertEqual(len(self.api.placements), 2)
        self.assertEqual(self.api.operations.count("reserve"), 2)

    def test_no_replay_after_lost_reply(self):
        p = self.make()
        with patch.object(self.api, "commit", side_effect=TimeoutError), self.assertRaises(TimeoutError):
            p.publish([self.key])
        with self.assertRaisesRegex(ValueError, "Unresolved"):
            preview.Publisher(self.api, p.plan, self.groups, p.directory, "reviewed")
        self.assertEqual(self.api.operations, ["reserve"])

    def test_revision_drift_refuses_all_writes(self):
        self.originals()
        p = self.make()
        self.api.placements.reverse()
        with self.assertRaisesRegex(ValueError, "drift"):
            p.publish([self.key])
        self.assertFalse(self.api.operations)

    def test_unrelated_third_slot_blocks_planning(self):
        self.originals()
        self.api.placements.append(self.api.placements[0])
        with self.assertRaisesRegex(ValueError, "third"):
            self.make()

    def test_changed_file_blocks_reservation(self):
        p = self.make()
        (self.folder / self.rows[0]["path"]).write_bytes(b"other")
        with self.assertRaises(ValueError):
            p.publish([self.key])
        self.assertFalse(self.api.operations)

    def test_approval_and_offline_dry_run(self):
        p = self.make()
        plan = p.directory / "plan.json"
        args = ["preview.py", "publish", "--plan", str(plan), "--dry-run",
                "--confirm-version", "1.0", "--confirm-plan-sha256", "wrong"]
        with patch.object(sys, "argv", args), patch("preview.Connect", side_effect=AssertionError):
            with self.assertRaisesRegex(ValueError, "digest"):
                preview.main()
            args[-1] = preview.digest(plan.read_bytes())
            preview.main()
        self.assertFalse(p.path.exists())


if __name__ == "__main__":
    unittest.main()
