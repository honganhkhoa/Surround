"""Negative packaging checks. These use synthetic plists, never a signing identity."""

from pathlib import Path
import json
import plistlib
import subprocess
import sys
import tempfile
import unittest


TOOLS = Path(__file__).resolve().parents[1]


@unittest.skipUnless(sys.platform == "darwin", "Requires the macOS Security framework")
class CatalystBundleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(directory.cleanup)
        cls.executable = Path(directory.name) / "check-catalyst"
        subprocess.run(["xcrun", "swiftc", TOOLS / "validate-catalyst-bundle.swift",
                        "-o", cls.executable], check=True)

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.catalog = None
        self.app = Path(directory.name) / "Surround.app"
        self.widget = self.app / "Contents/PlugIns/Widget.appex"
        self.main = {
            "CFBundleIdentifier": "com.honganhkhoa.Surround",
            "CFBundleSupportedPlatforms": ["MacOSX"],
            "CFBundleVersion": "2",
            "CFBundleShortVersionString": "1.0",
            "LSMinimumSystemVersion": "26.0",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["surround"]}],
            "UIApplicationSceneManifest": {"UIApplicationSupportsMultipleScenes": True},
        }
        self.child = dict(self.main)
        self.child["CFBundleIdentifier"] += ".SurroundWidgets"
        self.child["NSExtension"] = {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}
        for product in (self.app, self.widget):
            resources = product / "Contents/Resources"
            resources.mkdir(parents=True)
            (resources / "PrivacyInfo.xcprivacy").write_bytes(
                (TOOLS.parents[1] / "Surround/PrivacyInfo.xcprivacy").read_bytes())

    def run_check(self, expected=None, channel="production", profile="build"):
        for bundle, info in ((self.app, self.main), (self.widget, self.child)):
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        command = [self.executable, channel, profile, self.app]
        if self.catalog:
            command.append(self.catalog)
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if expected is None else 1, result.stdout + result.stderr)
        if expected:
            self.assertIn(expected, result.stdout)

    def add_catalog(self):
        self.catalog = self.app.parent / "Localizable.xcstrings"
        translated = {"stringUnit": {"state": "translated", "value": "Gửi tin nhắn"}}
        self.catalog.write_text(json.dumps({"sourceLanguage": "en", "strings": {
            "Send message": {"localizations": {"vi": translated}},
            "Old": {"extractionState": "stale", "localizations": {"vi": translated}},
            "Unread": {"localizations": {"en": {"stringUnit": {"state": "new", "value": "Unread"}}}},
            "%lld games": {"localizations": {"vi": {"variations": {
                "plural": {"other": {"stringUnit": {"state": "translated", "value": "%lld ván"}}}
            }}}},
            "Range": {"localizations": {"vi": {
                "stringUnit": {"state": "translated", "value": "%#@below@"},
                "substitutions": {"below": {"argNum": 1, "formatSpecifier": "lld"}},
            }}},
        }}), encoding="utf-8")
        for bundle in (self.app, self.widget):
            folder = bundle / "Contents/Resources/vi.lproj"
            folder.mkdir()
            (folder / "Localizable.strings").write_bytes(
                plistlib.dumps({"Send message": "Gửi tin nhắn"}, fmt=plistlib.FMT_BINARY))
            (folder / "Localizable.stringsdict").write_bytes(plistlib.dumps({
                "%lld games": {"NSStringLocalizedFormatKey": "%#@value@"},
                "Range": {"NSStringLocalizedFormatKey": "%1$#@below@"},
            }))

    def test_catalog_checks_each_product_without_falling_back_to_another_language(self):
        self.add_catalog()
        self.run_check()
        root = self.widget / "Contents/Resources"
        (root / "vi.lproj").rename(root / "en.lproj")
        self.run_check("Missing vi.lproj in com.honganhkhoa.Surround.SurroundWidgets")

    def test_catalog_rejects_a_stale_translation_and_a_missing_plural(self):
        self.add_catalog()
        label = self.app / "Contents/Resources/vi.lproj/Localizable.strings"
        label.write_bytes(plistlib.dumps({"Send message": "Send message"}))
        self.run_check("vi translation of Send message")
        label.write_bytes(plistlib.dumps({"Send message": "Gửi tin nhắn"}))
        table = self.widget / "Contents/Resources/vi.lproj/Localizable.stringsdict"
        entries = plistlib.loads(table.read_bytes())
        del entries["%lld games"]
        table.write_bytes(plistlib.dumps(entries))
        self.run_check("Missing vi plural for %lld games")

    def test_production_and_beta_need_their_own_identifiers_and_schemes(self):
        self.run_check()
        self.run_check("Wrong identifier", channel="beta")
        self.main["CFBundleIdentifier"] += ".Beta"
        self.run_check("Wrong identifier", channel="beta")
        self.child["CFBundleIdentifier"] = self.main["CFBundleIdentifier"] + ".SurroundWidgets"
        self.run_check("URL scheme", channel="beta")
        self.main["CFBundleURLTypes"] = [{"CFBundleURLSchemes": ["surround-beta"]}]
        self.run_check(channel="beta")

    def test_extension_has_its_own_api_reasons(self):
        path = self.widget / "Contents/Resources/PrivacyInfo.xcprivacy"
        data = plistlib.loads(path.read_bytes())
        group = next(record for record in data["NSPrivacyAccessedAPITypes"]
                     if record["NSPrivacyAccessedAPIType"].endswith("UserDefaults"))
        group["NSPrivacyAccessedAPITypeReasons"].remove("1C8F.1")
        path.write_bytes(plistlib.dumps(data))
        self.run_check("UserDefaults reasons")

    def test_versions_and_platform_must_agree(self):
        self.child["CFBundleVersion"] = "3"
        self.run_check("CFBundleVersion")
        self.child["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
        self.run_check("Mac platform")

    def test_requires_multiscene_app_and_widget_only(self):
        self.main["UIApplicationSceneManifest"] = {}
        self.run_check("Multiple windows")
        (self.widget.parent / "Notifications.appex").mkdir()
        self.run_check("just the widget")

    def test_unsigned_plists_do_not_pass_signed_checks(self):
        self.run_check("signature", profile="development")
        self.run_check("signature", profile="distribution")


if __name__ == "__main__":
    unittest.main()
