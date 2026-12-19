# Record offline App Store previews

Run `record.py` from the Surround repository with Python 3.9+ on macOS.
Use a dedicated, booted simulator with the current **Debug** Surround app
already installed. Quit Surround and leave the simulator unlocked on a
neutral Home Screen. Raw footage includes the interval before launch.
Keep the device idle, with no other status bar overrides, until both takes
finish. The recorder does not install, boot, rotate, fold or erase devices.

| Flag | Preparation | Screenshot pixels | Displayed movie pixels |
| --- | --- | --- | --- |
| `--phone` | iPhone 17 Pro Max, upright portrait | 1320 × 2868 | 1320 × 2868 |
| `--pad` | iPad Pro 13-inch, full-screen landscape | 2752 × 2064 | 2752 × 2064 |
| `--duo` | iPhone Duo, Open, wide inner display on iOS 27.1+ | 2853 × 2007 | 2852 × 2006 |

Find UDIDs with `xcrun simctl list devices booted`. For Duo, use Device Hub
to set Open and supply the inner screen's numeric ID from
`xcrun simctl io "$DUO_UDID" enumerate`. Verify the selected display before
capturing. A Book pose has the same dimensions as Open. The fixture also
checks for an inactive fold at Home and at the end of the take.

## Example

With the active Xcode selected and package dependencies cached, build
and install on a dedicated simulator if needed. Keep build caches separate
from capture output. These examples use environment variables for existing
device identifiers, the build cache and a fresh output path.

```bash
xcodebuild build -project Surround.xcodeproj -scheme Surround \
  -configuration Debug -destination "platform=iOS Simulator,id=$PHONE_UDID" \
  -disableAutomaticPackageResolution -skipPackageUpdates \
  -derivedDataPath "$DERIVED_DATA"
xcrun simctl install "$PHONE_UDID" \
  "$DERIVED_DATA/Build/Products/Debug-iphonesimulator/Surround.app"

python3 -B .github/ci-tools/app-previews/capture/record.py \
  --output "$NEW_RAW_DIRECTORY" --locale en-US --phone "$PHONE_UDID"
```

Select one or more devices. Repeat `--locale` with App Store locale codes
listed by `--help`. For example, to record two devices and two languages in
another new directory, install the app on each device first and run

```bash
python3 -B .github/ci-tools/app-previews/capture/record.py \
  --output "$ANOTHER_NEW_DIRECTORY" --locale de-DE --locale zh-Hant \
  --pad "$PAD_UDID" --duo "$DUO_UDID" --duo-display "$INNER_SCREEN_ID"
```

The recorder uses the public release locale map and screenshot test plan for
language and region. It runs devices and locales sequentially. Each simulator
gets a temporary 9:41 status bar override, cleared on exit and handled
interrupts. Use a dedicated device because clearing removes any earlier
status bar overrides. Each launch resets the existing isolated UI-test
preferences suite. The preview fixture leaves the shared widget fixture
alone. It uses the offline service and bundled data without sign-in or an
XCTest runner. Normal launches and screenshot invocations lack the preview
arguments.

## Output and checks

The root must be new. `capture.json` identifies the selected runtimes,
models, screen sizes, Xcode version, installed app versions and binary
hashes. Each `<locale>/<phone|pad|duo>/` directory contains two raw takes.

* `intro.mov` moves from Home to New Game and starts a live 19 × 19 search.
* `play.mov` shows Indigo and Juniper, the move into Zen, the capture on
  move 18, the return to Game Detail and eight theme changes on moves 19–26.
* `intro.json` and `play.json` hold ordered cues in seconds relative to the
  host's recording-start marker. They describe app events. A rendered
  frame may follow later, especially on a cold theme switch.
* `*-source.json` records the Unix epoch, commands, simulator selection
  and encoded and displayed movie sizes. Honor the track transform on
  playback. Each take also retains app stdout, stderr and the recorder log.

The recorder rejects unexpected poses, sizes and cue order. It interrupts
only its own recorder and checks a unique launch token before signaling the
app PID. If a take fails, inspect the logs, check the simulator and use a
fresh output directory for the retry. Review the edited frames before
publishing. Raw recordings and logs may contain local simulator details.

Run the offline tests without simulator access with

```bash
python3 -B -m unittest discover -s .github/ci-tools/app-previews/capture
```
