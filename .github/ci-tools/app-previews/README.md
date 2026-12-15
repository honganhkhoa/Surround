# App Store preview videos

These tools record deterministic offline takes and publish a reviewed pair of
videos per selected locale and device. Screenshot, metadata and build workflows
remain independent. Use Python 3.9+ on macOS. Commands below start in the app
repository. The transport uses the system OpenSSL and Python standard library.

## Record

Follow [the capture guide](capture/README.md) for the simulator setup, launch
flags, cue files and two takes. The Debug simulator fixture needs the UI testing
flag, a preview mode and an explicit device. It uses the app's offline Home,
Quick Match and game detail flows. An Open Duo requires a verified inner display.
Keep simulator recordings, movie edits, artwork and upload records outside Git.

## Review bundle

An editor supplies one JSON manifest per soundtrack. The file paths resolve
beneath its directory. Each pair must list slot 1 then 2. A subset is allowed,
and unlisted locales and devices stay untouched. Use App Store locale codes from
[`app-store-release-locales.json`](../app-store-release-locales.json).
The two rows below illustrate the schema. Replace sample sizes and hashes with
the actual values.

```json
{
  "schemaVersion": 1,
  "bundleId": "com.honganhkhoa.Surround",
  "version": "3.0.1",
  "mix": "Music",
  "previews": [
    {"locale": "en-US", "device": "duo", "slot": 1, "path": "en-US/duo/1/Music.mp4",
     "bytes": 1, "sha256": "<64 hexadecimal digits>", "poster": "00:00:24:16"},
    {"locale": "en-US", "device": "duo", "slot": 2, "path": "en-US/duo/2/Music.mp4",
     "bytes": 1, "sha256": "<64 hexadecimal digits>", "poster": "00:00:01:21"}
  ]
}
```

The `Stones` mix uses `Stones.mp4` throughout. Local validation checks the MP4
headers, byte length, SHA-256, two-track H.264/AAC format, 30 fps timing and
poster bounds. Decoded visual and sound review belongs before publication.

| Device | Encoded pixels | Placement group | Ordered preview set |
| --- | --- | --- | --- |
| phone | 886 × 1920 | IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE | IPHONE_67 |
| pad | 1600 × 1200 | IPAD_13_PROFILE | IPAD_PRO_3GEN_129 |
| duo | 1920 × 886 | IPHONE_DUO_PROFILE | IPHONE_DUO |

## Prepare, confirm and publish

```sh
tool=.github/ci-tools/app-previews/preview.py
python3 -I -B "$tool" validate --manifest "$EXPORTS/Music.json"
```

`validate` and `publish --dry-run` are offline. Only load `ASC_KEY_ID`,
`ASC_ISSUER_ID` and `ASC_PRIVATE_KEY_PATH` into the processes that contact Apple.
Keep the team signing key outside the checkout. Use a fresh private directory
for each plan. Keep the bundle at the same path through verification.

```sh
python3 -I -B "$tool" prepare --manifest "$EXPORTS/Music.json" --output "$NEW_PLAN_DIR"
plan="$NEW_PLAN_DIR/plan.json"
```

Preparation only reads Apple. It checks the editable iOS version, the current
locale IDs and the live video catalog. It compares both views of every selected
group, refuses a third existing preview and records the exact former placements.
Review the version, original filenames, replacements, soundtrack and plan digest.
For a subsequent plan, pass `--receipt /path/to/verified.json` to prepare.
Reuse requires a matching verified local hash, Apple video identity, library,
specification, size and poster. A matching filename alone cannot authorize reuse.

Only publish the approved version and SHA-256 from preparation. Use the same
plan for a pilot, resumption and remaining locales. Omit the pilot when
unnecessary. `--locales` takes a comma-separated subset of the plan.

```sh
python3 -I -B "$tool" publish --plan "$plan" --confirm-version "$VERSION" \
  --confirm-plan-sha256 "$REVIEWED_SHA" --dry-run
python3 -I -B "$tool" publish --plan "$plan" --confirm-version "$VERSION" \
  --confirm-plan-sha256 "$REVIEWED_SHA" --locales en-US
python3 -I -B "$tool" publish --plan "$plan" --confirm-version "$VERSION" \
  --confirm-plan-sha256 "$REVIEWED_SHA"
python3 -I -B "$tool" verify --plan "$plan"
```

The publisher reserves videos, sends Apple's exact unauthenticated PUT ranges,
commits each upload, and waits for processing and posters before placement.
It verifies new placements as active and delivered before retiring reviewed
ones. Original library videos are retained. Only preview placements change on
the draft. The publisher cannot edit screenshots, change listing text or submit
for review.

Keep `plan.json`, `journal.json`, the bundle and the resulting `verified.json`
together. A partial run writes `verified-subset.json`. Verification confirms
order, IDs, delivery and posters against both Apple representations. It does
not verify public storefront playback. If processing times out, rerun the same
approved command. Conflicting live changes or an uncertain write stop execution.
Inspect live state and the journal before preparing any replacement plan.
Never delete an intent or retry an unknown reservation blindly. A prior video
can be placed again using a retained receipt and its matching source bundle.

## Offline tests

```sh
python3 -B -m unittest discover -s .github/ci-tools/app-previews
python3 -B -m unittest discover -s .github/ci-tools/app-previews/capture
```
