"""Offline tests with synthetic movie headers and App Store Connect responses."""
import json
from pathlib import Path
from struct import pack
import sys
import tempfile
import unittest
from unittest.mock import Mock, call, patch

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import bundle
import connect


def box(kind, contents):
    return pack(">I4s", len(contents) + 8, kind) + contents


def movie(size=(886, 1920), frames=780, fps=30, video=b"avc1", audio=b"mp4a", version=0):
    """Build only the ISO BMFF metadata read by bundle.check_movie."""
    def track(handler, codec, entry, scale, duration, count):
        if version:
            header = b"\x01" + bytes(19) + pack(">IQ", scale, duration)
        else:
            header = bytes(12) + pack(">II", scale, duration)
        mdhd = box(b"mdhd", header + bytes(4))
        hdlr = box(b"hdlr", bytes(8) + handler + bytes(12))
        stsd = box(b"stsd", pack(">II", 0, 1) + box(codec, entry))
        stsz = box(b"stsz", pack(">III", 0, 1, count))
        return box(b"trak", box(b"mdia", mdhd + hdlr + box(b"minf", box(b"stbl", stsd + stsz))))

    visual = bytes(24) + pack(">HH", *size) + bytes(50)
    tracks = track(b"vide", video, visual, fps * 20, frames * 20, frames)
    if audio:
        sound = bytes(16) + pack(">HHII", 2, 16, 0, 48000 << 16)
        duration = frames * 48000 // fps
        tracks += track(b"soun", audio, sound, 48000, duration, (duration + 1023) // 1024)
    # An extended-size mdat before moov checks that box traversal skips its payload.
    return pack(">I4sQ", 1, b"mdat", 20) + b"demo" + box(b"moov", tracks)


class MovieTests(unittest.TestCase):
    def test_devices_durations_and_last_frame(self):
        for device, size in [("phone", (886, 1920)), ("pad", (1600, 1200)), ("duo", (1920, 886))]:
            with self.subTest(device=device):
                bundle.check_movie(movie(size, 450), device, "00:00:14:29")
                bundle.check_movie(movie(size, 900, version=1), device, "00:00:29:29")

    def test_reject_bad_movie_or_poster(self):
        for changes in [dict(size=(1920, 886)), dict(fps=24), dict(frames=449), dict(frames=901),
                        dict(video=b"hvc1"), dict(audio=None), dict(audio=b"lpcm")]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                bundle.check_movie(movie(**changes), "phone", "00:00:00:00")
        for poster in ["00:00:26:00", "00:00:01:30", "00:00:01.21", "0:00:01:00"]:
            with self.subTest(poster=poster), self.assertRaises(ValueError):
                bundle.check_movie(movie(), "phone", poster)

    def test_reject_invalid_box_bounds_and_duplicate_movies(self):
        for data in [pack(">I4s", 7, b"free"), movie()[:-1], movie() * 2]:
            with self.assertRaises(ValueError):
                bundle.check_movie(data, "phone", "00:00:00:00")


class BundleTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        root = Path(work.name)
        config = root / "config.json"
        config.write_text(json.dumps(dict(bundleId="test.app", platform="IOS",
                                          localizations=[dict(appStoreLocale="en-US")])))
        locales = patch.object(bundle, "LOCALES", config)
        locales.start()
        self.addCleanup(locales.stop)
        self.manifest = root / "previews" / "manifest.json"
        self.pair = []
        for slot, title in enumerate(["quick-match", "themes"], 1):
            raw = movie(frames=780 if slot == 1 else 720)
            name = "en-US/phone/" + title + "/Music.mp4"
            path = self.manifest.parent / name
            path.parent.mkdir(parents=True)
            path.write_bytes(raw)
            self.pair.append(dict(locale="en-US", device="phone", slot=slot, path=name,
                                  bytes=len(raw), sha256=bundle.digest(raw), poster="00:00:01:21"))

    def validate(self, rows):
        doc = dict(schemaVersion=1, bundleId="test.app", version="1.0", mix="Music", previews=rows)
        self.manifest.write_text(json.dumps(doc))
        return bundle.validate(self.manifest)[1]

    def test_two_ordered_slots(self):
        self.assertEqual(self.validate(self.pair), {"en-US/phone": self.pair})
        one, two = self.pair
        for rows in [[], [one], [two, one], [one, one], [one, dict(two, slot=True)],
                     [one, dict(two, locale="invalid")], [one, dict(two, path=one["path"])],
                     [one, dict(two, path="Stones.mp4")]]:
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                self.validate(rows)

    def test_integrity_and_path_containment(self):
        root = self.manifest.parent
        external = root.parent / "Music.mp4"
        external.write_bytes(movie())
        (root / "Music.mp4").symlink_to(external)
        for changes in [dict(bytes=1), dict(sha256="0" * 64), dict(path="../Music.mp4"),
                        dict(path=str(external)), dict(path="Music.mp4")]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                bundle.media(root, dict(self.pair[0], **changes))

    def test_alias_cannot_fill_both_slots(self):
        first = self.pair[0]
        root = self.manifest.parent
        (root / "Music.mp4").symlink_to(root / first["path"])
        for alias in ["./" + first["path"], "Music.mp4"]:
            with self.subTest(alias=alias), self.assertRaises(ValueError):
                self.validate([first, dict(first, slot=2, path=alias)])


def part(offset, **changes):
    operation = dict(method="PUT", url=f"https://files.apple.com/part/{offset}?test=1",
                     offset=offset, length=2, requestHeaders=[dict(name="Content-Type", value="video/mp4")])
    return {**operation, **changes}


class UploadTests(unittest.TestCase):
    def setUp(self):
        https = patch.object(connect.http.client, "HTTPSConnection")
        self.https = https.start()
        self.addCleanup(https.stop)
        token = patch.object(connect, "token", side_effect=AssertionError("Parts do not use JWTs"))
        token.start()
        self.addCleanup(token.stop)
        self.connection = self.https.return_value
        self.connection.getresponse.return_value.status = 204

    def test_put_exact_ranges_and_preserve_query(self):
        connect.upload(b"abcd", [part(2), part(0)])
        self.assertEqual(self.connection.request.call_args_list, [
            call("PUT", "/part/0?test=1", b"ab", {"Content-Type": "video/mp4"}),
            call("PUT", "/part/2?test=1", b"cd", {"Content-Type": "video/mp4"}),
        ])
        self.assertEqual(self.connection.close.call_count, 2)

    def test_preflight_all_parts_before_first_put(self):
        bad = [part(1), part(3), part(2, length=0), part(2, length=3), part(2, method="POST")]
        bad.extend([part(2.0), part(2, length=2.0), {"offset": 2}, {"length": 2}])
        bad.append(part(2, requestHeaders=[dict(name="X-Checksum", value="one"),
                                           dict(name="x-checksum", value="two")]))
        for url in ["http://files.apple.com/part", "https://files.apple.com.example.org/part",
                    "https://notapple.com/part", "https://user@files.apple.com/part",
                    "https://files.apple.com:8080/part", "https://files.apple.com/part#fragment"]:
            bad.append(part(2, url=url))
        for name in ["aUtHoRiZaTiOn", "Host", "Cookie", "Proxy-Authorization"]:
            bad.append(part(2, requestHeaders=[dict(name=name, value="blocked")]))
        for operations in [[], [part(0)]] + [[part(0), item] for item in bad]:
            with self.subTest(operations=operations), self.assertRaises(ValueError):
                connect.upload(b"abcd", operations)
        self.https.assert_not_called()

    def test_no_redirect_or_blind_retry(self):
        response = self.connection.getresponse.return_value
        response.status = 307
        with self.assertRaises(ValueError):
            connect.upload(b"abcd", [part(0), part(2)])
        self.connection.request.assert_called_once()
        self.connection.request.side_effect = TimeoutError("private transport details")
        with self.assertRaises(RuntimeError) as caught:
            connect.upload(b"abcd", [part(0), part(2)])
        self.assertNotIn("private transport details", str(caught.exception))
        self.assertEqual(self.connection.request.call_count, 2)
        self.assertEqual(self.connection.close.call_count, 2)


def group_pages():
    placements = dict(data=[], included=[])
    refs = []
    legacy = dict(data=[dict(attributes=dict(previewType="IPHONE_DUO"),
                             relationships=dict(appPreviews=dict(data=refs)))], included=[])
    for n in ("1", "2"):
        attr = dict(placementType="APP_PREVIEW", placementGroup="IPHONE_DUO_PROFILE", state="ACTIVE")
        video = dict(data=dict(type=connect.VIDEO, id="asset-" + n))
        placements["data"].append(dict(type=connect.PLACEMENT, id="placement-" + n,
                                       attributes=attr, relationships=dict(video=video)))
        refs.append(dict(type="appPreviews", id="legacy-" + n))
        for page, ref in [(placements, video["data"]), (legacy, refs[-1])]:
            frame = dict(state=dict(state="COMPLETE"), image=dict(templateUrl="poster", width=1920, height=886))
            attributes = dict(fileName=n + ".mp4", fileSize=100, previewFrameTimeCode="00:00:01:21",
                              previewFrameImage=frame, state="PREPARE_FOR_SUBMISSION",
                              category=connect.CATEGORY, specId="duo-test")
            if page is legacy:
                attributes["assetDeliveryState"] = dict(state="COMPLETE")
            # Included objects need not appear in placement order.
            page["included"].insert(0, dict(ref, attributes=attributes))
    return placements, legacy


class ReadbackTests(unittest.TestCase):
    def group(self, placements, legacy):
        api = connect.Connect()
        api.request = Mock(side_effect=[placements, legacy])
        return api.group("locale", "duo")

    def test_order_follows_relationships(self):
        actual = self.group(*group_pages())
        self.assertEqual([item["video"]["id"] for item in actual], ["asset-1", "asset-2"])

    def test_legacy_order_and_count_must_match(self):
        for operation in ("reverse", "pop"):
            placements, legacy = group_pages()
            refs = legacy["data"][0]["relationships"]["appPreviews"]["data"]
            getattr(refs, operation)()
            with self.subTest(operation=operation), self.assertRaises(ValueError):
                self.group(placements, legacy)

    def test_reject_legacy_drift_and_processing_issues(self):
        for field, value in [
            ("fileName", "other.mp4"), ("fileSize", 101), ("previewFrameTimeCode", "00:00:01:22"),
            ("assetDeliveryState", dict(state="PROCESSING")),
            ("assetDeliveryState", dict(state="COMPLETE", warnings=["warning"])),
            ("previewFrameImage", dict(state=dict(state="COMPLETE"), image={})),
            ("previewFrameImage", dict(state=dict(state="COMPLETE"),
                                       image=dict(templateUrl="poster", width=886, height=1920))),
        ]:
            placements, legacy = group_pages()
            legacy["included"][0]["attributes"][field] = value
            with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                self.group(placements, legacy)

    def test_reject_wrong_or_inactive_placement(self):
        for change in [dict(placementGroup="other"), dict(placementType="APP_SCREENSHOT"), dict(state="FAILED")]:
            placements, legacy = group_pages()
            placements["data"][0]["attributes"].update(change)
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.group(placements, legacy)

    def test_processing_failure_is_flagged_in_library_but_rejected_on_placement(self):
        placements, legacy = group_pages()
        videos = placements["included"]
        videos[0]["attributes"]["stateDetails"] = [{"code": "processing-failed"}]
        api = connect.Connect()
        api.request = Mock(return_value=dict(data=videos))
        library = api.library({"library": "test"})
        self.assertTrue(library["asset-2"]["issues"])
        self.assertFalse(library["asset-1"]["issues"])
        with self.assertRaises(ValueError):
            self.group(placements, legacy)

    def test_pagination_cannot_leave_the_requested_collection(self):
        for link in ["https://example.org/v1/apps", "https://" + connect.HOST + "/v1/other"]:
            api = connect.Connect()
            api.request = Mock(return_value=dict(data=[], links=dict(next=link)))
            with self.assertRaises(ValueError):
                api.rows("apps")
            api.request.assert_called_once()


if __name__ == "__main__":
    unittest.main()
