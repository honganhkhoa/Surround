#!/usr/bin/env python3
"""Collect the five native window attachments from one offline Mac listing test."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


TEST = "CompatibilityScreenshotTests/testMacNativeListingScreenshots"
SCENES = ("01-home", "02-game", "03-analysis", "04-public-games", "05-messages")


def configuration(locale):
    path = Path(__file__).with_name("app-store-release-locales.json")
    config = json.loads(path.read_text(encoding="utf-8"))
    matches = [row["screenshotConfiguration"] for row in config["localizations"]
               if row["appStoreLocale"] == locale]
    if len(matches) != 1 or not re.fullmatch(r"[a-z]{2}-(?:[A-Z][a-z]{3}-)?[A-Z]{2}", matches[0]):
        raise ValueError(f"Unknown or ambiguous App Store locale {locale!r}")
    return matches[0]


def collect(attachments, language):
    entries = json.loads((attachments / "manifest.json").read_text(encoding="utf-8"))
    tests = [item for item in entries if item["testIdentifier"].removesuffix("()") == TEST]
    if len(tests) != 1:
        raise ValueError(f"Expected one successful {TEST} run")
    files = {}
    for entry in tests[0]["attachments"]:
        name = entry.get("suggestedHumanReadableName", "")
        if not name.startswith("mac-listing-"):
            continue
        names = [scene for scene in SCENES
                 if re.fullmatch(rf"mac-listing-{re.escape(language)}-{scene}(?:_.*)?(?:\.png)?", name)]
        filename = entry["exportedFileName"]
        if (len(names) != 1 or names[0] in files or entry.get("isAssociatedWithFailure")
                or Path(filename).name != filename or filename in ("", ".", "..")):
            raise ValueError(f"Unexpected screenshot attachment {name!r}")
        source = attachments / filename
        if source.is_symlink() or not source.is_file() or source in files.values():
            raise ValueError(f"Invalid or repeated attachment file {filename!r}")
        files[names[0]] = source
    if set(files) != set(SCENES):
        raise ValueError(f"Missing window captures for {language}: {sorted(set(SCENES) - set(files))}")
    return files


def export(bundle, root, locale):
    language = configuration(locale)
    directory = root / language
    if directory.exists() or directory.is_symlink():
        raise ValueError(f"Capture folder already exists: {directory}")
    if not bundle.is_dir() or bundle.suffix != ".xcresult" or bundle.resolve() in (root.resolve(), *root.resolve().parents):
        raise ValueError("Supply an xcresult bundle and a separate screenshot destination")
    summary = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle,
    ]))
    if summary["result"] != "Passed" or summary["passedTests"] != 1 or summary["skippedTests"] or summary["failedTests"]:
        raise ValueError("Expected a result bundle with one passing listing test and no other tests")
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root, prefix=".mac-listing-") as temp:
        stage = Path(temp) / language
        stage.mkdir()
        attachments = stage / "attachments"
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments",
                        "--path", bundle, "--output-path", attachments], check=True)
        files = collect(attachments, language)
        (stage / "mac").mkdir()
        sources = {}
        for scene in SCENES:
            source = files[scene]
            destination = stage / "mac" / (scene + ".png")
            shutil.copyfile(source, destination)
            sources[destination.name] = {
                "attachment": source.name,
                "sha256": hashlib.sha256(destination.read_bytes()).hexdigest(),
            }
        evidence = {"schemaVersion": 1, "test": TEST, "resultBundle": bundle.name,
                    "appStoreLocale": locale, "screenshotConfiguration": language, "files": sources}
        (stage / "source.json").write_text(json.dumps(evidence, indent=2) + "\n", encoding="utf-8")
        stage.rename(directory)
    return directory / "mac"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--result-bundle", required=True, type=Path)
    parser.add_argument("--screenshots-root", required=True, type=Path)
    parser.add_argument("--locale", required=True, help="App Store locale such as en-US or ja")
    args = parser.parse_args()
    try:
        print(export(args.result_bundle, args.screenshots_root, args.locale))
    except (KeyError, ValueError, TypeError, OSError, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
