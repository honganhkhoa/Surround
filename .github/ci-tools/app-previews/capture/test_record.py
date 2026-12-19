"""Offline checks for record.py. No simulator, installed app or video tools required."""
import struct
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import record


def atom(name, payload):
    return struct.pack(">I4s", 8 + len(payload), name) + payload


class CaptureTests(unittest.TestCase):
    @patch("record.ensure_stopped")
    @patch("record.time.sleep")
    @patch("record.subprocess.run")
    def test_launch_retries_esrch_once_only_if_idle(self, run, sleep, idle):
        failed = record.subprocess.CompletedProcess([], 3, "", "No such process")
        success = record.subprocess.CompletedProcess([], 0, "app: 42", "")
        run.side_effect = [failed, success]
        self.assertEqual(record.launch_app([], "device"), "app: 42")
        idle.assert_called_once_with("device")
        run.side_effect = [failed, failed]
        with self.assertRaisesRegex(RuntimeError, "launch failed"):
            record.launch_app([], "device")
        run.side_effect = [failed]
        idle.side_effect = RuntimeError("busy")
        with self.assertRaisesRegex(RuntimeError, "busy"):
            record.launch_app([], "device")

    def test_language_and_region(self):
        for code, language, region in [
            ("en-US", "en", "en_US"), ("zh-Hant", "zh-Hant", "zh_TW"),
            ("es-MX", "es", "es_MX"), ("pt-PT", "pt-PT", "pt_PT"),
        ]:
            self.assertEqual(record.language_args(code),
                             ["-AppleLanguages", f"({language})", "-AppleLocale", region])

    def test_explicit_booted_device_and_correct_family_required(self):
        row = dict(udid="A", name="Pilot", state="Booted", deviceTypeIdentifier="type.iPhone-Duo")
        inventory = {"runtime": [row]}
        self.assertEqual(record.device_info(inventory, "A", "duo")["runtime"], "runtime")
        for udid, kind in [("B", "duo"), ("A", "phone"), ("A", "pad")]:
            with self.assertRaises(ValueError):
                record.device_info(inventory, udid, kind)
        row["state"] = "Shutdown"
        with self.assertRaises(ValueError):
            record.device_info(inventory, "A", "duo")

    def test_tracks_and_rotation(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "test.mov"
            for kind, width, height, rotate in [
                ("phone", 1320, 2868, False), ("pad", 2064, 2752, True),
                ("duo", 2006, 2852, True),
            ]:
                a, b = (0, 65536) if rotate else (65536, 0)
                transform = struct.pack(">9i2I", a, b, 0, -b, a, 0, 0, 0, 1 << 30,
                                        width << 16, height << 16)
                track = atom(b"trak", atom(b"tkhd", bytes(40) + transform))
                path.write_bytes(atom(b"mdat", b"unrelated") + atom(b"moov", track))
                self.assertEqual(record.verify_movie(path, kind)["encoded"], [width, height])
                with self.assertRaises(ValueError):
                    record.verify_movie(path, "phone" if rotate else "pad")
            path.write_bytes(b"damaged")
            with self.assertRaises(ValueError):
                record.verify_movie(path, "phone")

    def test_timeline_and_relative_seconds(self):
        for mode, count in [("intro", 6), ("play", 40)]:
            lines = [f"[Preview] {name} {i + 101}.12\n"
                     for i, name in enumerate(record.timeline(mode))]
            marks = record.read_cues("a log line\n" + "".join(lines), 100, mode)
            self.assertEqual(marks["End"], count + 0.12)
            self.assertNotIn("End", record.read_cues("".join(lines)[:-1], 100, mode))
            if mode == "play":
                self.assertLess(marks["Move18"], marks["Reveal"])
                self.assertLess(marks["Theme8"], marks["Move26"])

    def test_missing_duplicate_error_and_backwards_cues_stop_capture(self):
        for cue in ["End 3.5", "Launch 3.5", "OrientationFailed 3.5", "Home 1.0"]:
            with self.assertRaises(ValueError):
                record.read_cues(f"[Preview] Launch 2.1\n[Preview] {cue}\n", 0, "intro")

    @patch.object(record, "simctl")
    def test_busy_app_and_unrelated_widget(self, simctl):
        simctl.return_value = f"100 0 UIKitApplication:{record.APP}.Widgets[0]\n"
        record.ensure_stopped("A")
        simctl.return_value += f"101 0 UIKitApplication:{record.APP}[0]\n"
        with self.assertRaises(RuntimeError):
            record.ensure_stopped("A")

    @patch.object(record.os, "kill")
    @patch.object(record, "owned")
    def test_stop_only_verified_pid(self, owned, kill):
        owned.return_value = False
        with self.assertRaises(RuntimeError):
            record.stop_app(101, "nonce")
        kill.assert_not_called()
        owned.side_effect = [True, False]
        record.stop_app(101, "nonce")
        kill.assert_called_once_with(101, record.signal.SIGTERM)

    @patch.object(record, "simctl")
    def test_interrupt_clears_status_bar(self, simctl):
        with self.assertRaises(KeyboardInterrupt):
            with record.status_bar("A"):
                raise KeyboardInterrupt
        simctl.assert_called_with("status_bar", "A", "clear")

    @patch.object(record.subprocess, "Popen")
    def test_interrupted_recorder_is_flushed(self, popen):
        with tempfile.TemporaryDirectory() as folder:
            log = Path(folder) / "recorder.log"
            process = popen.return_value
            process.poll.return_value = None

            def launch(*args, **kwargs):
                kwargs["stdout"].write(b"Recording started\n")
                kwargs["stdout"].flush()
                return process

            popen.side_effect = launch
            with self.assertRaises(KeyboardInterrupt):
                with record.recorder(["fake"], log):
                    raise KeyboardInterrupt
            process.send_signal.assert_called_once_with(record.signal.SIGINT)
            process.wait.assert_called_once()


if __name__ == "__main__":
    unittest.main()
