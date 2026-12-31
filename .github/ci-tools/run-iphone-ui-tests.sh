#!/usr/bin/env bash

# The iPhone navigation lanes' build and their three test steps
# (.github/workflows/main.yml, iphone-navigation-ui-tests). Each test step
# runs xcodebuild under supervise-ipad-ui-test-part.py, the supervisor of the
# iPad phases in run-ipad-ui-tests.sh. So a step stops at its deadline with
# its result bundle and its evidence. The supervisor can rerun a failed
# test once within the same deadline under the conditions in TESTING.md.

set -euo pipefail

usage() {
  echo "Usage: $0 <build|navigation|game-control|activity-bar> <simulator UDID> <result label>" >&2
}

if (( $# != 3 )); then
  usage
  exit 64
fi
phase="$1"
case "$phase" in
  build|navigation|game-control|activity-bar)
    ;;
  *)
    echo "Expected phase build, navigation, game-control, or activity-bar; received: $phase" >&2
    exit 64
    ;;
esac

simulator_id="$2"
if ! [[ "$simulator_id" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
  echo "Expected a simulator UDID, received: $simulator_id" >&2
  exit 64
fi

result_label="$3"
if ! [[ "$result_label" =~ ^[[:alnum:]._-]+$ ]]; then
  echo "Expected an alphanumeric result label, received: $result_label" >&2
  exit 64
fi

if [[ -n "${RUNNER_TEMP:-}" ]]; then
  derived_data_root="$RUNNER_TEMP"
else
  derived_data_root="${TMPDIR:-/private/tmp}"
fi
derived_data_path="${derived_data_root%/}/Surround-iPhoneUITests-${simulator_id}"

readonly test_target="SurroundUITests"
# The navigation step: the compact account journey, Messages' two, a link over
# Game history, a linked game's page, which hides the tab bar while it loads and
# after its load failed, a game that stays open in its tab as a link opens
# another, the turns with a long chat open, which used to hang an iPhone, and a
# second sheet over Settings.
readonly navigation_test_cases=(
  ProfileUITests/testCompactAccountMenuPushesOwnProfileAndOpensSettings
  SurroundUITests/testMessagesNavigationIsHiddenWhenSignedOut
  SurroundUITests/testMessagesNavigationRemainsAvailableWithoutThreads
  SurroundUITests/testALinksGameTakesThePlaceOfGameHistory
  SurroundUITests/testAFailedLinkedGameGoesWithBack
  SurroundUITests/testTheGameInAnotherTabStaysOpenAfterALink
  GameContinuityUITests/testALongChatKeepsItsPlaceAcrossNativeRotation
  SupportSurroundUITests/testASheetOverSettingsKeepsItsPageWhileTheAppIsAway
)
# The game control step: the own-game freeze regression and ten journeys of
# the in-game control in a phone's bars.
readonly game_control_test_cases=(
  SurroundUITests/testCompactBottomBarKeepsActiveGamesBeforeTheModes
  SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive
  GameControlUITests/testTheControlNeverHidesAnalyzeOrChat
  GameControlUITests/testAtTheLargestTextSizeAHoldOpensThePopover
  GameControlUITests/testAHoldThatTheAppSeesLateOpensThePopover
  GameControlUITests/testTheControlOpensAfterActivitysRowLeftAWatchedGame
  GameControlUITests/testALinkClosesWhateverCoversTheWindow
  GameControlUITests/testTheControlOpensInAGameThatComesAsItsPageSlidesIn
  DemoGameUITests/testGameTakesTouchesAfterLinkOverLockedThemeDemo
  DemoGameUITests/testGameTakesTouchesAfterLinkOverHomeAppearanceDemo
  DemoGameUITests/testGameTakesTouchesAfterLinkOverHomeAllThemesDemo
)
# The Activity bar step runs this whole class.
readonly activity_bar_test_class="ActivityBarUITests"
# Validate the watched method even though the step selects the whole class.
readonly keyboard_test="${activity_bar_test_class}/testTheBarHidesWithTheKeyboard"

# xcodebuild accepts an unknown -only-testing selector and exits successfully
# after running zero tests. Every phase, the build first, keeps each selection
# tied to its Swift declarations, so a rename or a move stops the build step
# and never leaves a test step that passes empty.
require_test_class() {
  local class_name="$1" class_source="SurroundUITests/$1.swift" class_count
  class_count="$(
    grep -Ec \
      "^[[:space:]]*final[[:space:]]+class[[:space:]]+${class_name}[[:space:]]*:[[:space:]]*SurroundJourneyUITestCase[[:space:]]*\\{" \
      "$class_source" \
      || true
  )"
  if [[ "$class_count" != "1" ]]; then
    echo "Expected exactly one ${class_name} declaration in ${class_source}. Update the iPhone UI-test selection when renaming or moving it." >&2
    exit 1
  fi
}

for test_case in "${navigation_test_cases[@]}" "${game_control_test_cases[@]}" "$keyboard_test"; do
  test_class_name="${test_case%%/*}"
  test_name="${test_case#*/}"
  require_test_class "$test_class_name"
  declaration_count="$(
    grep -Ec \
      "^[[:space:]]*func[[:space:]]+${test_name}[[:space:]]*\\([[:space:]]*\\)" \
      "SurroundUITests/${test_class_name}.swift" \
      || true
  )"
  if [[ "$declaration_count" != "1" ]]; then
    echo "Expected exactly one ${test_name} declaration in SurroundUITests/${test_class_name}.swift. Update the iPhone UI-test selection when renaming or moving it." >&2
    exit 1
  fi
