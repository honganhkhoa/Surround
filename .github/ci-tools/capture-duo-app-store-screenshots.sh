#!/usr/bin/env bash
# Captures the ten iPhone Duo App Store scenes for each locale.
set -euo pipefail

readonly script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
readonly repo_root="$(cd "${script_dir}/../.." && pwd -P)"
readonly test_plan="${repo_root}/AppStoreScreenshots.xctestplan"
readonly test_id="SurroundUITests/AppStoreScreenshotTests/testDuoAppStoreScenes"
readonly expected_slots=10
readonly status_bar_offset="$(date -j -f "%Y-%m-%d %H:%M:%S" "2007-01-09 09:41:00" "+%z")"
readonly status_bar_date_time="2007-01-09T09:41:00.000${status_bar_offset:0:3}:${status_bar_offset:3:2}"

usage() {
  cat <<'USAGE'
Capture the iPhone Duo App Store scenes, one locale at a time.

Usage:
  capture-duo-app-store-screenshots.sh --device UDID --output DIR
                                       [--locale LOCALE]... [--slots A,B]
                                       [--derived-data DIR]

  --device UDID        A booted iPhone Duo simulator shown in its own Device Hub
                       window (title beginning with the simulator's name).
  --output DIR         New directory. Each locale gets DIR/<locale>/ with raw/,
                       capture-manifest.json, host-log.jsonl and the test log.
  --locale LOCALE      AppStoreScreenshots test-plan configuration. Repeatable;
                       defaults to every configuration in the plan.
  --slots A,B          Capture only these source slots (for a retake).
  --derived-data DIR   Xcode derived data. Defaults to .build/DuoScreenshotDerivedData.

Before the first run, prepare the device once:
  - light appearance; the script pins the status bar to 9:41 itself;
  - a second Home Screen page holding only Surround's medium correspondence
    widget, left as the last page, so a left swipe from Home reaches it;
  - Accessibility access for the terminal that runs this script (Device Hub
    poses are pressed through System Events).
Captures are saved with `simctl io screenshot` at native size: 1398 x 2034 on
the outer display (Closed) and 2853 x 2007 on the inner display (Open).
USAGE
}

fail() { echo "error: $*" >&2; exit 1; }

device="" output="" slots="" derived_data="${repo_root}/.build/DuoScreenshotDerivedData"
locales=()
while (( $# > 0 )); do
  case "$1" in
    --device) device="${2:?}"; shift 2 ;;
    --output) output="${2:?}"; shift 2 ;;
    --locale) locales+=("${2:?}"); shift 2 ;;
    --slots) slots="${2:?}"; shift 2 ;;
    --derived-data) derived_data="${2:?}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 64 ;;
  esac
done
[[ -n "$device" && -n "$output" ]] || { usage >&2; exit 64; }
[[ ! -e "$output" ]] || fail "Output must not exist yet: ${output}"

# name|state|device type of the requested simulator
device_info="$(xcrun simctl list devices --json | python3 -I -c '
import json, sys
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["udid"] == sys.argv[1]:
            print(d["name"], d["state"], d.get("deviceTypeIdentifier", ""), sep="|")
' "$device")"
[[ -n "$device_info" ]] || fail "No simulator ${device}."
IFS='|' read -r device_name device_state device_type <<<"$device_info"
[[ "$device_type" == *Duo* ]] || fail "${device_name} is not an iPhone Duo (${device_type})."
[[ "$device_state" == "Booted" ]] || fail "${device_name} is ${device_state}; boot it and show it in Device Hub first."

# locale -> language|appleLocale, from the test plan
plan_locales="$(python3 -I -c '
import json, sys
for c in json.load(open(sys.argv[1]))["configurations"]:
    language, region = c["options"]["language"], c["options"]["region"]
    apple = language.replace("-", "_") if language.endswith("-" + region) else language.replace("-", "_") + "_" + region
    print(c["name"], language, apple, sep="|")
' "$test_plan")"
if (( ${#locales[@]} == 0 )); then
  while IFS='|' read -r name _ _; do locales+=("$name"); done <<<"$plan_locales"
fi
for locale in "${locales[@]}"; do
  grep -q "^${locale}|" <<<"$plan_locales" || fail "${locale} is not an AppStoreScreenshots configuration."
done

xcrun simctl status_bar "$device" override --time "$status_bar_date_time" \
  --batteryState charged --batteryLevel 100 --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4

mkdir -p "$output"
common=(-project "${repo_root}/Surround.xcodeproj" -scheme AppStoreScreenshots
  -testPlan AppStoreScreenshots -configuration Debug
  -destination "platform=iOS Simulator,id=${device}" -derivedDataPath "$derived_data")
echo "Building for ${device_name}..."
xcodebuild build-for-testing "${common[@]}" > "${output}/build.log" 2>&1 \
  || fail "Build failed; see ${output}/build.log"

failed=()
for locale in "${locales[@]}"; do
  IFS='|' read -r _ language apple_locale <<<"$(grep "^${locale}|" <<<"$plan_locales")"
  dir="${output}/${locale}"
  handshake="${dir}/handshake"
  mkdir -p "$handshake"
  python3 -I "${script_dir}/duo-capture-host.py" "$handshake" "$dir" "$device" "$device_name" "$locale" \
    > "${dir}/host-stdout.log" 2>&1 &
  host=$!
  set +e
  env TEST_RUNNER_SURROUND_DUO_HANDSHAKE_DIR="$handshake" \
    TEST_RUNNER_SURROUND_DUO_LANGUAGE="$language" \
    TEST_RUNNER_SURROUND_DUO_APPLE_LOCALE="$apple_locale" \
    TEST_RUNNER_SURROUND_DUO_SLOTS="$slots" \
    xcodebuild test-without-building "${common[@]}" -resultBundlePath "${dir}/Duo.xcresult" \
      -parallel-testing-enabled NO -test-timeouts-enabled YES \
      -default-test-execution-time-allowance 2400 -maximum-test-execution-time-allowance 2400 \
      -only-test-configuration "$locale" "-only-testing:${test_id}" > "${dir}/xcodebuild.log" 2>&1
  status=$?
  set -e
  touch "${handshake}/stop"
  wait "$host" || status=1
  captured="$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["images"]))' "${dir}/capture-manifest.json" 2>/dev/null || echo 0)"
  wanted=$expected_slots
  [[ -z "$slots" ]] || wanted="$(tr ',' '\n' <<<"$slots" | grep -c .)"
  echo "${locale}: test exit ${status}, ${captured} of ${wanted} captured"
  (( status == 0 && captured == wanted )) || failed+=("$locale")
done

(( ${#failed[@]} == 0 )) || fail "Incomplete locales: ${failed[*]}"
