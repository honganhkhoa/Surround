import hashlib
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "export-mac-screenshots.py"
spec = spec_from_file_location("mac_export", SCRIPT)
exporter = module_from_spec(spec)
spec.loader.exec_module(exporter)


class MacListingExportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bundle = self.root / "pilot.xcresult"
        self.bundle.mkdir()
        self.output = self.root / "screenshots"
        self.entries = [{
            "suggestedHumanReadableName": f"mac-listing-ja-JP-{name}_A123.png",
            "exportedFileName": f"result-{index}.png"
        } for index, name in enumerate(exporter.SCENES)]
        self.manifest = [{"testIdentifier": exporter.TEST + "()", "attachments": self.entries}]
        self.summary = {"result": "Passed", "passedTests": 1, "skippedTests": 0, "failedTests": 0}

    def stage(self, args, check):
        self.assertTrue(check)
        attachments = Path(args[args.index("--output-path") + 1])
        attachments.mkdir()
        (attachments / "manifest.json").write_text(json.dumps(self.manifest))
        for index, name in enumerate(exporter.SCENES):
            (attachments / f"result-{index}.png").write_bytes(name.encode())

    def run_export(self):
        with patch.object(exporter.subprocess, "check_output", return_value=json.dumps(self.summary)), \
                patch.object(exporter.subprocess, "run", side_effect=self.stage):
            return exporter.export(self.bundle, self.output, "ja")

    def test_preserves_attachment_bytes_and_locale_and_does_not_replace_results(self):
        self.assertEqual(exporter.configuration("zh-Hant"), "zh-Hant-TW")
        self.assertRaises(ValueError, exporter.configuration, "../ja")
        self.entries.reverse()
        result = self.run_export()
        self.assertEqual(result, self.output / "ja-JP" / "mac")
        record = json.loads((result.parent / "source.json").read_text())
        self.assertEqual(record["test"], exporter.TEST)
        self.assertEqual(record["appStoreLocale"], "ja")
        self.assertEqual(list(record["files"]), [s + ".png" for s in exporter.SCENES])
        for filename, source in record["files"].items():
            expected = (result.parent / "attachments" / source["attachment"]).read_bytes()
            self.assertEqual((result / filename).read_bytes(), expected)
            self.assertEqual(hashlib.sha256(expected).hexdigest(), source["sha256"])
        self.assertRaises(ValueError, self.run_export)

    def test_rejects_mixed_or_unsafe_records_without_partial_capture_sets(self):
        for changes in [
            {"suggestedHumanReadableName": "mac-listing-en-US-01-home.png"},
            {"suggestedHumanReadableName": self.entries[1]["suggestedHumanReadableName"]},
            {"exportedFileName": "../outside.png"},
            {"exportedFileName": self.entries[2]["exportedFileName"]},
            {"isAssociatedWithFailure": True},
        ]:
            with self.subTest(changes=changes), patch.dict(self.entries[0], changes):
                self.assertRaises(ValueError, self.run_export)
                self.assertEqual(list(self.output.iterdir()), [])

    def test_requires_the_exact_complete_successful_listing_test(self):
        for changes in [{"result": "Failed"}, {"passedTests": 2}, {"skippedTests": 1}]:
            with self.subTest(changes=changes), patch.dict(self.summary, changes):
                self.assertRaises(ValueError, self.run_export)
        with patch.dict(self.manifest[0], {"testIdentifier": "AnotherTest"}):
            self.assertRaises(ValueError, self.run_export)
        self.entries.pop()
        self.assertRaises(ValueError, self.run_export)
        self.assertEqual(list(self.output.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