done

# The products are built and run without code coverage, as the iPad lanes'
# are: the build phase and every test phase share these arguments, and a
# product built with other arguments would be rebuilt.
common_arguments=(
  -scheme Surround
  -project Surround.xcodeproj
  -configuration Debug
  -destination "platform=iOS Simulator,id=${simulator_id}"
  -derivedDataPath "$derived_data_path"
  -parallel-testing-enabled NO
  -enableCodeCoverage NO
)

# CI gives the navigation step 33 minutes, the game control step 45 and the
# Activity bar step 30. The supervisor interrupts xcodebuild four minutes
# before each limit, which leaves xcodebuild the time to write its result
# bundle and the supervisor the time to keep its evidence: at most 1:45 of
# signal grace, under a minute of failure evidence, and reads of the
# simulator's log that end by two minutes past the deadline. Change these
# with the workflow's limits.
#
# Each deadline holds the step and one rerun of its longest journey at the
# slowest a hosted iOS 26 iPhone ran them: the navigation step's journeys from
# December 25 to 27, 2026, the others from November 20 to 30. The navigation
# step took up to 18 minutes with six journeys, its wait for the boot
# included, and the long chat journey up to five. The second sheet's journey
# and the one of a game that stays open in its tab came after that. They take
# half a minute and about 20 seconds on a local simulator, so up to two and a
# half minutes and two on a hosted iOS 26 iPhone, going by those six. The game
# control step took 17 minutes at the median and up to 23, and the own-game
# navigation journey nine and a half at the median and up to eleven and a
# half. With the five journeys that had joined it by then the step took 16 to
# 19 minutes from December 27 to 29. Two journeys came after that: the one of
# a hold that the app sees late, and the one of a linked game that comes as
# its page slides in. They take up to 18 and 27 seconds on a local simulator,
# so up to four minutes together on a hosted iOS 26 iPhone. The Activity bar
# step took up to 19 minutes, and its journeys about one each and up to three
# and a half.
readonly navigation_deadline_seconds=$((29 * 60))
readonly game_control_deadline_seconds=$((41 * 60))
readonly activity_bar_deadline_seconds=$((26 * 60))

# A test gets five minutes in the navigation and Activity bar steps and 15 in
# the game control step, for the own-game navigation journey.
readonly short_test_allowance_seconds=300
readonly long_test_allowance_seconds=900

# xcodebuild boots a simulator that is shut down and shuts it down again as it
# ends, so every test step would wait for a boot of its own, and after a
# failure the supervisor would have to boot the simulator once more before it
# could read its log. In a hosted run of November 30, 2026 an iOS 26 iPhone
# step reached its first test 151 to 173 seconds in, against 30 to 80 on an
# iPad lane, whose keyboard helper boots the simulator once. So each test
# phase first boots the simulator if it is shut down and waits for the boot;
# xcodebuild then finds it booted and leaves it so. The job's first test step
# waits for the one boot, as it did inside xcodebuild, and the later steps
# find it done.
#
# The build phase does not boot. A hosted runner has no processor time to
# spare for a boot beside a build: in run 46453896857 the build phase started
# the boot and built meanwhile, and the iOS 26 build, at most seven and a half
# minutes in 58 earlier jobs, was not finished at the step's 15 minutes.
#
# The wait is limited to five minutes, which the longest of 429 first boots on
# hosted iPad lanes from November 13 to 30 stayed under (297 seconds). After
# it xcodebuild waits for the boot itself, or boots the simulator for the
# step, as before.
readonly boot_wait_seconds=300

