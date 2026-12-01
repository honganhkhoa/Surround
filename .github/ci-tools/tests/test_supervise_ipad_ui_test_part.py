#!/usr/bin/env python3
"""Supervisor regression tests use fake xcodebuild and xcrun only, never a real simulator."""

from datetime import datetime, timedelta, timezone
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from unittest import mock

sys.dont_write_bytecode = True
SCRIPT = Path(__file__).resolve().parents[1] / "supervise-ipad-ui-test-part.py"
spec = importlib.util.spec_from_file_location("supervise_part", SCRIPT)
supervise = importlib.util.module_from_spec(spec)
spec.loader.exec_module(supervise)
UDID = "11111111-2222-3333-4444-555555555555"
CRASHED = "MessagesNavigationUITests/testInitialThreeMessageOpeningStaysAboveComposerWithoutInput()"
SELECTOR = "SurroundUITests/MessagesNavigationUITests/testInitialThreeMessageOpeningStaysAboveComposerWithoutInput"
# The failure CI run 40157450049 recorded when SimRenderServer crashed.
CRASH_SUMMARY = {
    "result": "Failed", "failedTests": 1, "passedTests": 15, "skippedTests": 6,
    "testFailures": [{
        "failureText": "Test crashed with signal term.",
        "targetName": "SurroundUITests",
        "testIdentifier": 11,
        "testIdentifierString": CRASHED,
        "testName": "testInitialThreeMessageOpeningStaysAboveComposerWithoutInput()",
    }],
}
ASSERTION_SUMMARY = {
    "result": "Failed", "failedTests": 1,
    "testFailures": [{"failureText": "XCTAssertTrue failed - Initial wide opening must leave the inbox search visible and usable.",
                      "targetName": "SurroundUITests",
                      "testIdentifierString": "MessagesNavigationUITests/testInitialTwoMessageOpeningStaysAboveComposerWithoutInput()"}],
}
QUERY_TIMED_OUT = "MessagesNavigationUITests/testMessagesSearchLoadingFailureAndRetryKeepNavigationStable()"
QUERY_SELECTOR = "SurroundUITests/MessagesNavigationUITests/testMessagesSearchLoadingFailureAndRetryKeepNavigationStable"
# The failure and console line CI run 40462251724 recorded when a UI query stalled.
QUERY_TIMEOUT_SUMMARY = {
    "result": "Failed", "failedTests": 1, "passedTests": 14, "skippedTests": 6,
    "testFailures": [{
        "failureText": "Failed to resolve query: Timed out while evaluating UI query.",
        "targetName": "SurroundUITests",
        "testIdentifierString": QUERY_TIMED_OUT,
        "testName": "testMessagesSearchLoadingFailureAndRetryKeepNavigationStable()",
    }],
}
QUERY_TIMEOUT_CONSOLE = ("Test Case '-[SurroundUITests.MessagesNavigationUITests "
                         "testMessagesSearchLoadingFailureAndRetryKeepNavigationStable]' failed (129.486 seconds).")
QUERY_TIMEOUT_STARTED = ("Test Case '-[SurroundUITests.MessagesNavigationUITests "
                         "testMessagesSearchLoadingFailureAndRetryKeepNavigationStable]' started.")
# What XCTest printed before CI run 40534450628's continuity timeout, which matched a main-thread hang.
NOT_IDLE = "    t =   124.85s App animations complete notification not received, will attempt to continue."
APP_IDLE_WAIT = "    t =    64.82s     Wait for com.honganhkhoa.Surround to idle"
SPRINGBOARD_IDLE_WAIT = "    t =     3.41s Wait for com.apple.springboard to idle"
PASSED_SUMMARY = {"result": "Passed", "failedTests": 0, "passedTests": 1, "testFailures": []}
EMPTY_SUMMARY = {"result": "Passed", "failedTests": 0, "passedTests": 0, "testFailures": []}
SIM_RENDER_REPORT = {
    "name": "SimRenderServer-2026-10-25-033542.ips",
    "header": {"app_name": "SimRenderServer", "bug_type": "309",
               "bundleID": "com.apple.CoreSimulator.SimRenderingServices.SimRenderServer"},
    "body": {"exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP"},
             "asi": {"libdispatch.dylib": ["BUG IN LIBDISPATCH: ulock_wake() failed", "Abort Cause 33"]}},
}
APP_REPORT = {"name": "Surround-2026-10-25-033542.ips",
              "header": {"app_name": "Surround", "bundleID": "com.honganhkhoa.Surround"}, "body": {}}
RECOVERY = ("Oct 25 03:35:22 host CoreSimulatorService[4878] <Warning>: Bundle "
            "com.apple.CoreSimulator.SimRenderingServices reported a critical error. "
            "Will attempt recovery strategy Reload Bundle.\n")

CANCELLED = "ActivityBarUITests/testNothingLeadsOpensActivity()"
CANCELLED_SELECTOR = "SurroundUITests/ActivityBarUITests/testNothingLeadsOpensActivity"
# What CI run 46120734124 recorded on iPadOS 18.6 when the simulator cancelled the tap on the
# Activity bar's lead: the failure, the console's lines for the test in the runner's UTC, and
# the two lines of the simulator's log, 20 s into the test and 0.18 s apart. The second
# line's destinations are shortened.
CANCELLED_TOUCH_SUMMARY = {
    "result": "Failed", "failedTests": 1, "passedTests": 15, "skippedTests": 4,
    "testFailures": [{
        "failureText": "XCTAssertTrue failed - Expected element with identifier activity.list",
        "targetName": "SurroundUITests",
        "testIdentifier": 4,
        "testIdentifierString": CANCELLED,
        "testName": "testNothingLeadsOpensActivity()",
    }],
}
CANCELLED_TOUCH_STARTED = "Test Case '-[SurroundUITests.ActivityBarUITests testNothingLeadsOpensActivity]' started."
CANCELLED_TOUCH_START_PRINTED = "    t =     0.00s Start Test at 2026-11-28 10:24:04.686"
CANCELLED_TOUCH_FAILED = ("Test Case '-[SurroundUITests.ActivityBarUITests testNothingLeadsOpensActivity]' "
                          "failed (32.738 seconds).")
CANCELLED_TOUCH_CONSOLE = [CANCELLED_TOUCH_STARTED, CANCELLED_TOUCH_START_PRINTED,
                           "    t =    19.97s     Synthesize event", CANCELLED_TOUCH_FAILED]
UNKNOWN_DIGITIZER = {
    "timestamp": "2026-11-28 10:24:24.708878+0000", "messageType": "Error",
    "eventMessage": "*** unknown digitizer <BKIOHIDService: 0x600002c3f980; serviceStatus: <unknown>; "
                    "IOHIDService: IOHIDService name: id:0x1029186e00167 primaryUsagePage:0xd primaryUsage:0x4 "
                    "transport:Recap locationID:recap-bus-0 reportInterval:0 batchInterval:0 events:1 mask:0x800; "
                    "senderID: 0x1029186E00167; displayUUID: 0x0; eventSource: builtin; primaryUsagePage: 0xD; "
                    "primaryUsage: 0x4; authenticated: YES; builtIn: YES> -- initializing now"}
DIGITIZER_GONE = {
    "timestamp": "2026-11-28 10:24:24.889695+0000", "messageType": "Default",
    "eventMessage": "cancel -- digitizer did disappear:<BKDirectTouchState: 0x600003b0e220; touchScreen; builtin; "
                    "senderID: 0x1029186E00167; contacts: contacts: [pathIndex: 2; touchIdentifier: 303; touching; "
                    "locked; destinations: ((touchStream|filterDetachedTouches); contextID: 0xCF0C5698; "
                    "clientPort: 0x670F)]; destinations: []; latentSystemGestureDestinations: ()>"}
TOUCH_LOG_NOTE = "getpwuid_r did not find a match for uid 501"
TOUCH_LOG_END = '{"count":2,"finished":1}'
CANCELLED_AT = datetime(2026, 11, 28, 10, 24, 24, 708878, tzinfo=timezone.utc).timestamp()
# A step in which the simulator crashed under one test and cancelled a touch in another.
CRASH_AND_TOUCH_SUMMARY = {
    "result": "Failed", "failedTests": 2, "passedTests": 8, "skippedTests": 0,
    "testFailures": CRASH_SUMMARY["testFailures"] + CANCELLED_TOUCH_SUMMARY["testFailures"],
}
RUNNER_RESTARTED = "Restarting after unexpected exit, crash, or test timeout; summary will include totals."
UNREAD = b"; the simulator's log was not read for a cancelled touch: "

LOST = "SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive()"
LOST_SELECTOR = "SurroundUITests/SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive"
# What CI run 46453896857 recorded on iPadOS 18.6 when XCTest's own code ended the app under a
# query that had run for 65 s: the failure, the console's lines for the test in the runner's
# UTC, and below the app's crash report.
LOST_CONNECTION_SUMMARY = {
    "result": "Failed", "failedTests": 1, "passedTests": 16, "skippedTests": 0,
    "testFailures": [{
        "failureText": "Failed to get matching snapshots: Lost connection to the application (pid 46746). "
                       "(Underlying Error: Couldn’t communicate with a helper application. Try your operation "
                       "again. If that fails, quit and relaunch the application and try again. connection to "
                       "service with pid 46746 created from an endpoint)",
        "targetName": "SurroundUITests",
        "testIdentifierString": LOST,
        "testName": "testOwnGameNavigationAndSwitchingRemainResponsive()",
    }],
}
LOST_CONNECTION_STARTED = datetime(2026, 11, 30, 18, 6, 8, 390000, tzinfo=timezone.utc).timestamp()
LOST_CONNECTION_CONSOLE = [
    "Test Case '-[SurroundUITests.SurroundUITests testOwnGameNavigationAndSwitchingRemainResponsive]' started.",
    "    t =     0.00s Start Test at 2026-11-30 18:06:08.390",
    "Test Case '-[SurroundUITests.SurroundUITests testOwnGameNavigationAndSwitchingRemainResponsive]' "
    "failed (143.451 seconds).",
]
APP_BUNDLE = ("/Users/USER/Library/Developer/CoreSimulator/Devices/E4B6DC26-41F9-4160-89BE-40D30F1ADAD8/data/"
              "Containers/Bundle/Application/B9570C3F-6224-439C-8F5D-80AFE39C0C7B/Surround.app/")
# The last exception backtrace of that report from the top: each frame's image, its symbol and
# the offset in the symbol. CI run 46019541236's on iPadOS 26.5 has the same images and symbols.
# Of its 32 frames, sixteen stand for the rest: five of XCTAutomationSupport's query frames, two
# of Foundation's predicate frames and nine under the run loop's block are left out.
XCTEST_ENDED_FRAMES = [
    ("CoreFoundation", "__exceptionPreprocess", 160),
    ("libobjc.A.dylib", "objc_exception_throw", 72),
    ("Foundation", "_userInfoForFileAndLine", 0),
    ("XCTAutomationSupport", "-[XCElementSnapshot _fetchSimpleValueForKey:].cold.2", 84),
    ("XCTAutomationSupport", "-[XCElementSnapshot _fetchSimpleValueForKey:]", 828),
    ("XCTAutomationSupport", "-[XCElementSnapshot placeholderValue]", 108),
    ("XCTAutomationSupport", "-[XCElementSnapshot identifiers]", 312),
    ("Foundation", "-[NSObject(NSKeyValueCoding) valueForKey:]", 260),
    ("Foundation", "-[NSComparisonPredicate evaluateWithObject:substitutionVariables:]", 284),
    ("XCTAutomationSupport", "-[XCTFilteringTransformerIterator nextMatch]", 88),
    ("XCTAutomationSupport", "__XCTPerformOnMainRunLoop_block_invoke", 368),
    ("CoreFoundation", "__CFRunLoopDoBlocks", 348),
    ("UIKitCore", "UIApplicationMain", 124),
    ("SwiftUI", "static App.main()", 148),
    ("Surround.debug.dylib", "static SurroundApp.$main()", 40),
    ("dyld", "start", 6076),
]
APP_FRAME = ("Surround.debug.dylib", "GameRow.accessibilityLabel.getter", 52)
# A report that Foundation's own exception starts, raised under XCTest's query for a key that a
# snapshot does not have: Foundation's frames lie where XCTest's assertion would.
UNDEFINED_KEY_FRAMES = (XCTEST_ENDED_FRAMES[:2]
                        + [("Foundation", "-[NSObject(NSKeyValueCoding) valueForUndefinedKey:]", 252)]
                        + XCTEST_ENDED_FRAMES[7:])


def touch_log(*entries):
    """The simulator's answer as `log show --style ndjson` gives it."""
    return "\n".join([TOUCH_LOG_NOTE] + [json.dumps(entry) for entry in entries] + [TOUCH_LOG_END]) + "\n"


def moved(entry, seconds=0, sender=None):
    """The same log line `seconds` later, or from another touchscreen."""
    when = datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z") + timedelta(seconds=seconds)
    message = entry["eventMessage"]
    if sender:
        message = message.replace("0x1029186E00167", sender).replace("0x1029186e00167", sender.lower())
    return dict(entry, timestamp=when.strftime("%Y-%m-%d %H:%M:%S.%f%z"), eventMessage=message)


def app_report(frames=XCTEST_ENDED_FRAMES, name="Surround-2026-11-30-180903.ips", **body):
    """The app's crash report after an uncaught exception with this backtrace, as CI's .ips gave it."""
    names = sorted({image for image, _, _ in frames})
    images = [{"name": image, "path": (APP_BUNDLE if image.startswith("Surround") else "/Volumes/VOLUME/*/") + image}
              for image in names]
    described = {"pid": 46746, "procName": "Surround", "procPath": APP_BUNDLE + "Surround",
                 "captureTime": "2026-11-30 18:08:30.4542 +0000",
                 "exception": {"type": "EXC_CRASH", "signal": "SIGABRT"}, "asi": None,
                 "lastExceptionBacktrace": [{"imageIndex": names.index(image), "symbol": symbol,
                                             "symbolLocation": offset}
                                            for image, symbol, offset in frames],
                 "usedImages": images}
    described.update(body)
    return {"name": name, "header": {"app_name": "Surround", "bundleID": "com.honganhkhoa.Surround",
                                     "bug_type": "309"}, "body": described}


# A same-group helper stands in for xcodebuild's app-launch workers: when only
# the fake's own PID is interrupted, its handler waits on the helper and the
# supervisor has to escalate, which the deadline tests reject.
FAKE_XCODEBUILD = textwrap.dedent("""\
    import json, os, signal, subprocess, sys, time
    from pathlib import Path
    arguments = sys.argv[1:]
    bundle = arguments[arguments.index("-resultBundlePath") + 1]
    rerun = bundle.endswith("-Rerun.xcresult")
    with open(os.environ["FAKE_CALLS"], "a") as calls:
        calls.write(json.dumps(arguments) + "\\n")
    scenario = json.loads(Path(os.environ["FAKE_SCENARIO"]).read_text())["rerun" if rerun else "first"]
    with open(os.environ["FAKE_PIDS"], "a") as pids:
        pids.write("%d\\n" % os.getpid())
    worker = None
    def finish(code):
        if scenario.get("simulatorStateAfter"):
            Path(os.environ["FAKE_SIM_STATE"]).write_text(scenario["simulatorStateAfter"])
        if worker is not None:
            try:
                worker.wait(timeout=10)
            except subprocess.TimeoutExpired:
                sys.exit(99)  # Only the fake's PID was interrupted.
        if "summary" in scenario:
            Path(bundle).mkdir(parents=True)
            (Path(bundle) / "summary.json").write_text(json.dumps(scenario["summary"]))
        sys.exit(code)
    if scenario.get("interruptExit") is not None:
        signal.signal(signal.SIGINT, lambda *_: finish(scenario["interruptExit"]))
        signal.signal(signal.SIGTERM, lambda *_: finish(scenario["interruptExit"] + 13))
    for name in scenario.get("ignore", []):
        signal.signal(getattr(signal, "SIG" + name), signal.SIG_IGN)
    if scenario.get("groupWorker"):
        worker = subprocess.Popen([sys.executable, "-c",
            "import pathlib, signal, sys, time\\n"
            "signal.signal(signal.SIGINT, lambda *_: (pathlib.Path(sys.argv[1]).write_text('interrupted'), sys.exit(0)))\\n"
            "pathlib.Path(sys.argv[1] + '.ready').write_text('ready')\\n"
            "time.sleep(60)\\n", os.environ["FAKE_WORKER_MARKER"]], stdout=subprocess.DEVNULL)
        while not Path(os.environ["FAKE_WORKER_MARKER"] + ".ready").exists():
            time.sleep(0.01)
    if scenario.get("inheritStdout") or scenario.get("stubbornWorker"):
        # A group member that outlives xcodebuild: it holds stdout, or ignores SIGINT.
        sleeper = subprocess.Popen(
            [sys.executable, "-c", "import signal, time; signal.signal(signal.SIGINT, signal.SIG_IGN); time.sleep(30)"],
            stdout=None if scenario.get("inheritStdout") else subprocess.DEVNULL,
            stderr=None if scenario.get("inheritStdout") else subprocess.DEVNULL)
        Path(os.environ["FAKE_SLEEPER_PID"]).write_text(str(sleeper.pid))
    print("Test Suite 'Selected tests' started", flush=True)
    for line in scenario.get("console", []):
        print(line, flush=True)
    for report in scenario.get("reports", []):
        path = Path(os.environ["FAKE_REPORTS"]) / report["name"]
        path.write_text(json.dumps(report["header"]) + "\\n" + json.dumps(report.get("body", {})) + "\\n")
    if scenario.get("coreLog"):
        with open(os.environ["FAKE_CORE_LOG"], "a") as log:
            log.write(scenario["coreLog"])
    Path(os.environ["FAKE_READY"] + (".rerun" if rerun else "")).write_text("ready")
    deadline = time.monotonic() + scenario.get("sleep", 0)
    while time.monotonic() < deadline:
        time.sleep(0.05)
    finish(scenario["exit"])
""")

FAKE_XCRUN = textwrap.dedent("""\
    #!{python}
    import json, os, sys
    from pathlib import Path
    arguments = sys.argv[1:]
    with open(os.environ["FAKE_XCRUN_CALLS"], "a") as calls:
        calls.write(json.dumps(arguments) + "\\n")
    if arguments[:4] == ["xcresulttool", "get", "test-results", "summary"]:
        summary = Path(arguments[arguments.index("--path") + 1]) / "summary.json"
        if not summary.exists():
            sys.exit("no summary")
        print(summary.read_text())
    elif arguments[:2] == ["simctl", "boot"]:
        import time
        time.sleep(float(os.environ.get("FAKE_BOOT_SECONDS", "0")))
        code = int(os.environ.get("FAKE_BOOT_EXIT", "0"))
        after = os.environ.get("FAKE_BOOT_STATE_AFTER") or ("Booted" if code == 0 else None)
        if after:
            Path(os.environ["FAKE_SIM_STATE"]).write_text(after)
        sys.exit(code)
    elif arguments[:2] == ["simctl", "bootstatus"]:
        import time
        print("Status=4, isTerminal=NO\\n\\tWaiting on System App", flush=True)
        time.sleep(float(os.environ.get("FAKE_BOOTSTATUS_SECONDS", "0")))
        sys.exit(int(os.environ.get("FAKE_BOOTSTATUS_EXIT", "0")))
    elif arguments[:2] == ["simctl", "list"]:
        # The state file holds comma-separated states, one per listing; the last one stays.
        import time
        time.sleep(float(os.environ.get("FAKE_LIST_SECONDS", "0")))
        states = Path(os.environ["FAKE_SIM_STATE"]).read_text().split(",")
        Path(os.environ["FAKE_SIM_STATE"]).write_text(",".join(states[1:] or states))
        device = {{"udid": os.environ["FAKE_UDID"].lower(), "state": states[0]}}
        print(json.dumps({{"devices": {{"com.apple.CoreSimulator.SimRuntime.iOS-26-5": [device]}}}}))
    elif arguments[:3] == ["simctl", "io", arguments[2]] and arguments[3] == "screenshot":
        Path(arguments[4]).write_bytes(b"fake screenshot")
    elif arguments[:2] == ["simctl", "spawn"] and arguments[3:5] == ["log", "show"]:
        import time
        if Path(os.environ["FAKE_SIM_STATE"]).read_text().split(",")[0] != "Booted":
            # What simctl answered in CI run 46155950355's second attempt.
            print("An error was encountered processing the command (domain=com.apple.CoreSimulator.SimError, "
                  "code=405):\\nProcess spawn via launchd failed because device is not booted.", flush=True)
            sys.exit(149)
        time.sleep(float(os.environ.get("FAKE_TOUCH_LOG_SECONDS", "0")))
        log = Path(os.environ["FAKE_TOUCH_LOG"])
        if log.exists():
            print(log.read_text(), end="", flush=True)
        sys.exit(int(os.environ.get("FAKE_TOUCH_LOG_EXIT", "0")))
    else:
        sys.exit("unexpected xcrun " + " ".join(arguments))
""").format(python=sys.executable)


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


class CommandTests(unittest.TestCase):
    COMMAND = ["xcodebuild", "test-without-building", "-scheme", "Surround",
               "-only-testing:SurroundUITests", "-skip-testing", "SurroundUITests/ProfileUITests",
               "-skip-testing:SurroundUITests/SurroundUITests/testA", "-test-timeouts-enabled", "YES",
               "-resultBundlePath", "TestResults/Main-1.xcresult"]

    def test_rerun_keeps_options_and_replaces_selection_and_bundle(self):
        rerun = supervise.rerun_command(self.COMMAND, ["SurroundUITests/A/testB"],
                                        "TestResults/Main-1-Rerun.xcresult")
        self.assertEqual(rerun, ["xcodebuild", "test-without-building", "-scheme", "Surround",
                                 "-test-timeouts-enabled", "YES",
                                 "-only-testing:SurroundUITests/A/testB",
                                 "-resultBundlePath", "TestResults/Main-1-Rerun.xcresult"])

    def test_result_bundle_must_be_single_and_named(self):
        self.assertEqual(supervise.result_bundle_of(self.COMMAND), "TestResults/Main-1.xcresult")
        self.assertEqual(supervise.rerun_bundle_of("T/Main-1.xcresult"), "T/Main-1-Rerun.xcresult")
        for command in (["xcodebuild"], ["xcodebuild", "-resultBundlePath"],
                        ["xcodebuild", "-resultBundlePath", "a.xcresult", "-resultBundlePath", "b.xcresult"],
                        ["xcodebuild", "-resultBundlePath", "a.bundle"]):
            with self.assertRaises(ValueError):
                supervise.result_bundle_of(command)