boot_simulator() {
  local started=$SECONDS boot_wait
  echo "Making sure the simulator is booted."
  xcrun simctl boot "$simulator_id" 2>/dev/null || true
  xcrun simctl bootstatus "$simulator_id" -b &
  boot_wait=$!
  while kill -0 "$boot_wait" 2>/dev/null && (( SECONDS - started < boot_wait_seconds )); do
    sleep 1
  done
  if kill -0 "$boot_wait" 2>/dev/null; then
    kill "$boot_wait" 2>/dev/null || true
    wait "$boot_wait" 2>/dev/null || true
    echo "Warning: the simulator had not finished booting after ${boot_wait_seconds} seconds; xcodebuild waits for it." >&2
  elif ! wait "$boot_wait"; then
    echo "Warning: simctl bootstatus failed; xcodebuild boots the simulator for this step." >&2
  else
    echo "The simulator is booted; the wait took $((SECONDS - started)) s."
    # On GitHub's runners only, and it warns at most. It runs beside
    # xcodebuild's start and takes nothing from the step's deadline.
    python3 .github/ci-tools/stop-simulator-push-service.py "$simulator_id" &
  fi
}

# Runs the selected tests under the supervisor into one result bundle; its
# evidence goes beside the bundle. The supervisor counts its deadline
# from its own start, so it gets what the wait for the boot left: the deadline
# stays where it was in the step.
run_supervised_tests() {
  local deadline_seconds="$1" allowance_seconds="$2" result_name="$3"
  shift 3
  local result_bundle="TestResults/SurroundUITests-${result_label}-${result_name}.xcresult"
  local supervisor_arguments=(--simulator "$simulator_id")
  # backboardd dropped the popover's touch events in this step only, on
  # December 4 and 5, 2026: the supervisor watches for drops here and samples
  # SpringBoard and the app when they come (TESTING.md).
  if [[ "$result_name" == GameControl ]]; then
    supervisor_arguments+=(--watch-dropped-events)
    if [[ "${GITHUB_ACTIONS:-}" == true && "$result_label" == iPhone-iOS26 ]]; then
      supervisor_arguments+=(--rerun-late-popover-release)
    fi
  elif [[ "$result_name" == Navigation && "${GITHUB_ACTIONS:-}" == true && "$result_label" == iPhone-iOS26 ]]; then
    supervisor_arguments+=(--watch-springboard-focus)
  elif [[ "$result_name" == ActivityBar ]]; then
    # The app launch and the supervisor follow the same checked selector.
    export TEST_RUNNER_SURROUND_UI_KEYBOARD_IDLE="${keyboard_test#*/}"
    supervisor_arguments+=(--watch-keyboard-idle "$test_target/$keyboard_test")
  fi
  mkdir -p TestResults
  boot_simulator
  python3 .github/ci-tools/supervise-ipad-ui-test-part.py \
    "${supervisor_arguments[@]}" \
    --deadline-seconds "$((deadline_seconds - SECONDS))" \
    --diagnostics "${result_bundle%.xcresult}-Diagnostics" \
    -- \
    xcodebuild test-without-building \
    "${common_arguments[@]}" \
    "$@" \
    -test-timeouts-enabled YES \
    -default-test-execution-time-allowance "$allowance_seconds" \
    -maximum-test-execution-time-allowance "$allowance_seconds" \
    -resultBundlePath "$result_bundle"
}

case "$phase" in
  build)
    echo "Building the iPhone UI-test products."
    xcodebuild build-for-testing \
      "${common_arguments[@]}" \
      "-only-testing:${test_target}"
    ;;

  navigation)
    selection_arguments=()
    for test_case in "${navigation_test_cases[@]}"; do
      selection_arguments+=("-only-testing:${test_target}/${test_case}")
    done

    echo "Running the iPhone compact account, Messages, link navigation, long chat and second sheet UI tests."
    run_supervised_tests "$navigation_deadline_seconds" "$short_test_allowance_seconds" Navigation \
      "${selection_arguments[@]}"
    ;;

  game-control)
    # In four cycles every open of the own-game navigation journey meets each
    # of the in-game control's four states once (run-ipad-ui-tests.sh); a
    # caller can still set another count.
    export TEST_RUNNER_SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES="${TEST_RUNNER_SURROUND_UI_OWN_GAME_NAVIGATION_CYCLES:-4}"
    selection_arguments=()
    for test_case in "${game_control_test_cases[@]}"; do
      selection_arguments+=("-only-testing:${test_target}/${test_case}")
    done

    echo "Running the iPhone game control and own-game freeze UI tests."
    run_supervised_tests "$game_control_deadline_seconds" "$long_test_allowance_seconds" GameControl \
      "${selection_arguments[@]}"
    ;;

  activity-bar)
    echo "Running the iPhone Activity bar and root status UI tests."
    run_supervised_tests "$activity_bar_deadline_seconds" "$short_test_allowance_seconds" ActivityBar \
      "-only-testing:${test_target}/${activity_bar_test_class}"
    ;;
esac