class DecisionTests(unittest.TestCase):
    ATTEMPT = {"externalSignal": None, "stoppedAtDeadline": False,
               "consoleMarkers": {"executionTimeAllowanceFailures": 0}}

    def decide(self, summary=CRASH_SUMMARY, reports=("SimRenderServer",), recovered=False,
               remaining=1200, attempt=None):
        return supervise.rerun_decision(attempt or self.ATTEMPT, summary, None,
                                        [{"process": name, "bundleID": None} for name in reports],
                                        recovered, remaining, 300)

    def test_ci_crash_with_sim_render_report_reruns_only_that_test(self):
        self.assertEqual(self.decide(), ([SELECTOR], None))
        self.assertEqual(self.decide(reports=(), recovered=True), ([SELECTOR], None))

    def test_assertions_mixed_or_unidentified_failures_never_rerun(self):
        mixed = dict(CRASH_SUMMARY, failedTests=2,
                     testFailures=CRASH_SUMMARY["testFailures"] + ASSERTION_SUMMARY["testFailures"])
        unidentified = dict(CRASH_SUMMARY, testFailures=[{"failureText": "Test crashed with signal term."}])
        canceled = dict(CRASH_SUMMARY, testFailures=[dict(CRASH_SUMMARY["testFailures"][0],
                                                          failureText="Testing was canceled")])
        quoted = dict(CRASH_SUMMARY, testFailures=[dict(CRASH_SUMMARY["testFailures"][0],
                                                        failureText="XCTAssertTrue failed - Test crashed with signal term.")])
        for summary in (ASSERTION_SUMMARY, mixed, unidentified, canceled, quoted, PASSED_SUMMARY):
            tests, reason = self.decide(summary=summary)
            self.assertIsNone(tests)
            self.assertTrue(reason)

    def test_other_signals_counts_and_limits_never_rerun(self):
        segv = dict(CRASH_SUMMARY, testFailures=[dict(CRASH_SUMMARY["testFailures"][0],
                                                      failureText="Test crashed with signal segv.")])
        uncounted = dict(CRASH_SUMMARY, failedTests=2)
        many = dict(CRASH_SUMMARY, failedTests=4, testFailures=[
            dict(CRASH_SUMMARY["testFailures"][0], testIdentifierString="A/test{}()".format(index))
            for index in range(4)])
        for summary in (segv, uncounted, many):
            self.assertIsNone(self.decide(summary=summary)[0])
        killed = dict(CRASH_SUMMARY, testFailures=[dict(CRASH_SUMMARY["testFailures"][0],
                                                        failureText="Test crashed with signal kill.")])
        self.assertEqual(self.decide(summary=killed)[0], [SELECTOR])

    def test_evidence_app_crashes_timeouts_time_and_interruptions_gate_the_rerun(self):
        self.assertIn("no SimRenderServer", self.decide(reports=("ReportCrash", "backboardd"))[1])
        self.assertIn("Surround", self.decide(reports=("SimRenderServer", "Surround"))[1])
        self.assertIn("SurroundUITests-Runner", self.decide(reports=("SurroundUITests-Runner",), recovered=True)[1])
        by_bundle = supervise.rerun_decision(
            self.ATTEMPT, CRASH_SUMMARY, None,
            [{"process": "SimRenderServer", "bundleID": None},
             {"process": "Renamed", "bundleID": "com.honganhkhoa.Surround"}], False, 1200, 300)
        self.assertIn("tested process", by_bundle[1])
        timed_out = dict(self.ATTEMPT, consoleMarkers={"executionTimeAllowanceFailures": 1})
        self.assertIn("execution time allowance", self.decide(attempt=timed_out)[1])
        self.assertIn("remain", self.decide(remaining=120)[1])
        self.assertIn("deadline", self.decide(attempt=dict(self.ATTEMPT, stoppedAtDeadline=True))[1])
        self.assertIn("interrupted", self.decide(attempt=dict(self.ATTEMPT, externalSignal=15))[1])
        self.assertIn("could not be read", supervise.rerun_decision(
            self.ATTEMPT, None, "no result bundle", [], True, 1200, 300)[1])


    def query_timeout(self, text, identifier=QUERY_TIMED_OUT):
        return dict(QUERY_TIMEOUT_SUMMARY, testFailures=[dict(QUERY_TIMEOUT_SUMMARY["testFailures"][0],
                                                              failureText=text, testIdentifierString=identifier)])

    def test_query_timeouts_rerun_without_crash_evidence_in_their_measured_time(self):
        timed = dict(self.ATTEMPT, failedTestSeconds={QUERY_SELECTOR: 129.486})
        for text in ("Failed to resolve query: Timed out while evaluating UI query.",
                     "Failed to get matching snapshots: Timed out while evaluating UI query.",
                     "Failed to get matching snapshot: Timed out while evaluating UI query."):
            self.assertEqual(self.decide(summary=self.query_timeout(text), reports=(), attempt=timed),
                             ([QUERY_SELECTOR], None))
        # CI's run had 239 s left: enough for xcodebuild's overhead and the 129-s test, not the 300-s floor.
        self.assertEqual(self.decide(summary=QUERY_TIMEOUT_SUMMARY, reports=(), remaining=239, attempt=timed),
                         ([QUERY_SELECTOR], None))
        tests, reason = self.decide(summary=QUERY_TIMEOUT_SUMMARY, reports=(), remaining=220, attempt=timed)
        self.assertIsNone(tests)
        self.assertIn("the rerun needs 229 s", reason)
        # Without a measured duration it needs the floor.
        self.assertIn("needs 300 s", self.decide(summary=QUERY_TIMEOUT_SUMMARY, reports=(), remaining=239)[1])
        self.assertEqual(self.decide(summary=QUERY_TIMEOUT_SUMMARY, reports=(), remaining=300)[0],
                         [QUERY_SELECTOR])

    def test_a_query_timeout_after_the_app_did_not_go_idle_never_reruns(self):
        not_idle = dict(self.ATTEMPT, failedTestSeconds={QUERY_SELECTOR: 129.486},
                        appNotIdle={QUERY_SELECTOR: "App animations complete notification not received"})
        tests, reason = self.decide(summary=QUERY_TIMEOUT_SUMMARY, reports=(), attempt=not_idle)
        self.assertIsNone(tests)
        self.assertIn("did not go idle before " + QUERY_SELECTOR + " failed", reason)
        # A crashed test is not held to it: a dead render server stops animations too.
        crashed = dict(self.ATTEMPT, appNotIdle={SELECTOR: "App animations complete notification not received"})
        self.assertEqual(self.decide(attempt=crashed), ([SELECTOR], None))

    def test_app_hangs_and_quoted_timeouts_never_rerun(self):
        for text in ("Failed to get matching snapshots: Unable to perform work on main run loop, "
                     "process main thread busy for 30.0s",
                     "XCTAssertTrue failed - Failed to resolve query: Timed out while evaluating UI query.",
                     "Failed to resolve query: Timed out while evaluating UI query. Retrying"):
            tests, reason = self.decide(summary=self.query_timeout(text), reports=())
            self.assertIsNone(tests, text)
            self.assertIn("failed with", reason)

    def test_query_timeouts_keep_the_other_gates(self):
        self.assertIn("Surround", self.decide(summary=QUERY_TIMEOUT_SUMMARY, reports=("Surround",))[1])
        timed_out = dict(self.ATTEMPT, consoleMarkers={"executionTimeAllowanceFailures": 1})
        self.assertIn("execution time allowance",
                      self.decide(summary=QUERY_TIMEOUT_SUMMARY, reports=(), attempt=timed_out)[1])
        mixed = dict(QUERY_TIMEOUT_SUMMARY, failedTests=2,
                     testFailures=QUERY_TIMEOUT_SUMMARY["testFailures"] + ASSERTION_SUMMARY["testFailures"])
        self.assertIn("XCTAssertTrue failed", self.decide(summary=mixed, reports=())[1])
        many = dict(QUERY_TIMEOUT_SUMMARY, failedTests=4, testFailures=[
            dict(QUERY_TIMEOUT_SUMMARY["testFailures"][0], testIdentifierString="A/test{}()".format(index))
            for index in range(4)])
        self.assertIn("more than the 3", self.decide(summary=many, reports=())[1])

    def test_a_crash_beside_a_query_timeout_still_needs_crash_evidence_and_the_floor(self):
        both = dict(CRASH_SUMMARY, failedTests=2,
                    testFailures=CRASH_SUMMARY["testFailures"] + QUERY_TIMEOUT_SUMMARY["testFailures"])
        self.assertIn("no SimRenderServer", self.decide(summary=both, reports=())[1])
        timed = dict(self.ATTEMPT, failedTestSeconds={QUERY_SELECTOR: 129.486, SELECTOR: 20})
        self.assertEqual(self.decide(summary=both, attempt=timed), (sorted([SELECTOR, QUERY_SELECTOR]), None))
        self.assertIn("needs 300 s", self.decide(summary=both, attempt=timed, remaining=299)[1])
        # The crashed test's duration is cut short; the floor stands in for it.
        long = dict(self.ATTEMPT, failedTestSeconds={QUERY_SELECTOR: 400, SELECTOR: 20})
        self.assertIn("needs 500 s", self.decide(summary=both, attempt=long, remaining=450)[1])
        self.assertIn("needs 300 s", self.decide(remaining=299, attempt=long)[1])

    def cancelled(self, summary=CANCELLED_TOUCH_SUMMARY, cancelled=(CANCELLED_SELECTOR,), reports=(),
                  remaining=1200, attempt=None, unread=None):
        attempt = attempt or dict(self.ATTEMPT, failedTestSeconds={CANCELLED_SELECTOR: 32.738})
        return supervise.rerun_decision(attempt, summary, None,
                                        [{"process": name, "bundleID": None} for name in reports],
                                        False, remaining, 300, cancelled, unread)

    def test_a_log_that_was_not_read_ends_the_reason_of_the_failure_it_could_have_explained(self):
        unread = supervise.UNREAD_TOUCH_LOG + "simctl spawn exited 149"
        tests, reason = self.cancelled(cancelled=(), unread=unread)
        self.assertIsNone(tests)
        self.assertEqual(reason, CANCELLED + " failed with: XCTAssertTrue failed - Expected element with identifier "
                                             "activity.list; the simulator's log was not read for a cancelled touch: "
                                             "simctl spawn exited 149")
        # Only that reason: another gate's says nothing of the log, and a rerun needs no excuse.
        self.assertEqual(self.cancelled(unread=unread), ([CANCELLED_SELECTOR], None))
        self.assertEqual(self.cancelled(reports=("Surround",), unread=unread)[1],
                         "a crash report names the tested process Surround")
        self.assertEqual(self.decide(remaining=120), supervise.rerun_decision(
            self.ATTEMPT, CRASH_SUMMARY, None, [{"process": "SimRenderServer", "bundleID": None}],
            False, 120, 300, (), unread))

    def test_an_assertion_reruns_only_in_a_test_whose_touch_the_simulator_cancelled(self):
        self.assertEqual(self.cancelled(), ([CANCELLED_SELECTOR], None))
        # CI's test ran 33 s before it failed: xcodebuild's overhead and that, not the 300-s floor.
        self.assertEqual(self.cancelled(remaining=133), ([CANCELLED_SELECTOR], None))
        self.assertIn("the rerun needs 133 s", self.cancelled(remaining=132)[1])
        for cancelled in ((), (QUERY_SELECTOR,)):
            tests, reason = self.cancelled(cancelled=cancelled)
            self.assertIsNone(tests)
            self.assertIn(CANCELLED + " failed with: XCTAssertTrue failed - Expected element", reason)
        # Every failure of that test counts, and none of another test.
        twice = dict(CANCELLED_TOUCH_SUMMARY, testFailures=CANCELLED_TOUCH_SUMMARY["testFailures"] * 2)
        self.assertEqual(self.cancelled(summary=twice), ([CANCELLED_SELECTOR], None))
        beside = dict(CANCELLED_TOUCH_SUMMARY, failedTests=2,
                      testFailures=CANCELLED_TOUCH_SUMMARY["testFailures"] + ASSERTION_SUMMARY["testFailures"])
        self.assertIn("testInitialTwoMessageOpening", self.cancelled(summary=beside)[1])

    def test_a_cancelled_touch_keeps_the_other_gates(self):
        self.assertIn("Surround", self.cancelled(reports=("Surround",))[1])
        timed_out = dict(self.ATTEMPT, consoleMarkers={"executionTimeAllowanceFailures": 1})
        self.assertIn("execution time allowance", self.cancelled(attempt=timed_out)[1])
        self.assertIn("deadline", self.cancelled(attempt=dict(self.ATTEMPT, stoppedAtDeadline=True))[1])
        many = dict(CANCELLED_TOUCH_SUMMARY, failedTests=4, testFailures=[
            dict(CANCELLED_TOUCH_SUMMARY["testFailures"][0], testIdentifierString="A/test{}()".format(index))
            for index in range(4)])
        selectors = ["SurroundUITests/A/test{}".format(index) for index in range(4)]
        self.assertIn("more than the 3", self.cancelled(summary=many, cancelled=selectors)[1])
        # Beside a query timeout each test keeps its own gate, and both run again.
        both = dict(CANCELLED_TOUCH_SUMMARY, failedTests=2,
                    testFailures=CANCELLED_TOUCH_SUMMARY["testFailures"] + QUERY_TIMEOUT_SUMMARY["testFailures"])
        timed = dict(self.ATTEMPT, failedTestSeconds={CANCELLED_SELECTOR: 32.738, QUERY_SELECTOR: 129.486})
        self.assertEqual(self.cancelled(summary=both, attempt=timed),
                         (sorted([CANCELLED_SELECTOR, QUERY_SELECTOR]), None))
        self.assertIn("the rerun needs 262 s", self.cancelled(summary=both, attempt=timed, remaining=261)[1])
        hung = dict(timed, appNotIdle={QUERY_SELECTOR: "App animations complete notification not received"})
        self.assertIn("did not go idle", self.cancelled(summary=both, attempt=hung)[1])
        # A cancelled touch asks nothing of the app's idle waits or of the render server.
        self.assertEqual(self.cancelled(attempt=dict(
            self.ATTEMPT, failedTestSeconds={CANCELLED_SELECTOR: 32.738},
            appNotIdle={CANCELLED_SELECTOR: "App animations complete notification not received"})),
            ([CANCELLED_SELECTOR], None))
        # Beside a crash the crash still needs its evidence and the floor.
        crashed = dict(CANCELLED_TOUCH_SUMMARY, failedTests=2,
                       testFailures=CANCELLED_TOUCH_SUMMARY["testFailures"] + CRASH_SUMMARY["testFailures"])
        self.assertIn("no SimRenderServer", self.cancelled(summary=crashed)[1])
        self.assertIn("needs 300 s", self.cancelled(summary=crashed, reports=("SimRenderServer",), remaining=299)[1])

    # The app's crash report of CI run 46453896857, as the supervisor describes it.
    ENDED = {"process": "Surround", "bundleID": "com.honganhkhoa.Surround", "pid": 46746,
             "capturedAt": "2026-11-30 18:08:30.4542 +0000", "raisedByXCTest": True}
    NOT_ON_A_QUERY = ("a crash report names the tested process Surround: XCTest's own code ended it, "
                      "but not during a test that failed on a UI query")

    def lost(self, summary=LOST_CONNECTION_SUMMARY, reports=None, remaining=1802, attempt=None):
        attempt = attempt or dict(self.ATTEMPT, failedTestSeconds={LOST_SELECTOR: 143.451},
                                  failedTestStarts={LOST_SELECTOR: LOST_CONNECTION_STARTED})
        return supervise.rerun_decision(attempt, summary, None, [self.ENDED] if reports is None else reports,
                                        False, remaining, 300)

    def lost_text(self, text):
        return dict(LOST_CONNECTION_SUMMARY, testFailures=[dict(LOST_CONNECTION_SUMMARY["testFailures"][0],
                                                                failureText=text)])

    def test_a_lost_connection_reruns_beside_the_report_of_xctest_ending_that_process(self):
        self.assertEqual(self.lost(), ([LOST_SELECTOR], None))
        # CI's test ran 143 s before it failed: xcodebuild's overhead and that, not the 300-s floor.
        self.assertEqual(self.lost(remaining=244), ([LOST_SELECTOR], None))
        self.assertIn("the rerun needs 243 s", self.lost(remaining=243)[1])
        # The pid ties the report to the failure, whenever the report was captured.
        self.assertEqual(self.lost(reports=[dict(self.ENDED, capturedAt=None)]), ([LOST_SELECTOR], None))
        for text in ("Failed to get matching snapshot: Lost connection to the application (pid 46746).",
                     "Failed to resolve query: Lost connection to the application (pid 46746). (Underlying Error: "
                     "Couldn’t communicate with a helper application.)"):
            self.assertEqual(self.lost(summary=self.lost_text(text)), ([LOST_SELECTOR], None), text)

    def test_a_lost_connection_without_such_a_report_never_reruns(self):
        unexplained = (LOST_SELECTOR + " lost its connection to the application (pid 46746), and no crash report "
                       "shows XCTest's own code ending that process")
        self.assertEqual(self.lost(reports=[]), (None, unexplained))
        self.assertEqual(self.lost(reports=[{"process": "SimRenderServer", "bundleID": None}]), (None, unexplained))
        # XCTest's own code ended another launch of the app, not the one this failure lost.
        self.assertEqual(self.lost(reports=[dict(self.ENDED, pid=46700)]), (None, unexplained))
        # The app's own crash, the test runner's, or another report of the app beside XCTest's.
        crashed = dict(self.ENDED, raisedByXCTest=False)
        self.assertEqual(self.lost(reports=[crashed])[1], "a crash report names the tested process Surround")
        self.assertEqual(self.lost(reports=[self.ENDED, dict(crashed, pid=46800)])[1],
                         "a crash report names the tested process Surround")
        runner = dict(self.ENDED, process="SurroundUITests-Runner", bundleID="com.honganhkhoa.SurroundUITests.xctrunner")
        self.assertEqual(self.lost(reports=[self.ENDED, runner])[1],
                         "a crash report names the tested process SurroundUITests-Runner")
        # A second launch that XCTest ended, which no failure lost and no failed query was running for.
        self.assertEqual(self.lost(reports=[self.ENDED, dict(self.ENDED, pid=46800,
                                                              capturedAt="2026-11-30 18:20:00.0000 +0000")])[1],
                         self.NOT_ON_A_QUERY)

    def test_only_a_ui_query_that_lost_the_app_names_the_cause(self):
        for text in ("Failed to synthesize event: Lost connection to the application (pid 46746).",
                     "XCTAssertTrue failed - Failed to get matching snapshots: Lost connection to the application "
                     "(pid 46746).",
                     "Failed to get matching snapshots: Lost connection to the application.",
                     "Failed to get matching snapshots: Lost connection to the application (pid 46746)"):
            tests, reason = self.lost(summary=self.lost_text(text))
            self.assertIsNone(tests, text)
            self.assertIn("failed with", reason)
        # Beside a failure of another kind the report forbids a rerun, as any report of the app does.
        self.assertEqual(self.cancelled(), ([CANCELLED_SELECTOR], None))
        self.assertEqual(supervise.rerun_decision(
            dict(self.ATTEMPT, failedTestSeconds={CANCELLED_SELECTOR: 32.738}), CANCELLED_TOUCH_SUMMARY, None,
            [self.ENDED], False, 1200, 300, (CANCELLED_SELECTOR,))[1], self.NOT_ON_A_QUERY)

    def test_a_lost_connection_keeps_the_other_gates(self):
        timed = {"failedTestSeconds": {LOST_SELECTOR: 143.451}, "failedTestStarts": {LOST_SELECTOR: LOST_CONNECTION_STARTED}}
        not_idle = dict(self.ATTEMPT, appNotIdle={LOST_SELECTOR: "App event loop idle notification not received"},
                        **timed)
        self.assertEqual(self.lost(attempt=not_idle)[1],
                         "the app did not go idle before " + LOST_SELECTOR + " failed (\"App event loop idle "
                         "notification not received\"), so its lost connection may be a hang")
        over = dict(self.ATTEMPT, consoleMarkers={"executionTimeAllowanceFailures": 1}, **timed)
        self.assertIn("execution time allowance", self.lost(attempt=over)[1])
        self.assertIn("deadline", self.lost(attempt=dict(self.ATTEMPT, stoppedAtDeadline=True, **timed))[1])
        mixed = dict(LOST_CONNECTION_SUMMARY, failedTests=2,
                     testFailures=LOST_CONNECTION_SUMMARY["testFailures"] + ASSERTION_SUMMARY["testFailures"])
        self.assertIn("XCTAssertTrue failed", self.lost(summary=mixed)[1])
        # Beside a cancelled touch each test keeps its own gate, and both run again.
        both = dict(LOST_CONNECTION_SUMMARY, failedTests=2,
                    testFailures=LOST_CONNECTION_SUMMARY["testFailures"] + CANCELLED_TOUCH_SUMMARY["testFailures"])
        attempt = dict(self.ATTEMPT, failedTestSeconds={LOST_SELECTOR: 143.451, CANCELLED_SELECTOR: 32.738},
                       failedTestStarts={LOST_SELECTOR: LOST_CONNECTION_STARTED})
        self.assertEqual(supervise.rerun_decision(attempt, both, None, [self.ENDED], False, 1200, 300,
                                                  (CANCELLED_SELECTOR,)),
                         (sorted([LOST_SELECTOR, CANCELLED_SELECTOR]), None))

    def test_a_query_timeout_reruns_beside_the_report_of_xctest_ending_the_app_during_it(self):
        # As in CI run 46019541236: XCTest's own timeout came first, and its failure names no pid.
        started = datetime(2026, 11, 27, 21, 22, 6, tzinfo=timezone.utc).timestamp()
        timed = dict(self.ATTEMPT, failedTestSeconds={QUERY_SELECTOR: 199.819}, failedTestStarts={QUERY_SELECTOR: started})

        def captured(seconds):
            when = datetime.fromtimestamp(started + seconds, timezone.utc)
            return dict(self.ENDED, pid=76362, capturedAt=when.strftime("%Y-%m-%d %H:%M:%S.%f")[:-2] + " +0000")

        def decide(report, attempt=timed, summary=QUERY_TIMEOUT_SUMMARY):
            return supervise.rerun_decision(attempt, summary, None, [report], False, 1091, 300)

        for seconds in (-1, 0, 150, 199.8, 229.8):
            self.assertEqual(decide(captured(seconds)), ([QUERY_SELECTOR], None), seconds)
        for seconds in (-2, 230, 3600):
            self.assertEqual(decide(captured(seconds)), (None, self.NOT_ON_A_QUERY), seconds)
        # A report with no time, or a test whose start or duration the console did not give, places nothing.
        self.assertEqual(decide(dict(captured(150), capturedAt=None))[1], self.NOT_ON_A_QUERY)
        self.assertEqual(decide(dict(captured(150), capturedAt="yesterday"))[1], self.NOT_ON_A_QUERY)
        self.assertEqual(decide(captured(150), attempt=dict(timed, failedTestStarts={}))[1], self.NOT_ON_A_QUERY)
        self.assertEqual(decide(captured(150), attempt=dict(timed, failedTestSeconds={}))[1], self.NOT_ON_A_QUERY)
        # The app's own crash during the query still forbids the rerun, and so does a hang.
        self.assertEqual(decide(dict(captured(150), raisedByXCTest=False))[1],
                         "a crash report names the tested process Surround")
        hung = dict(timed, appNotIdle={QUERY_SELECTOR: "App animations complete notification not received"})
        self.assertIn("so its query timeout may be a hang", decide(captured(150), attempt=hung)[1])
        # A simulator crash explains no report of the app, whoever raised its exception.
        crashed = dict(self.ATTEMPT, failedTestSeconds={SELECTOR: 20}, failedTestStarts={SELECTOR: started})
        self.assertEqual(supervise.rerun_decision(
            crashed, CRASH_SUMMARY, None, [{"process": "SimRenderServer", "bundleID": None}, captured(10)],
            False, 1200, 300)[1], self.NOT_ON_A_QUERY)


class EvidenceTests(unittest.TestCase):
    def test_reports_are_described_from_header_body_or_file_name(self):
        with tempfile.TemporaryDirectory() as directory:
            full = Path(directory) / "Renamed.ips"
            full.write_text(json.dumps(SIM_RENDER_REPORT["header"]) + "\n" + json.dumps(SIM_RENDER_REPORT["body"]))
            described = supervise.describe_report(str(full))
            self.assertEqual(described["process"], "SimRenderServer")
            self.assertEqual(described["exception"], "EXC_BREAKPOINT SIGTRAP")
            self.assertEqual(described["reason"], "BUG IN LIBDISPATCH: ulock_wake() failed; Abort Cause 33")
            for name, process in (("SurroundUITests-Runner-2026-10-25-033542-2.ips", "SurroundUITests-Runner"),
                                  ("Surround-2026-10-25-033542.000.ips", "Surround")):
                path = Path(directory) / name
                path.write_text("{not json")
                described = supervise.describe_report(str(path))
                self.assertEqual(described["process"], process)
                self.assertTrue(supervise.is_tested_process(described))
                self.assertEqual((described["pid"], described["capturedAt"], described["raisedByXCTest"]),
                                 (None, None, False))

    def test_a_report_says_whether_xctests_own_code_raised_its_exception(self):
        with tempfile.TemporaryDirectory() as directory:
            def described(report):
                path = Path(directory) / report["name"]
                path.write_text(json.dumps(report["header"]) + "\n" + json.dumps(report["body"]))
                return supervise.describe_report(str(path))

            ended = described(app_report())
            self.assertEqual((ended["process"], ended["exception"], ended["reason"]),
                             ("Surround", "EXC_CRASH SIGABRT", None))
            self.assertEqual((ended["pid"], ended["capturedAt"], ended["raisedByXCTest"]),
                             (46746, "2026-11-30 18:08:30.4542 +0000", True))
            self.assertTrue(supervise.xctest_ended_app(ended))
            self.assertEqual(supervise.report_seconds(ended["capturedAt"]),
                             datetime(2026, 11, 30, 18, 8, 30, 454200, tzinfo=timezone.utc).timestamp())
            for text in (None, "", "2026-11-30 18:08:30", 1796062110):
                self.assertIsNone(supervise.report_seconds(text))
            # The frames that raise, XCTest's query on the main run loop, and what runs the loop.
            top, query, loop = XCTEST_ENDED_FRAMES[:3], XCTEST_ENDED_FRAMES[3:11], XCTEST_ENDED_FRAMES[11:]
            throw, fetch = top[:2], query[0]
            self.assertEqual(tuple(frame[:2] for frame in throw), supervise.THROW_FRAMES)
            self.assertEqual(top[2], ("Foundation", supervise.AFTER_ASSERTION_HANDLER, 0))
            self.assertEqual(query[-1], ("XCTAutomationSupport", "__XCTPerformOnMainRunLoop_block_invoke", 368))
            # The app's own frames lie below XCTest's last one: its entry point.
            self.assertIn(("Surround.debug.dylib", "static SurroundApp.$main()", 40), loop)
            # The same assertion, as another report could name its frames.
            same = {
                "the handler under its own name":
                    throw + [("Foundation", supervise.ASSERTION_HANDLER, 284)] + query + loop,
                "the assertion kept in the fetch itself": top + query[1:] + loop,
                "another number for the fetch's part":
                    top + [(fetch[0], fetch[1].replace(".cold.2", ".cold.11"), 84)] + query[1:] + loop,
            }
            for name, frames in same.items():
                self.assertTrue(described(app_report(frames))["raisedByXCTest"], name)
            accessibility = ("UIKitCore", "-[UIView(AXPrivate) _accessibilityLabel]", 96)
            others = {
                "the app's code raised it under XCTest's query": top + [APP_FRAME] + query + loop,
                "the app's code sits between XCTest's frames": top + query[:4] + [APP_FRAME] + query[4:] + loop,
                "a system framework raised it under XCTest's query": top + [accessibility] + query + loop,
                # Foundation and CoreFoundation also hold the frames that raise, so their own
                # exceptions have to be told from XCTest's assertion by those frames' symbols.
                "Foundation raised it under XCTest's query": UNDEFINED_KEY_FRAMES,
                "Foundation raised it under XCTest's fetch":
                    throw + [("Foundation", "-[NSString stringByAppendingString:]", 120)] + query[1:] + loop,
                "CoreFoundation raised it under XCTest's fetch":
                    throw + [("CoreFoundation", "-[__NSArrayM objectAtIndex:]", 204)] + query[1:] + loop,
                "the function after the handler, past its start":
                    throw + [("Foundation", supervise.AFTER_ASSERTION_HANDLER, 36)] + query + loop,
                "the handler in another library":
                    throw + [("CoreFoundation", supervise.AFTER_ASSERTION_HANDLER, 0)] + query + loop,
                "another assertion of XCTest's own":
                    top + [("XCTAutomationSupport", "-[XCTElementQuery matchingSnapshotsInSnapshotTree:"
                            "relatedElements:noMatchesMessage:error:].cold.1", 64)] + query[6:] + loop,
                "XCTest's fetch of a privileged value, which no report has shown":
                    top + [("XCTAutomationSupport", "-[XCElementSnapshot _fetchPrivilegedValueForKey:].cold.1", 84),
                           ("XCTAutomationSupport", "-[XCElementSnapshot label]", 216)] + query[3:] + loop,
                "the fetch in another library": top + [("Surround.debug.dylib", fetch[1], 84)] + query[1:] + loop,
                "the fetch only further down": top + [query[2], fetch] + query[1:] + loop,
                "frames without symbols": [(image, None, None) for image, _, _ in XCTEST_ENDED_FRAMES],
                "a fetch frame whose symbol is not text": top + [(fetch[0], 7, 84)] + query[1:] + loop,
                "the app raised it and XCTest is nowhere": top + [APP_FRAME] + loop,
                "only the frames that raise": top,
            }
            for name, frames in others.items():
                self.assertFalse(described(app_report(frames))["raisedByXCTest"], name)
                self.assertIs(supervise.raised_by_xctest(app_report(frames)["body"]), False, name)
            bodies = {
                "no backtrace": {"lastExceptionBacktrace": None},
                "an empty backtrace": {"lastExceptionBacktrace": []},
                "a frame without an image": {"lastExceptionBacktrace": [{"symbol": "start"}]},
                "an image index past the list": {"lastExceptionBacktrace": [{"imageIndex": 99}]},
                "an image index before the list": {"lastExceptionBacktrace": [{"imageIndex": -1}]},
                "no images": {"usedImages": None},
                "no path of the process": {"procPath": None},
                "a path with no folder": {"procPath": "Surround"},
                "another signal": {"exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV"}},
                "no exception": {"exception": None},
            }
            for name, body in bodies.items():
                self.assertFalse(described(app_report(**body))["raisedByXCTest"], name)
            # The same exception in the test runner is not the app's.
            runner = described(dict(app_report(), header={"app_name": "SurroundUITests-Runner"}))
            self.assertTrue(runner["raisedByXCTest"])
            self.assertFalse(supervise.xctest_ended_app(runner))

    def test_new_reports_ignore_reports_that_existed_before_the_run(self):
        with tempfile.TemporaryDirectory() as directory:
            old = Path(directory) / "Surround-2026-10-24-000000.ips"
            old.write_text("{}")
            os.utime(old, (time.time() - 3600, time.time() - 3600))
            before = supervise.report_snapshot([directory])
            started = time.time()
            new = Path(directory) / "SimRenderServer-2026-10-25-033542.ips"
            new.write_text("{}")
            self.assertEqual(supervise.new_reports([directory, directory + "/missing"], before, started),
                             [str(new)])

    def test_report_copy_limit_lists_reports_it_does_not_copy(self):
        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(supervise, "REPORT_COPY_LIMIT", 10):
            paths = []
            for name in ("SimRenderServer-2026-10-25-033542.ips", "backboardd-2026-10-25-033543.ips"):
                path = Path(directory) / name
                path.write_text("123456")
                paths.append(str(path))
            reports = supervise.copy_reports(paths, Path(directory) / "copies")
            self.assertEqual([report["copied"] for report in reports], [True, False])
            self.assertEqual([path.name for path in (Path(directory) / "copies").iterdir()],
                             ["SimRenderServer-2026-10-25-033542.ips"])

    def test_log_scan_keeps_recovery_and_latest_lines_and_drops_noise(self):
        identity = "CoreSimulatorService[4878] <Error>: Failed to get a device identity for {}\n".format(UDID)
        state = 'Error Domain=com.apple.CoreSimulator.SimError Code=405 "Unable to lookup in current state: Shutting Down"\n'
        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(supervise, "LOG_EXCERPT_LIMIT", 256), \
                mock.patch.object(supervise, "LOG_KEEP_LIMIT", len(state) * 2):
            log = Path(directory) / "CoreSimulator.log"
            log.write_text("before the run\n")
            start = supervise.log_position(str(log))
            with open(log, "a") as stream:
                stream.write("notice before the crash\n")
                stream.write(identity * 3000)
                stream.write(state * 5)
                stream.write("".join("filler line {}\n".format(index) for index in range(100)))
                stream.write(RECOVERY + identity + "last line\n")
            recovered, excerpt, counts = supervise.scan_core_simulator_log(str(log), start)
            self.assertTrue(recovered)
            self.assertNotIn("before the run", excerpt)
            self.assertNotIn("notice before the crash", excerpt)
            self.assertNotIn("device identity", excerpt)
            self.assertTrue(excerpt.startswith(state * 2))
            self.assertTrue(excerpt.endswith("filler line 99\n" + RECOVERY + "last line\n"))
            self.assertEqual(counts["noiseLinesOmitted"], 3001)
            self.assertGreater(counts["linesOverLimit"], 3)

    def test_a_touch_is_cancelled_when_its_unknown_digitizer_disappears_still_touching(self):
        self.assertEqual(supervise.cancelled_touches(touch_log(UNKNOWN_DIGITIZER, DIGITIZER_GONE).splitlines()),
                         [CANCELLED_AT])
        # Twice in CI an unknown digitizer's touch was lifted and its test passed
        # (runs 44495293765 and 46019541236): the first line alone is no fault.
        self.assertEqual(supervise.cancelled_touches(touch_log(UNKNOWN_DIGITIZER).splitlines()), [])
        # Nor is a touchscreen that disappears touching without having been unknown,
        # or one that is unknown while another disappears.
        other = "0x100F3FBE00166"
        for entries in ((DIGITIZER_GONE,), (UNKNOWN_DIGITIZER, moved(DIGITIZER_GONE, sender=other)),
                        (DIGITIZER_GONE, moved(UNKNOWN_DIGITIZER, seconds=1)),
                        (UNKNOWN_DIGITIZER, moved(DIGITIZER_GONE, seconds=31))):
            self.assertEqual(supervise.cancelled_touches(touch_log(*entries).splitlines()), [], entries)
        # A touchscreen that disappears with no contact left was lifted.
        lifted = dict(DIGITIZER_GONE, eventMessage=DIGITIZER_GONE["eventMessage"].replace(
            "contacts: contacts: [pathIndex: 2; touchIdentifier: 303; touching; locked; destinations: "
            "((touchStream|filterDetachedTouches); contextID: 0xCF0C5698; clientPort: 0x670F)]", "contacts: contacts: []"))
        self.assertNotIn("touching;", lifted["eventMessage"])
        self.assertEqual(supervise.cancelled_touches(touch_log(UNKNOWN_DIGITIZER, lifted).splitlines()), [])
        # Two touchscreens in one log, a drag that takes 2 s, and lines that are not entries.
        later = [moved(UNKNOWN_DIGITIZER, 60, other), moved(DIGITIZER_GONE, 62, other)]
        lines = touch_log(UNKNOWN_DIGITIZER, later[0], DIGITIZER_GONE, later[1]).splitlines()
        lines += ["", "[]", "null", '{"timestamp": "not a time", "eventMessage": "*** unknown digitizer senderID: 0x1"}']
        a_minute_later = datetime(2026, 11, 28, 10, 25, 24, 708878, tzinfo=timezone.utc).timestamp()
        self.assertEqual(supervise.cancelled_touches(lines), [CANCELLED_AT, a_minute_later])
        self.assertIn("unknown digitizer", supervise.TOUCH_LOG_PREDICATE)
        self.assertIn("touching;", supervise.TOUCH_LOG_PREDICATE)

    def test_a_cancelled_touch_belongs_to_the_failed_test_that_was_running(self):
        start = CANCELLED_AT - 20.022
        seconds = {CANCELLED_SELECTOR: 32.738, QUERY_SELECTOR: 129.486}
        found = supervise.tests_with_cancelled_touch
        self.assertEqual(found([CANCELLED_AT], {CANCELLED_SELECTOR: start}, seconds),
                         {CANCELLED_SELECTOR: [CANCELLED_AT]})
        # Not the test before it, the test after it, or a test whose duration the console never gave.
        self.assertEqual(found([CANCELLED_AT], {QUERY_SELECTOR: start - 200}, seconds), {})
        self.assertEqual(found([CANCELLED_AT], {QUERY_SELECTOR: start + 40}, seconds), {})
        self.assertEqual(found([CANCELLED_AT], {"SurroundUITests/A/testB": start}, seconds), {})
        self.assertEqual(found([], {CANCELLED_SELECTOR: start}, seconds), {})
        self.assertEqual(found([CANCELLED_AT - 100, CANCELLED_AT, CANCELLED_AT + 100],
                               {CANCELLED_SELECTOR: start, QUERY_SELECTOR: start + 60}, seconds),
                         {CANCELLED_SELECTOR: [CANCELLED_AT], QUERY_SELECTOR: [CANCELLED_AT + 100]})

    def test_only_failures_whose_text_names_no_cause_ask_for_the_touch_log(self):
        needing = supervise.tests_needing_touch_evidence
        self.assertEqual(needing(CANCELLED_TOUCH_SUMMARY), [CANCELLED_SELECTOR])
        self.assertEqual(needing(CRASH_SUMMARY), [])
        self.assertEqual(needing(QUERY_TIMEOUT_SUMMARY), [])
        self.assertEqual(needing(PASSED_SUMMARY), [])
        both = dict(CANCELLED_TOUCH_SUMMARY, failedTests=2,
                    testFailures=QUERY_TIMEOUT_SUMMARY["testFailures"] + CANCELLED_TOUCH_SUMMARY["testFailures"])
        self.assertEqual(needing(both), [CANCELLED_SELECTOR])
        self.assertEqual(needing({"testFailures": [{"failureText": "XCTAssertTrue failed"}]}), [])

    def test_a_listing_gives_the_simulators_state_or_none(self):
        listing = json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
            {"udid": "OTHER", "state": "Booted"}, {"udid": UDID.lower(), "state": "Shutdown"}]}})
        self.assertEqual(supervise.listed_state(listing, UDID), "Shutdown")
        self.assertEqual(supervise.listed_state(listing.encode(), UDID.lower()), "Shutdown")
        for unreadable in ("", "not json", "[]", json.dumps({"devices": {"runtime": [{"udid": "OTHER"}]}})):
            self.assertIsNone(supervise.listed_state(unreadable, UDID), unreadable)

    def test_a_log_that_gave_no_answer_says_why(self):
        self.assertIsNone(supervise.touch_log_failure({"exitCode": 0}, 60))
        self.assertEqual(supervise.touch_log_failure({"exitCode": 149}, 60), "simctl spawn exited 149")
        self.assertEqual(supervise.touch_log_failure(
            {"error": "Command '['xcrun', 'simctl', 'spawn']' timed out after 60 seconds"}, 60),
            "it did not answer within 60 s")
        self.assertEqual(supervise.touch_log_failure({"error": "[Errno 8] Exec format error: 'xcrun'"}, 60),
                         "[Errno 8] Exec format error: 'xcrun'")
        self.assertEqual(supervise.touch_log_failure({"exitCode": 0, "error": "[Errno 2] No such file"}, 60),
                         "[Errno 2] No such file")

    def test_xctests_printed_start_is_read_in_the_hosts_time_zone(self):
        self.assertEqual(supervise.local_seconds("2026-11-28 10:24:04.686"),
                         datetime(2026, 11, 28, 10, 24, 4, 686000).timestamp())
        self.assertIsNone(supervise.local_seconds("10:24:04"))

    def test_log_scan_reads_a_rotated_log_from_its_start(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "CoreSimulator.log"
            log.write_text("before the run\n" * 20)
            start = supervise.log_position(str(log))
            rotated = Path(directory) / "new.log"
            rotated.write_text(RECOVERY + "filler\n" * 100)  # Larger than the old offset.
            os.replace(rotated, log)
            self.assertTrue(supervise.scan_core_simulator_log(str(log), start)[0])
            self.assertFalse(supervise.scan_core_simulator_log(str(log) + ".missing", None)[0])


class SupervisorProcessTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        (self.root / "bin").mkdir()
        (self.root / "reports").mkdir()
        (self.root / "TestResults").mkdir()
        self.core_log = self.root / "CoreSimulator.log"
        self.core_log.write_text("before the run\n")
        xcrun = self.root / "bin" / "xcrun"
        xcrun.write_text(FAKE_XCRUN)
        xcrun.chmod(0o755)
        (self.root / "xcodebuild.py").write_text(FAKE_XCODEBUILD)
        self.bundle = str(self.root / "TestResults" / "SurroundUITests-iPad-Messages-1.xcresult")
        self.diagnostics = self.root / "TestResults" / "SurroundUITests-iPad-Messages-1-Diagnostics"
        self.worker_marker = self.root / "worker-interrupted"
        self.ready = self.root / "ready"
        self.env = dict(os.environ, PATH=str(self.root / "bin") + os.pathsep + os.environ["PATH"],
                        FAKE_CALLS=str(self.root / "calls.jsonl"), FAKE_XCRUN_CALLS=str(self.root / "xcrun.jsonl"),
                        FAKE_SCENARIO=str(self.root / "scenario.json"), FAKE_REPORTS=str(self.root / "reports"),
                        FAKE_CORE_LOG=str(self.core_log), FAKE_WORKER_MARKER=str(self.worker_marker),
                        FAKE_READY=str(self.ready), FAKE_SLEEPER_PID=str(self.root / "sleeper.pid"),
                        FAKE_PIDS=str(self.root / "fake.pids"), FAKE_SIM_STATE=str(self.root / "sim-state"),
                        FAKE_TOUCH_LOG=str(self.root / "touch-log.ndjson"),
                        FAKE_UDID=UDID, PYTHONDONTWRITEBYTECODE="1")
        (self.root / "sim-state").write_text("Booted")

    def tearDown(self):
        # Each fake xcodebuild leads its own process group, as the real one does.
        pids = self.root / "fake.pids"
        for pid in (pids.read_text().split() if pids.exists() else []):
            try:
                os.killpg(int(pid), signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
        sleeper = self.root / "sleeper.pid"
        if sleeper.exists() and alive(int(sleeper.read_text())):
            os.kill(int(sleeper.read_text()), signal.SIGKILL)
        self.temporary.cleanup()

    def command(self, deadline=600, min_rerun=0, interrupt_grace=5, touch_log_limit=20):
        return [sys.executable, str(SCRIPT), "--simulator", UDID, "--deadline-seconds", str(deadline),
                "--diagnostics", str(self.diagnostics), "--min-rerun-seconds", str(min_rerun),
                "--touch-log-seconds", str(touch_log_limit),
                "--interrupt-grace-seconds", str(interrupt_grace), "--terminate-grace-seconds", "0.5",
                "--report-directory", str(self.root / "reports"),
                "--core-simulator-log", str(self.core_log), "--",
                sys.executable, str(self.root / "xcodebuild.py"), "test-without-building",
                "-only-testing:SurroundUITests/MessagesNavigationUITests",
                "-skip-testing:SurroundUITests/MessagesNavigationUITests/testOther",
                "-test-timeouts-enabled", "YES", "-resultBundlePath", self.bundle]

    def run_supervisor(self, scenario, **options):
        (self.root / "scenario.json").write_text(json.dumps(scenario))
        return subprocess.run(self.command(**options), env=self.env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=60)

    def calls(self, name="calls.jsonl"):
        path = self.root / name
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def status(self):
        return json.loads((self.diagnostics / "status.json").read_text())

    def crash(self, **changes):
        # xcodebuild leaves a simulator that crashed Shutdown.
        first = {"exit": 65, "summary": CRASH_SUMMARY, "reports": [SIM_RENDER_REPORT],
                 "simulatorStateAfter": "Shutdown",
                 "console": ["Restarting after unexpected exit, crash, or test timeout; summary will include totals."]}
        first.update(changes)
        return first

    def test_passing_part_leaves_no_diagnostics(self):
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"Test Suite 'Selected tests' started", result.stdout)
        self.assertFalse(self.diagnostics.exists())
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(list((self.root / "TestResults").glob(".console-*")), [])

    def test_held_stdout_is_drained_for_a_bounded_time_and_its_holder_killed(self):
        started = time.monotonic()
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "inheritStdout": True}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertLess(time.monotonic() - started, 15)
        self.assertFalse(self.diagnostics.exists())
        pid = int((self.root / "sleeper.pid").read_text())
        for _ in range(50):
            if not alive(pid):
                break
            time.sleep(0.1)
        self.assertFalse(alive(pid))

    def test_simulator_crash_reruns_only_the_crashed_test_and_recovers(self):
        old = self.root / "reports" / "Surround-2026-10-24-000000.ips"
        old.write_text(json.dumps({"app_name": "Surround"}) + "\n")
        os.utime(old, (time.time() - 3600, time.time() - 3600))
        result = self.run_supervisor({"first": self.crash(coreLog=RECOVERY),
                                      "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"::warning title=Simulator crash recovered::SimRenderServer crashed (EXC_BREAKPOINT "
                      b"SIGTRAP, BUG IN LIBDISPATCH: ulock_wake() failed", result.stdout)
        first, rerun = self.calls()
        self.assertIn("-skip-testing:SurroundUITests/MessagesNavigationUITests/testOther", first)
        self.assertEqual([value for value in rerun if "-testing" in value], ["-only-testing:" + SELECTOR])
        self.assertEqual(rerun[-2:], ["-resultBundlePath", self.bundle[:-len(".xcresult")] + "-Rerun.xcresult"])
        xcrun = self.calls("xcrun.jsonl")
        self.assertLess(xcrun.index(["simctl", "boot", UDID]), xcrun.index(["simctl", "bootstatus", UDID]))
        status = self.status()
        self.assertTrue(status["rerun"]["boot"]["finished"])
        self.assertEqual(status["rerun"]["boot"]["states"], ["Shutdown", "Booted"])
        self.assertEqual(status["rerun"]["causes"], ["crash"])
        self.assertEqual(status["exitCode"], 0)
        self.assertEqual(status["rerun"]["tests"], [SELECTOR])
        self.assertTrue(status["coreSimulatorRecovery"])
        self.assertEqual([report["process"] for report in status["crashReports"]], ["SimRenderServer"])
        self.assertEqual(status["attempts"][0]["consoleMarkers"]["runnerRestarts"], 1)
        self.assertIn(b"Restarting after unexpected exit", (self.diagnostics / "console.log").read_bytes())
        self.assertTrue((self.diagnostics / "rerun-console.log").exists())
        self.assertTrue((self.diagnostics / "DiagnosticReports" / SIM_RENDER_REPORT["name"]).exists())
        self.assertEqual((self.diagnostics / "CoreSimulator.log").read_text(), RECOVERY)

    def test_failed_or_empty_reruns_do_not_recover(self):
        for name, rerun, code in (("failed", {"exit": 65, "summary": CRASH_SUMMARY}, 65),
                                  ("ran no test", {"exit": 0, "summary": EMPTY_SUMMARY}, 65),
                                  ("no bundle", {"exit": 0}, 65)):
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": self.crash(), "rerun": rerun})
                self.assertEqual(result.returncode, code, result.stdout)
                self.assertIn(b"::error title=Simulator crash::The rerun of", result.stdout)
                self.assertNotIn(b"recovered", result.stdout)
                self.assertEqual(len(self.calls()), 2)

    def test_gate_failures_keep_the_first_exit_status_without_rerun(self):
        scenarios = {
            "assertion": self.crash(summary=ASSERTION_SUMMARY),
            "no evidence": self.crash(reports=[]),
            "app crash": self.crash(reports=[SIM_RENDER_REPORT, APP_REPORT]),
            "time allowance": self.crash(console=["Test exceeded execution time allowance of 15 minutes"]),
            "no bundle": {"exit": 65, "reports": [SIM_RENDER_REPORT]},
        }
        for name, scenario in scenarios.items():
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": scenario})
                self.assertEqual(result.returncode, 65, result.stdout)
                self.assertEqual(len(self.calls()), 1)
                self.assertIn(b"[SurroundCI] No rerun:", result.stdout)
                status = self.status()
                self.assertIsNone(status["rerun"]["tests"])
                self.assertTrue(status["rerun"]["reasonNotRerun"])
                self.assertTrue((self.diagnostics / "console.log").exists())

    def test_too_little_time_or_no_boot_prevents_rerun(self):
        result = self.run_supervisor({"first": self.crash()}, min_rerun=3600)
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn("remain", self.status()["rerun"]["reasonNotRerun"])
        self.tearDown()
        self.setUp()
        self.env["FAKE_BOOT_EXIT"] = "1"
        result = self.run_supervisor({"first": self.crash()})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.calls()), 1)
        self.assertIn(b"did not boot again", result.stdout)

    def test_deadline_interrupts_the_whole_group_once_and_reports_124(self):
        started = time.monotonic()
        result = self.run_supervisor({"first": {"exit": 0, "sleep": 30, "interruptExit": 65, "groupWorker": True,
                                                "summary": CRASH_SUMMARY, "reports": [SIM_RENDER_REPORT]}},
                                     deadline=3)
        self.assertEqual(result.returncode, 124, result.stdout)
        self.assertLess(time.monotonic() - started, 15)
        self.assertIn(b"::error title=UI-test deadline::", result.stdout)
        self.assertEqual(self.worker_marker.read_text(), "interrupted")
        attempt = self.status()["attempts"][0]
        self.assertTrue(attempt["stoppedAtDeadline"])
        self.assertEqual(attempt["signalsSent"], ["SIGINT"])
        self.assertEqual(attempt["exitCode"], 65)
        self.assertIn("deadline", self.status()["rerun"]["reasonNotRerun"])
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual((self.diagnostics / "deadline.png").read_bytes(), b"fake screenshot")

    def test_deadline_escalates_to_sigkill_when_signals_are_ignored(self):
        result = self.run_supervisor({"first": {"exit": 0, "sleep": 30, "ignore": ["INT", "TERM"]}},
                                     deadline=3, interrupt_grace=0.5)
        self.assertEqual(result.returncode, 124, result.stdout)
        attempt = self.status()["attempts"][0]
        self.assertEqual(attempt["signalsSent"], ["SIGINT", "SIGTERM", "SIGKILL"])
        self.assertEqual(attempt["exitCode"], 128 + signal.SIGKILL)

    def test_deadline_also_stops_the_rerun(self):
        result = self.run_supervisor({"first": self.crash(),
                                      "rerun": {"exit": 0, "sleep": 30, "interruptExit": 65,
                                                "summary": CRASH_SUMMARY}}, deadline=4)
        self.assertEqual(result.returncode, 124, result.stdout)
        self.assertIn(b"The deadline stopped the rerun", result.stdout)
        rerun = self.status()["attempts"][1]
        self.assertTrue(rerun["stoppedAtDeadline"])
        self.assertEqual(rerun["signalsSent"], ["SIGINT"])
        self.assertTrue((self.diagnostics / "rerun-deadline.png").exists())

    def test_outside_signals_interrupt_the_group_and_prevent_rerun(self):
        for signum in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(signal.Signals(signum).name):
                self.tearDown()
                self.setUp()
                (self.root / "scenario.json").write_text(json.dumps(
                    {"first": {"exit": 0, "sleep": 30, "interruptExit": 65, "groupWorker": True,
                               "summary": CRASH_SUMMARY, "reports": [SIM_RENDER_REPORT]}}))
                process = subprocess.Popen(self.command(), env=self.env, stdout=subprocess.PIPE,
                                           stderr=subprocess.STDOUT)
                try:
                    deadline = time.monotonic() + 20
                    while not self.ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    process.send_signal(signum)
                    output, _ = process.communicate(timeout=30)
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait()
                self.assertEqual(process.returncode, 128 + signum, output)
                self.assertEqual(self.worker_marker.read_text(), "interrupted")
                status = self.status()
                self.assertEqual(status["attempts"][0]["signalsSent"], ["SIGINT"])
                self.assertEqual(status["attempts"][0]["exitCode"], 65)
                self.assertIn("interrupted", status["rerun"]["reasonNotRerun"])
                self.assertEqual(len(self.calls()), 1)

    def wait_for(self, path, seconds=20):
        deadline = time.monotonic() + seconds
        while not path.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(path.exists(), path)

    def start_supervisor(self, scenario, **options):
        (self.root / "scenario.json").write_text(json.dumps(scenario))
        return subprocess.Popen(self.command(**options), env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT)

    def finish_supervisor(self, process):
        try:
            return process.communicate(timeout=30)[0]
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()

    def test_group_members_that_ignore_sigint_do_not_outlive_a_stop(self):
        result = self.run_supervisor({"first": {"exit": 0, "sleep": 30, "interruptExit": 65,
                                                "stubbornWorker": True, "summary": CRASH_SUMMARY}}, deadline=3)
        self.assertEqual(result.returncode, 124, result.stdout)
        pid = int((self.root / "sleeper.pid").read_text())
        for _ in range(50):
            if not alive(pid):
                break
            time.sleep(0.1)
        self.assertFalse(alive(pid))

    def test_a_second_outside_signal_escalates_without_waiting_for_grace(self):
        process = self.start_supervisor({"first": {"exit": 0, "sleep": 30, "interruptExit": 65,
                                                   "ignore": ["INT"], "summary": CRASH_SUMMARY}},
                                        interrupt_grace=60)
        started = time.monotonic()
        self.wait_for(self.ready)
        process.send_signal(signal.SIGINT)
        time.sleep(0.5)
        process.send_signal(signal.SIGINT)
        output = self.finish_supervisor(process)
        self.assertLess(time.monotonic() - started, 30)
        self.assertEqual(process.returncode, 128 + signal.SIGINT, output)
        attempt = self.status()["attempts"][0]
        self.assertEqual(attempt["signalsSent"], ["SIGINT", "SIGTERM"])
        self.assertEqual(attempt["exitCode"], 78)  # The fake's SIGTERM exit status.

    def test_an_outside_signal_during_the_rerun_wins(self):
        process = self.start_supervisor({"first": self.crash(),
                                         "rerun": {"exit": 0, "sleep": 30, "interruptExit": 65,
                                                   "summary": PASSED_SUMMARY}})
        self.wait_for(Path(str(self.ready) + ".rerun"))
        process.send_signal(signal.SIGTERM)
        output = self.finish_supervisor(process)
        self.assertEqual(process.returncode, 128 + signal.SIGTERM, output)
        self.assertNotIn(b"recovered", output)
        status = self.status()
        self.assertEqual(status["attempts"][1]["signalsSent"], ["SIGINT"])
        self.assertIn("interrupted", status["rerun"]["reasonNotRerun"])
        self.assertIn("crashReports", status["rerun"])

    def test_a_boot_slower_than_the_time_left_is_cut_short(self):
        self.env["FAKE_BOOT_SECONDS"] = "20"
        started = time.monotonic()
        result = self.run_supervisor({"first": self.crash()}, deadline=100, min_rerun=95)
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertLess(time.monotonic() - started, 15)
        self.assertIn(b"did not boot again", result.stdout)
        self.assertEqual(len(self.calls()), 1)

    def test_the_time_minimum_is_checked_again_after_a_slow_gate(self):
        # Each slow listing costs 5 s: one before the decision, then two in the gate.
        self.env["FAKE_LIST_SECONDS"] = "5"
        result = self.run_supervisor({"first": self.crash()}, deadline=100, min_rerun=90)
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"remained after the simulator booted, and the rerun needs 90 s", result.stdout)
        self.assertTrue(self.status()["rerun"]["boot"]["booted"])
        self.assertEqual(len(self.calls()), 1)

    def test_a_query_timeout_rerun_rechecks_its_measured_time_after_the_gate(self):
        # 100 s of overhead plus the 20-s test: one 8-s listing fits before the decision, a second does not.
        self.env["FAKE_LIST_SECONDS"] = "8"
        console = QUERY_TIMEOUT_CONSOLE.replace("129.486 seconds", "20.000 seconds")
        result = self.run_supervisor({"first": self.query_timeout(console=[console])}, deadline=132)
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"remained after the simulator booted, and the rerun needs 120 s", result.stdout)
        self.assertEqual(self.status()["rerun"]["boot"]["states"], ["Booted"])
        self.assertEqual(len(self.calls()), 1)

    def test_an_outside_signal_ends_the_boot_gate_early(self):
        for name, state, bootstatus_seconds in (("still Booting", "Booting", "0"),
                                                 ("waiting for bootstatus", "Shutdown", "60")):
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                self.env["FAKE_BOOTSTATUS_SECONDS"] = bootstatus_seconds
                process = self.start_supervisor({"first": self.crash(simulatorStateAfter=state)})
                self.wait_for(self.diagnostics / "boot.log")
                if state == "Shutdown":
                    deadline = time.monotonic() + 20
                    while ["simctl", "bootstatus", UDID] not in self.calls("xcrun.jsonl") \
                            and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertIn(["simctl", "bootstatus", UDID], self.calls("xcrun.jsonl"))
                started = time.monotonic()
                process.send_signal(signal.SIGTERM)
                output = self.finish_supervisor(process)
                self.assertLess(time.monotonic() - started, 10)
                self.assertEqual(process.returncode, 128 + signal.SIGTERM, output)
                status = self.status()
                self.assertFalse(status["rerun"]["boot"]["finished"])
                self.assertIn("interrupted", status["rerun"]["reasonNotRerun"])
                if state == "Shutdown":
                    self.assertEqual(status["rerun"]["boot"]["bootStatus"]["error"], "interrupted")
                self.assertEqual(len(self.calls()), 1)

    def test_a_simulator_still_shutting_down_is_booted_once_it_stops(self):
        result = self.run_supervisor({"first": self.crash(simulatorStateAfter="Shutting Down,Shutting Down,"
                                                                              "Shutting Down,Shutdown"),
                                      "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        boot = self.status()["rerun"]["boot"]
        self.assertEqual(boot["states"], ["Shutting Down", "Shutdown", "Booted"])
        self.assertEqual(boot["boot"]["exitCode"], 0)
        self.assertEqual([call for call in self.calls("xcrun.jsonl") if call[:2] == ["simctl", "boot"]],
                         [["simctl", "boot", UDID]])

    def test_a_simulator_that_never_finishes_booting_stops_the_gate_at_its_limit(self):
        # Reading Booted is not enough; the rerun waits for bootstatus, within its spare time.
        self.env["FAKE_BOOTSTATUS_SECONDS"] = "30"
        started = time.monotonic()
        result = self.run_supervisor({"first": self.crash()}, deadline=100, min_rerun=95)
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertLess(time.monotonic() - started, 15)
        # The limit counts from the supervisor's start, so a busy machine can shave a second off.
        self.assertRegex(result.stdout, rb"read Booted, but simctl bootstatus did not report the boot finished "
                                        rb"within [45] s, all the time the rerun could spare")
        self.assertEqual(len(self.calls()), 1)
        boot_log = (self.diagnostics / "boot.log").read_text()
        self.assertIn("Shutdown", boot_log)
        self.assertIn("Booted", boot_log)
        self.assertIn("Waiting on System App", boot_log)
        self.tearDown()
        self.setUp()
        self.env["FAKE_BOOTSTATUS_EXIT"] = "1"
        result = self.run_supervisor({"first": self.crash()})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"read Booted, but simctl bootstatus exited 1", result.stdout)
        self.assertEqual(len(self.calls()), 1)

    def test_a_boot_that_another_boot_raced_keeps_waiting_for_booted(self):
        # simctl boot exits 149 when the device left Shutdown meanwhile; that is no reason to give up.
        self.env.update(FAKE_BOOT_EXIT="149", FAKE_BOOT_STATE_AFTER="Booting,Booted")
        result = self.run_supervisor({"first": self.crash(), "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        boot = self.status()["rerun"]["boot"]
        self.assertEqual(boot["boot"]["exitCode"], 149)
        self.assertEqual(boot["states"], ["Shutdown", "Booting", "Booted"])
        self.assertTrue(boot["finished"])

    def test_the_boot_gate_stops_at_its_cap_when_the_part_has_time_to_spare(self):
        # In process, so the three-minute cap can be shortened.
        self.env["FAKE_BOOTSTATUS_SECONDS"] = "60"
        (self.root / "scenario.json").write_text(json.dumps({"first": self.crash()}))
        output = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        started = time.monotonic()
        with mock.patch.dict(os.environ, self.env, clear=True), \
                mock.patch.object(supervise, "BOOT_LIMIT_SECONDS", 3), \
                mock.patch.object(sys, "argv", ["supervise"] + self.command()[2:]), \
                mock.patch.object(sys, "stdout", output), mock.patch.object(sys, "stderr", io.StringIO()):
            code = supervise.main()
            output.flush()
        self.assertEqual(code, 65)
        self.assertLess(time.monotonic() - started, 20)
        text = output.buffer.getvalue()
        self.assertIn(b"did not report the boot finished within 3 s.", text)
        self.assertNotIn(b"all the time the rerun could spare", text)
        self.assertEqual(len(self.calls()), 1)

    def test_a_simulator_that_never_reads_booted_stops_the_gate_at_its_limit(self):
        started = time.monotonic()
        result = self.run_supervisor({"first": self.crash(simulatorStateAfter="Booting")},
                                     deadline=100, min_rerun=95)
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertLess(time.monotonic() - started, 15)
        self.assertRegex(result.stdout, rb"did not boot again: it was still Booting after [45] s, all the time")
        self.assertNotIn(["simctl", "boot", UDID], self.calls("xcrun.jsonl"))
        self.assertEqual(len(self.calls()), 1)

    def query_timeout(self, **changes):
        first = {"exit": 65, "summary": QUERY_TIMEOUT_SUMMARY, "console": [QUERY_TIMEOUT_CONSOLE]}
        first.update(changes)
        return first

    def test_a_query_timeout_reruns_on_the_booted_simulator_and_recovers(self):
        result = self.run_supervisor({"first": self.query_timeout(),
                                      "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"::warning title=UI query timeout recovered::A UI query timed out during " +
                      QUERY_SELECTOR.encode() + b"; it passed on a rerun.", result.stdout)
        first, rerun = self.calls()
        self.assertEqual([value for value in rerun if "-testing" in value], ["-only-testing:" + QUERY_SELECTOR])
        self.assertNotIn(["simctl", "boot", UDID], self.calls("xcrun.jsonl"))
        self.assertIn(["simctl", "bootstatus", UDID], self.calls("xcrun.jsonl"))
        status = self.status()
        self.assertEqual(status["exitCode"], 0)
        self.assertEqual(status["rerun"]["causes"], ["queryTimeout"])
        self.assertEqual(status["rerun"]["neededSeconds"], 229)
        self.assertEqual(status["rerun"]["boot"]["states"], ["Booted"])
        self.assertIsNone(status["crashSummary"])
        self.assertEqual(status["attempts"][0]["failedTestSeconds"], {QUERY_SELECTOR: 129.486})

    def test_only_a_note_ending_the_apps_last_idle_wait_blocks_a_query_timeout_rerun(self):
        other = "Test Case '-[SurroundUITests.MessagesNavigationUITests testOther]' started."
        other_ended = "Test Case '-[SurroundUITests.MessagesNavigationUITests testOther]' passed (61.000 seconds)."
        scenarios = {
            # As in CI run 40534450628: the app's last idle wait gave up, then a query timed out.
            "the failed test's last wait": (
                [QUERY_TIMEOUT_STARTED, APP_IDLE_WAIT, NOT_IDLE, QUERY_TIMEOUT_CONSOLE], False),
            "another test": (
                [other, APP_IDLE_WAIT, NOT_IDLE, other_ended, QUERY_TIMEOUT_STARTED, QUERY_TIMEOUT_CONSOLE], True),
            "a later wait that ended": (
                [QUERY_TIMEOUT_STARTED, APP_IDLE_WAIT, NOT_IDLE, APP_IDLE_WAIT, QUERY_TIMEOUT_CONSOLE], True),
            "a SpringBoard wait": (
                [QUERY_TIMEOUT_STARTED, APP_IDLE_WAIT, SPRINGBOARD_IDLE_WAIT, NOT_IDLE, QUERY_TIMEOUT_CONSOLE], True),
            "after the test ended": (
                [QUERY_TIMEOUT_STARTED, APP_IDLE_WAIT, QUERY_TIMEOUT_CONSOLE, APP_IDLE_WAIT, NOT_IDLE], True),
        }
        for name, (console, reruns) in scenarios.items():
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": self.query_timeout(console=console),
                                              "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
                self.assertEqual(result.returncode, 0 if reruns else 65, result.stdout)
                self.assertEqual(len(self.calls()), 2 if reruns else 1)
                if not reruns:
                    self.assertIn(b"No rerun: the app did not go idle before " + QUERY_SELECTOR.encode(), result.stdout)
                    self.assertEqual(self.status()["attempts"][0]["appNotIdle"],
                                     {QUERY_SELECTOR: "App animations complete notification not received"})

    def test_a_query_timeout_rerun_needs_its_measured_time_and_must_pass(self):
        result = self.run_supervisor({"first": self.query_timeout()}, deadline=220)
        self.assertEqual(result.returncode, 65, result.stdout)
        # The remaining time counts from the supervisor's start, so a busy machine can shave a second off.
        self.assertRegex(result.stdout, rb"No rerun: only 2[0-2]\d s remain before the deadline, and the rerun needs 229 s")
        self.assertEqual(len(self.calls()), 1)
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": self.query_timeout(),
                                      "rerun": {"exit": 65, "summary": QUERY_TIMEOUT_SUMMARY}})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"::error title=UI query timeout::The rerun of " + QUERY_SELECTOR.encode() +
                      b" after a UI query timeout did not pass", result.stdout)
        self.assertEqual(len(self.calls()), 2)

    def lost_connection(self, **changes):
        # CI's console is in the runner's UTC; so is this supervisor.
        self.env["TZ"] = "UTC"
        first = {"exit": 65, "summary": LOST_CONNECTION_SUMMARY, "console": LOST_CONNECTION_CONSOLE,
                 "reports": [app_report()]}
        first.update(changes)
        return first

    def test_an_app_that_xctest_ended_under_a_query_reruns_the_test_and_recovers(self):
        result = self.run_supervisor({"first": self.lost_connection(),
                                      "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"[SurroundCI] XCTest's own code ended the app during " + LOST_SELECTOR.encode() +
                      b"; rerunning only it into ", result.stdout)
        self.assertIn(b"::warning title=App ended by XCTest recovered::XCTest's own code ended the app during " +
                      LOST_SELECTOR.encode() + b"; it passed on a rerun.", result.stdout)
        first, rerun = self.calls()
        self.assertEqual([value for value in rerun if "-testing" in value], ["-only-testing:" + LOST_SELECTOR])
        # The failure's own text names its cause, so the simulator's log is not asked for a touch.
        self.assertEqual(self.touch_log_calls(), [])
        self.assertNotIn(["simctl", "boot", UDID], self.calls("xcrun.jsonl"))
        self.assertIn(["simctl", "bootstatus", UDID], self.calls("xcrun.jsonl"))
        status = self.status()
        self.assertEqual(status["exitCode"], 0)
        self.assertEqual(status["rerun"]["tests"], [LOST_SELECTOR])
        self.assertEqual(status["rerun"]["causes"], ["lostConnection"])
        self.assertEqual(status["rerun"]["neededSeconds"], 243)
        self.assertEqual(status["causeSummary"], "XCTest's own code ended the app")
        self.assertIsNone(status["crashSummary"])
        self.assertEqual(status["attempts"][0]["failedTestStarts"], {LOST_SELECTOR: LOST_CONNECTION_STARTED})
        report, = status["crashReports"]
        self.assertEqual((report["process"], report["pid"], report["capturedAt"], report["raisedByXCTest"]),
                         ("Surround", 46746, "2026-11-30 18:08:30.4542 +0000", True))
        self.assertTrue((self.diagnostics / "DiagnosticReports" / "Surround-2026-11-30-180903.ips").exists())

    def test_a_lost_connection_reruns_only_when_xctest_ended_that_process_and_must_pass(self):
        raised_by_the_app = XCTEST_ENDED_FRAMES[:3] + [APP_FRAME] + XCTEST_ENDED_FRAMES[3:]
        scenarios = {
            "no report": ([], b" lost its connection to the application (pid 46746), and no crash report shows "
                              b"XCTest's own code ending that process."),
            "another launch of the app": ([app_report(pid=46700)], b" lost its connection to the application "
                                                                   b"(pid 46746), and no crash report shows"),
            "the app's own exception": ([app_report(raised_by_the_app)],
                                        b"No rerun: a crash report names the tested process Surround."),
            "Foundation's own exception": ([app_report(UNDEFINED_KEY_FRAMES)],
                                           b"No rerun: a crash report names the tested process Surround."),
            "a report without a backtrace": ([APP_REPORT],
                                             b"No rerun: a crash report names the tested process Surround."),
        }
        for name, (reports, reason) in scenarios.items():
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": self.lost_connection(reports=reports)})
                self.assertEqual(result.returncode, 65, result.stdout)
                self.assertEqual(len(self.calls()), 1)
                self.assertIn(b"[SurroundCI] No rerun: ", result.stdout)
                self.assertIn(reason, result.stdout)
                self.assertIsNone(self.status()["rerun"]["tests"])
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": self.lost_connection(),
                                      "rerun": {"exit": 65, "summary": LOST_CONNECTION_SUMMARY}})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"::error title=App ended by XCTest::The rerun of " + LOST_SELECTOR.encode() +
                      b" after XCTest's own code ended the app did not pass", result.stdout)
        self.assertEqual(len(self.calls()), 2)

    def test_a_query_timeout_reruns_beside_the_report_of_xctest_ending_the_app_during_it(self):
        # As in CI run 46019541236 on iPadOS 26.5: XCTest's own timeout came first, and the app's
        # report was captured while the test still ran.
        console = [QUERY_TIMEOUT_STARTED, "    t =     0.00s Start Test at 2026-11-27 21:22:06.000",
                   QUERY_TIMEOUT_CONSOLE]

        def report(captured):
            return app_report(name="Surround-2026-11-27-212749.ips", pid=76362, captureTime=captured)

        self.env["TZ"] = "UTC"
        result = self.run_supervisor({
            "first": self.query_timeout(console=console, reports=[report("2026-11-27 21:24:10.4026 +0000")]),
            "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"[SurroundCI] A UI query timed out and XCTest's own code ended the app during " +
                      QUERY_SELECTOR.encode() + b"; rerunning only it into ", result.stdout)
        self.assertIn(b"::warning title=UI query timeout recovered::A UI query timed out and XCTest's own code "
                      b"ended the app during ", result.stdout)
        status = self.status()
        self.assertEqual(status["rerun"]["causes"], ["queryTimeout"])
        self.assertTrue(status["crashReports"][0]["raisedByXCTest"])
        # Captured long after the test ended, the same report explains nothing.
        self.tearDown()
        self.setUp()
        self.env["TZ"] = "UTC"
        result = self.run_supervisor({
            "first": self.query_timeout(console=console, reports=[report("2026-11-27 21:30:00.0000 +0000")])})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"[SurroundCI] No rerun: a crash report names the tested process Surround: XCTest's own "
                      b"code ended it, but not during a test that failed on a UI query.", result.stdout)
        self.assertEqual(len(self.calls()), 1)

    def cancelled_touch(self, log=None, **changes):
        # CI's console is in the runner's UTC; so is this supervisor.
        self.env["TZ"] = "UTC"
        (self.root / "touch-log.ndjson").write_text(
            touch_log(UNKNOWN_DIGITIZER, DIGITIZER_GONE) if log is None else log)
        first = {"exit": 65, "summary": CANCELLED_TOUCH_SUMMARY, "console": CANCELLED_TOUCH_CONSOLE}
        first.update(changes)
        return first

    def touch_log_calls(self):
        return [call for call in self.calls("xcrun.jsonl") if call[:2] == ["simctl", "spawn"]]

    def test_a_cancelled_touch_reruns_the_failed_test_and_recovers(self):
        result = self.run_supervisor({"first": self.cancelled_touch(),
                                      "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"[SurroundCI] The simulator cancelled a touch during " + CANCELLED_SELECTOR.encode() +
                      b"; rerunning only it into ", result.stdout)
        self.assertIn(b"::warning title=Cancelled touch recovered::The simulator cancelled a touch during " +
                      CANCELLED_SELECTOR.encode() + b"; it passed on a rerun.", result.stdout)
        first, rerun = self.calls()
        self.assertEqual([value for value in rerun if "-testing" in value], ["-only-testing:" + CANCELLED_SELECTOR])
        # The log is read from two seconds before the failed test started, on the simulator the step named.
        started = datetime(2026, 11, 28, 10, 24, 4, 686000, tzinfo=timezone.utc).timestamp()
        self.assertEqual(self.touch_log_calls(), [[
            "simctl", "spawn", UDID, "log", "show", "--start", "@{}".format(int(started - 2)),
            "--style", "ndjson", "--predicate", supervise.TOUCH_LOG_PREDICATE]])
        self.assertNotIn(["simctl", "boot", UDID], self.calls("xcrun.jsonl"))
        self.assertIn(["simctl", "bootstatus", UDID], self.calls("xcrun.jsonl"))
        status = self.status()
        self.assertEqual(status["exitCode"], 0)
        self.assertEqual(status["rerun"]["tests"], [CANCELLED_SELECTOR])
        self.assertEqual(status["rerun"]["causes"], ["cancelledTouch"])
        self.assertEqual(status["rerun"]["neededSeconds"], 133)
        self.assertEqual(status["causeSummary"], "The simulator cancelled a touch")
        self.assertIsNone(status["crashSummary"])
        self.assertEqual(status["attempts"][0]["failedTestStarts"], {CANCELLED_SELECTOR: started})
        self.assertEqual(status["cancelledTouches"]["exitCode"], 0)
        self.assertEqual(status["cancelledTouches"]["cancelledAtUTC"],
                         {CANCELLED_SELECTOR: ["2026-11-28T10:24:24.708878Z"]})
        self.assertEqual(status["cancelledTouches"]["simulatorState"], "Booted")
        self.assertNotIn("boot", status["cancelledTouches"])
        self.assertIn("*** unknown digitizer", (self.diagnostics / "simulator-touch-log.ndjson").read_text())

    def test_an_assertion_without_a_cancelled_touch_in_its_test_never_reruns(self):
        later = [moved(UNKNOWN_DIGITIZER, 30), moved(DIGITIZER_GONE, 30)]
        earlier = [moved(UNKNOWN_DIGITIZER, -30), moved(DIGITIZER_GONE, -30)]
        scenarios = {
            "the log has no such touch": {"log": touch_log()},
            "the touch was lifted": {"log": touch_log(UNKNOWN_DIGITIZER)},
            "a touch cancelled after the test": {"log": touch_log(*later)},
            "a touch cancelled before the test": {"log": touch_log(*earlier)},
            "the log could not be read": {"exit code": "1", "not read": "simctl spawn exited 1"},
            "the log took too long to answer": {"seconds": "3", "not read": "it did not answer within 1 s"},
        }
        for name, scenario in scenarios.items():
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                first = self.cancelled_touch(log=scenario.get("log"))
                self.env["FAKE_TOUCH_LOG_EXIT"] = scenario.get("exit code", "0")
                self.env["FAKE_TOUCH_LOG_SECONDS"] = scenario.get("seconds", "0")
                result = self.run_supervisor({"first": first}, touch_log_limit=1)
                self.assertEqual(result.returncode, 65, result.stdout)
                self.assertEqual(len(self.calls()), 1)
                self.assertIn(b"[SurroundCI] No rerun: " + CANCELLED.encode() +
                              b" failed with: XCTAssertTrue failed - Expected element", result.stdout)
                self.assertEqual(len(self.touch_log_calls()), 1)
                status = self.status()
                self.assertIsNone(status["rerun"]["tests"])
                self.assertEqual(status["cancelledTouches"]["cancelledAtUTC"], {})
                self.assertEqual("error" in status["cancelledTouches"], name == "the log took too long to answer")
                # A log that gave no answer is told apart from one that named no touch.
                self.assertEqual(status["cancelledTouches"].get("notRead"), scenario.get("not read"))
                if "not read" in scenario:
                    self.assertIn(b"activity.list" + UNREAD + scenario["not read"].encode() + b".\n", result.stdout)
                else:
                    self.assertNotIn(UNREAD, result.stdout)

    def test_the_touch_log_is_read_only_for_a_failure_it_could_explain(self):
        # A crash and a query timeout name their own causes.
        for first in (self.crash(), self.query_timeout()):
            self.tearDown()
            self.setUp()
            self.run_supervisor({"first": first, "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
            self.assertEqual(self.touch_log_calls(), [])
            self.assertIsNone(self.status()["cancelledTouches"])
        # Without the console's start and end of the failed test, a touch cannot be placed in it.
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": self.cancelled_touch(console=[CANCELLED_TOUCH_STARTED])})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(self.touch_log_calls(), [])
        # A step the deadline stopped is not rerun, so its log is not read.
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": self.cancelled_touch(sleep=30, interruptExit=65)}, deadline=3)
        self.assertEqual(result.returncode, 124, result.stdout)
        self.assertEqual(self.touch_log_calls(), [])

    def test_a_test_whose_start_xctest_did_not_print_is_placed_by_the_supervisors_clock(self):
        now = datetime.now(timezone.utc)
        log = touch_log(dict(UNKNOWN_DIGITIZER, timestamp=(now + timedelta(seconds=5)).strftime("%Y-%m-%d %H:%M:%S.%f%z")),
                        dict(DIGITIZER_GONE, timestamp=(now + timedelta(seconds=5.18)).strftime("%Y-%m-%d %H:%M:%S.%f%z")))
        first = self.cancelled_touch(log=log, console=[CANCELLED_TOUCH_STARTED, CANCELLED_TOUCH_FAILED])
        result = self.run_supervisor({"first": first, "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertAlmostEqual(self.status()["attempts"][0]["failedTestStarts"][CANCELLED_SELECTOR],
                               now.timestamp(), delta=30)

    def test_a_cancelled_touch_rerun_keeps_the_gates_and_must_pass(self):
        result = self.run_supervisor({"first": self.cancelled_touch()}, deadline=125)
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertRegex(result.stdout, rb"No rerun: only 1[12]\d s remain before the deadline, and the rerun needs 133 s")
        self.assertEqual(len(self.calls()), 1)
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": self.cancelled_touch(reports=[APP_REPORT])})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"No rerun: a crash report names the tested process Surround", result.stdout)
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": self.cancelled_touch(),
                                      "rerun": {"exit": 65, "summary": CANCELLED_TOUCH_SUMMARY}})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(b"::error title=Cancelled touch::The rerun of " + CANCELLED_SELECTOR.encode() +
                      b" after a touch the simulator cancelled did not pass", result.stdout)
        self.assertEqual(len(self.calls()), 2)

    def crash_and_touch(self, log=None, **changes):
        # As in CI run 46155950355's second attempt: after the crash xcodebuild booted the simulator
        # again by itself and shut it down as it ended, and `simctl spawn` refuses a simulator that
        # is not booted.
        first = {"summary": CRASH_AND_TOUCH_SUMMARY, "reports": [SIM_RENDER_REPORT],
                 "simulatorStateAfter": "Shutdown", "console": [RUNNER_RESTARTED] + CANCELLED_TOUCH_CONSOLE}
        first.update(changes)
        return self.cancelled_touch(log=log, **first)

    def test_a_simulator_left_shut_down_is_booted_before_its_log_is_read(self):
        result = self.run_supervisor({"first": self.crash_and_touch(),
                                      "rerun": {"exit": 0, "summary": dict(PASSED_SUMMARY, passedTests=2)}})
        self.assertEqual(result.returncode, 0, result.stdout)
        first, rerun = self.calls()
        self.assertEqual([value for value in rerun if "-testing" in value],
                         ["-only-testing:" + CANCELLED_SELECTOR, "-only-testing:" + SELECTOR])
        # One boot, finished before the log is asked; the rerun's own gate then finds it booted.
        xcrun = self.calls("xcrun.jsonl")
        self.assertEqual([call for call in xcrun if call[:2] == ["simctl", "boot"]], [["simctl", "boot", UDID]])
        self.assertEqual(len(self.touch_log_calls()), 1)
        self.assertLess(xcrun.index(["simctl", "boot", UDID]), xcrun.index(["simctl", "bootstatus", UDID]))
        self.assertLess(xcrun.index(["simctl", "bootstatus", UDID]), xcrun.index(self.touch_log_calls()[0]))
        status = self.status()
        touches = status["cancelledTouches"]
        self.assertEqual(touches["simulatorState"], "Shutdown")
        self.assertEqual(touches["boot"]["states"], ["Shutdown", "Booted"])
        self.assertTrue(touches["boot"]["finished"])
        self.assertEqual(touches["exitCode"], 0)
        self.assertNotIn("notRead", touches)
        self.assertEqual(touches["cancelledAtUTC"], {CANCELLED_SELECTOR: ["2026-11-28T10:24:24.708878Z"]})
        self.assertEqual(status["rerun"]["tests"], [CANCELLED_SELECTOR, SELECTOR])
        self.assertEqual(status["rerun"]["causes"], ["cancelledTouch", "crash"])
        self.assertEqual(status["rerun"]["boot"]["states"], ["Booted"])
        self.assertEqual(status["exitCode"], 0)

    def test_a_booted_log_that_names_no_touch_keeps_a_crashed_step_red(self):
        # What that attempt's own log held: the other failure was no cancelled touch.
        result = self.run_supervisor({"first": self.crash_and_touch(log=touch_log())})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.calls()), 1)
        self.assertIn(b"[SurroundCI] No rerun: " + CANCELLED.encode() + b" failed with: XCTAssertTrue failed - "
                      b"Expected element with identifier activity.list.\n", result.stdout)
        self.assertNotIn(UNREAD, result.stdout)
        self.assertEqual(len(self.touch_log_calls()), 1)
        touches = self.status()["cancelledTouches"]
        self.assertTrue(touches["boot"]["finished"])
        self.assertEqual(touches["exitCode"], 0)
        self.assertEqual(touches["cancelledAtUTC"], {})
        self.assertNotIn("notRead", touches)

    def test_a_shut_down_simulator_is_not_booted_when_no_rerun_could_follow(self):
        scenarios = {
            "too little time": ({}, {"min_rerun": 3600},
                                rb"only (?:5[89]\d|600) s remain before the deadline, and the rerun needs 3600 s"),
            "an app crash report": ({"reports": [SIM_RENDER_REPORT, APP_REPORT]}, {},
                                    rb"a crash report names the tested process Surround"),
            "no crash evidence": ({"reports": []}, {},
                                  rb"no SimRenderServer crash report or rendering-service recovery appeared"),
        }
        for name, (changes, options, why) in scenarios.items():
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": self.crash_and_touch(**changes)}, **options)
                self.assertEqual(result.returncode, 65, result.stdout)
                self.assertEqual(len(self.calls()), 1)
                self.assertRegex(result.stdout, rb"\[SurroundCI\] No rerun: " + re.escape(CANCELLED.encode()) +
                                 rb" failed with: XCTAssertTrue failed - Expected element with identifier "
                                 rb"activity\.list" + re.escape(UNREAD) +
                                 rb"the simulator was Shutdown, and no rerun could follow \(" + why + rb"\)\.\n")
                self.assertNotIn(["simctl", "boot", UDID], self.calls("xcrun.jsonl"))
                self.assertEqual(self.touch_log_calls(), [])
                self.assertFalse((self.diagnostics / "simulator-touch-log.ndjson").exists())
                touches = self.status()["cancelledTouches"]
                self.assertEqual(touches["simulatorState"], "Shutdown")
                self.assertIn("and no rerun could follow (", touches["notRead"])
                self.assertNotIn("boot", touches)
                self.assertEqual(touches["cancelledAtUTC"], {})

    def test_a_simulator_that_does_not_boot_for_its_log_is_named_in_the_reason(self):
        self.env["FAKE_BOOT_EXIT"] = "1"
        result = self.run_supervisor({"first": self.crash_and_touch()})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.calls()), 1)
        self.assertIn(b"activity.list" + UNREAD + b"the simulator did not boot again: simctl boot exited 1.\n",
                      result.stdout)
        self.assertEqual(self.touch_log_calls(), [])
        touches = self.status()["cancelledTouches"]
        self.assertFalse(touches["boot"]["finished"])
        self.assertEqual(touches["notRead"], "the simulator did not boot again: simctl boot exited 1")
        self.assertEqual(touches["cancelledAtUTC"], {})

    def test_an_outside_signal_ends_the_boot_for_the_log(self):
        process = self.start_supervisor({"first": self.crash_and_touch(simulatorStateAfter="Booting")})
        self.wait_for(self.diagnostics / "boot.log")
        started = time.monotonic()
        process.send_signal(signal.SIGTERM)
        output = self.finish_supervisor(process)
        self.assertLess(time.monotonic() - started, 10)
        self.assertEqual(process.returncode, 128 + signal.SIGTERM, output)
        status = self.status()
        self.assertFalse(status["cancelledTouches"]["boot"]["finished"])
        self.assertIsNone(status["rerun"]["tests"])
        self.assertEqual(status["rerun"]["reasonNotRerun"], "the step was interrupted")
        self.assertEqual(self.touch_log_calls(), [])
        self.assertEqual(len(self.calls()), 1)

    def test_cli_rejects_reused_diagnostics_and_unbounded_commands(self):
        self.diagnostics.mkdir()
        result = subprocess.run(self.command(), env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=30)
        self.assertEqual(result.returncode, 2)
        self.assertIn(b"already exists", result.stdout)
        self.diagnostics.rmdir()
        for command in (self.command()[:-2], [part if part != UDID else "booted" for part in self.command()]):
            result = subprocess.run(command, env=self.env, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, timeout=30)
            self.assertEqual(result.returncode, 2, result.stdout)
        self.assertEqual(self.calls(), [])


if __name__ == "__main__":
    unittest.main()
