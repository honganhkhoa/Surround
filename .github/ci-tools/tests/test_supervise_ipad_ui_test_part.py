#!/usr/bin/env python3
"""Supervisor regression tests use fake xcodebuild and xcrun only, never a real simulator."""

import argparse
import concurrent.futures
from datetime import datetime, timedelta, timezone
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap
import threading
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
OWN_GAME = "SurroundUITests/SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive"
OWN_GAME_STARTED = ("Test Case '-[SurroundUITests.SurroundUITests "
                    "testOwnGameNavigationAndSwitchingRemainResponsive]' started.")
OPEN_GAME = "[OwnGameFreezeRegression] cycle=2/4 phase=open-own-game orientation=1 state=outage uptime=4508.1"
SWITCH_GAME = OPEN_GAME.replace("open-own-game", "switch-own-game")
DETAIL_QUERY = '    t =   219.72s         Checking existence of `"game.detail.26268398" Any`'
ENTRY_QUERY = '    t =   246.42s         Checking existence of `"game.activeGames.entry.26268399" Button`'
ENTRY_FIND = '    t =   166.95s         Find the "game.activeGames.entry.26268399" Button'
HOME_FIND = '    t =    32.75s         Find the "screen.home" ScrollView'
# The lookup that failed during the second game's tap in CI run 477.
TAP_TARGET = '"game.activeGames.entry.26268399" Button'
TAP_TIMEOUT = "Failed to tap " + TAP_TARGET + ": Timed out while evaluating UI query."
TAP_CONSOLE = [
    OWN_GAME_STARTED,
    "    t =   165.71s     Tap " + TAP_TARGET,
    "    t =   165.71s         Wait for com.honganhkhoa.Surround to idle",
    "    t =   165.75s         Find the " + TAP_TARGET,
    "    t =   196.88s             Find the " + TAP_TARGET + " (retry 1)",
    "    t =   228.01s             Find the " + TAP_TARGET + " (retry 2)",
    "SurroundUITests.swift:2468: error: -[SurroundUITests.SurroundUITests "
    "testOwnGameNavigationAndSwitchingRemainResponsive] : " + TAP_TIMEOUT,
    "    t =   265.47s Tear Down",
    OWN_GAME_STARTED.replace("started.", "failed (273.990 seconds)."),
]
TAP_SUMMARY = {"failedTests": 1, "testFailures": [{
    "targetName": "SurroundUITests", "testIdentifierString": OWN_GAME.split("/", 1)[1] + "()",
    "failureText": TAP_TIMEOUT,
}]}
# What XCTest printed before CI run 40534450628's continuity timeout, which matched a main-thread hang.
NOT_IDLE = "    t =   124.85s App animations complete notification not received, will attempt to continue."
APP_IDLE_WAIT = "    t =    64.82s     Wait for com.honganhkhoa.Surround to idle"
KEYBOARD_SELECTOR = "SurroundUITests/ActivityBarUITests/testTheBarHidesWithTheKeyboard"
KEYBOARD_STARTED = "Test Case '-[SurroundUITests.ActivityBarUITests testTheBarHidesWithTheKeyboard]' started."
SEARCH_TAP = '    t =    19.29s Tap "messages.playerSearchField" TextField'
SEARCH_FIND = '    t =     7.23s     Find the "messages.playerSearchField" TextField'
SPRINGBOARD_IDLE_WAIT = "    t =     3.41s Wait for com.apple.springboard to idle"
PASSED_SUMMARY = {"result": "Passed", "failedTests": 0, "passedTests": 1, "testFailures": []}
EMPTY_SUMMARY = {"result": "Passed", "failedTests": 0, "passedTests": 0, "testFailures": []}
# A run whose only test skipped itself, as xcresulttool gives it. CI run 50482688788's rerun was one:
# a test of Messages at compact width, on an iPad. skip_lines() below are the lines it printed.
COMPACT = "MessagesNavigationUITests/testCompactInlineFriendConversationBackRestoresMessages()"
COMPACT_SELECTOR = "SurroundUITests/MessagesNavigationUITests/testCompactInlineFriendConversationBackRestoresMessages"
SKIPPED_SUMMARY = {"result": "Skipped", "failedTests": 0, "passedTests": 0, "skippedTests": 1, "testFailures": []}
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
# A passing step's console: a test XCTest timed, and one it skipped before printing a start time.
PASSING_CONSOLE = [CANCELLED_TOUCH_STARTED, CANCELLED_TOUCH_START_PRINTED, "    t =    19.97s     Synthesize event",
                   CANCELLED_TOUCH_FAILED.replace("failed", "passed"),
                   "Test Case '-[SurroundUITests.ActivityBarUITests testSkipped]' started.",
                   "Test Case '-[SurroundUITests.ActivityBarUITests testSkipped]' skipped (0.001 seconds)."]
# What the popover's failure of CI run 47358133223 logged on iOS 26.5, moved into that test's window:
# one of backboardd's 49 drops, the cancel that kept the app as a latent destination (shortened), and
# the cancel that ends every synthesized event.
DROPPED = {"timestamp": "2026-11-28 10:24:24.750000+0000", "messageType": "Default",
           "eventMessage": "#BKSendHIDEvent: IOHIDEventSystemConnectionDispatchEvent error:0xE00002E8 -- "
                           "Digitizer event dropped"}
LATENT_CANCEL = {
    "timestamp": "2026-11-28 10:24:25.613000+0000", "messageType": "Default",
    "eventMessage": "cancel -- digitizer did disappear:<BKDirectTouchState: 0x113ae00e0; touchScreen; builtin; "
                    "senderID: 0x105F690000011; contacts: contacts: []; destinations: []; "
                    "latentSystemGestureDestinations: (<BKTouchDestination: 0x113842940; (hitTest); "
                    "contextID: 0x2EC418ED; clientPort: 0x25873; inheritedSceneHostSettings: <identifier: "
                    "sceneID:com.honganhkhoa.Surround-8CA1EE3C; touchBehavior: foreground>>)>"}
TEARDOWN_CANCEL = {
    "timestamp": "2026-11-28 10:24:10.000000+0000", "messageType": "Default",
    "eventMessage": "cancel -- digitizer did disappear:<BKDirectTouchState: 0x600003b0e220; touchScreen; builtin; "
                    "senderID: 0x1029186E00168; contacts: contacts: []; destinations: []; "
                    "latentSystemGestureDestinations: ()>"}
# The drag-off's touch as backboardd began it, shortened and moved like the lines above: its
# touchscreen's attach and its contact going down and lifting. LATENT_CANCEL ends it; its drops
# came from 1.57 s after the touch-down to the lift.
DRAG_ATTACHED = {"timestamp": "2026-11-28 10:24:23.180000+0000", "messageType": "Default",
                 "eventMessage": "digitizer attached (sender 105F690000011) service:<BKIOHIDService: 0x113b6a080; "
                                 "serviceStatus: <unknown>; IOHIDService: IOHIDService name: id:0x105f690000011>"}
DRAG_DOWN = {"timestamp": "2026-11-28 10:24:23.182000+0000", "messageType": "Default",
             "eventMessage": "contact 2 presence: touching"}
DRAG_LIFTED = {"timestamp": "2026-11-28 10:24:25.505000+0000", "messageType": "Default",
               "eventMessage": "contact 2 presence: none"}
DRAG_OFF = [DRAG_ATTACHED, DRAG_DOWN, DROPPED, {**DROPPED, "timestamp": "2026-11-28 10:24:24.770000+0000"},
            DRAG_LIFTED, LATENT_CANCEL]
TOUCH_LOG_NOTE = "getpwuid_r did not find a match for uid 501"
TOUCH_LOG_END = '{"count":2,"finished":1}'
CANCELLED_AT = datetime(2026, 11, 28, 10, 24, 24, 708878, tzinfo=timezone.utc).timestamp()

# The simulator's mach clock in the pace lines below: the host's, as on CI.
TICKS_PER_SECOND = supervise.host_ticks_per_second() or supervise.FALLBACK_TICKS_PER_SECOND
TICKS_AT_EPOCH = 1795000000  # When the clock read zero: before every line below.
MINUTE_UNCHANGED = "time is unchanged, still enabled"


def crashes_in(*tests):
    """CRASH_SUMMARY for a simulator crash in each of `tests`."""
    return dict(CRASH_SUMMARY, failedTests=len(tests), testFailures=[
        dict(CRASH_SUMMARY["testFailures"][0], testIdentifierString=test) for test in tests])


def result_lines(selector, result, *reason):
    """What XCTest prints for one test, from its start to its `result`."""
    name = "'-[{}.{} {}]'".format(*selector.split("/"))
    return (["Test Case {} started.".format(name)] + [line.format(name.strip("'")) for line in reason]
            + ["Test Case {} {} (40.541 seconds).".format(name, result)])


def skip_lines(selector=COMPACT_SELECTOR):
    return result_lines(selector, "skipped", "/Users/runner/work/Surround/Surround/SurroundUITests/"
                      "MessagesNavigationUITests.swift:2068: {} : Test skipped - Requires the actual compact "
                      "Messages root; run on an iPhone or Duo Closed.")


def ndjson_time(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).strftime("%Y-%m-%d %H:%M:%S.%f+0000")


def launch_burst(count=4):
    """Run 480's sequence, including the next launch succeeding as the old errors arrive."""
    failures, console, entries = [], [], []
    start = datetime(2026, 12, 22, 11, 56, 45, tzinfo=timezone.utc)

    def event(seconds, message, error=False):
        entries.append({"timestamp": ndjson_time(start.timestamp() + seconds), "eventMessage": message,
                        "processImagePath": "/usr/libexec/testmanagerd", "processID": 46478,
                        "subsystem": "com.apple.runningboard" if error else "com.apple.dt.xctest",
                        "messageType": "Error" if error else "Default"})

    for i in range(count + 1):
        offset, pid = 13 * i, 20000 + i
        name = f"-[SurroundUITests.MessagesNavigationUITests testLaunch{i}]"
        console.extend([f"Test Case '{name}' started.",
                        f"    t =     0.00s Start Test at {start + timedelta(seconds=offset):%Y-%m-%d %H:%M:%S.%f}",
                        "    t =     0.10s     Launch com.honganhkhoa.Surround"])
        event(offset + 1, f"Got request for process assertion for pid {pid}.")
        if i < count:
            failure = (f"Failed to get background assertion for target app with pid {pid}: "
                       "Timed out while acquiring background assertion.")
            failures.append({"targetName": "SurroundUITests", "failureText": failure,
                             "testIdentifierString": f"MessagesNavigationUITests/testLaunch{i}()"})
            console.append(f"SurroundJourneyUITestCase.swift:116: error: {name} : {failure}")
            event(offset + 12, f"Target app was terminated; removing process assertion for target app with pid {pid}")
        else:
            console.append("    t =     9.10s         Setting up automation session")
            for old in range(20000, pid):
                event(offset + 9, 'Error acquiring assertion: <Error Domain=RBSAssertionErrorDomain Code=2 '
                      f'"Specified target process {old} does not exist">', error=True)
            event(offset + 9, f"Got reply for process assertion request for pid {pid}, success: YES")
        console.extend(["    t =    11.10s Tear Down",
                        f"    t =    11.10s     Terminate com.honganhkhoa.Surround:{pid}",
                        f"Test Case '{name}' {'failed' if i < count else 'passed'} (12.900 seconds)."])
    console.extend(["Test Suite 'Selected tests' failed at 2026-12-22 12:07:43.677.", "** TEST EXECUTE FAILED **"])
    return {"result": "Failed", "failedTests": count, "passedTests": 1, "testFailures": failures}, console, entries


def stall(kind, end, seconds, pid=4555, bare=False):
    """One stall signpost as `log show --signpost --style ndjson` gives it, ending at epoch `end`."""
    subsystem, category, name = {"updateSequence": ("com.apple.UIKit", "UpdateCycle.Stalls", "UpdateSequence"),
                                 "commit": ("com.apple.coreanimation", "Transaction.Stalls", "Commit")}[kind]
    ticks = int(round((end - TICKS_AT_EPOCH) * TICKS_PER_SECOND))
    begin = ticks - int(round(seconds * TICKS_PER_SECOND))
    message = str(begin) if bare else "__##__signpost.description#____#begin_time#_##_#{}##__##".format(begin)
    if kind == "commit":
        message += " seed=0x4"
    return {"timestamp": ndjson_time(end), "eventType": "signpostEvent", "signpostType": "event",
            "signpostScope": "process", "signpostName": name, "subsystem": subsystem, "category": category,
            "processImagePath": "Surround", "processID": pid, "machTimestamp": ticks, "eventMessage": message}


def renderbox_error(end, message="RBDrawable: no surface, dropping frame", pid=4555):
    return {"timestamp": ndjson_time(end), "eventType": "logEvent", "messageType": "Default",
            "subsystem": "com.apple.renderbox", "category": "error", "processImagePath": "Surround",
            "processID": pid, "eventMessage": message}


def springboard_line(end, message="Handle mach timer callback", category="StatusBarish"):
    """One of SpringBoard's own lines, by default its minute tick."""
    return {"timestamp": ndjson_time(end), "eventType": "logEvent", "messageType": "Default",
            "subsystem": "com.apple.SpringBoard", "category": category, "processImagePath": "SpringBoard",
            "processID": 4102, "eventMessage": message}


def xctest_line(end, message, level="Default"):
    """One of XCTest's own lines in the app."""
    return {"timestamp": ndjson_time(end), "eventType": "logEvent", "messageType": level,
            "subsystem": "com.apple.dt.xctest", "category": "Default", "processImagePath": "Surround",
            "processID": 4555, "eventMessage": message}


def animation_count_line(end, message):
    """One of the app's lines about XCTest's count of running animations."""
    return dict(xctest_line(end, message), subsystem="com.honganhkhoa.Surround", category="XCTestAnimationCount")


def touch_lines(sender, attached, down=None, lifted=None, cancelled=None, drops=(), latent=False, touching=False):
    """backboardd's lines for one synthesized touch, at epoch times; no `down` is a typing touch.
    `touching` cancels it with its contact still touching."""
    line = lambda when, message: {"timestamp": ndjson_time(when), "eventType": "logEvent", "messageType": "Default",
                                  "subsystem": "com.apple.BackBoard", "category": "TouchEvents",
                                  "processImagePath": "backboardd", "eventMessage": message}
    lines = [line(attached, "digitizer attached (sender {}) service:<BKIOHIDService: 0x1>".format(sender))]
    if down is not None:
        lines.append(line(down, "contact 2 presence: touching"))
    lines += [dict(line(when, DROPPED["eventMessage"]), category="Common") for when in drops]
    if lifted is not None:
        lines.append(line(lifted, "contact 2 presence: none"))
    if cancelled is not None:
        kept = "(<BKTouchDestination: 0x2; (hitTest); contextID: 0x2EC418ED; clientPort: 0x3>)" if latent else "()"
        contacts = ("[pathIndex: 2; touchIdentifier: 303; touching; locked; destinations: ((touchStream); "
                    "contextID: 0xCF0C5698; clientPort: 0x670F)]" if touching else "[]")
        lines.append(line(cancelled, "cancel -- digitizer did disappear:<BKDirectTouchState: 0x4; touchScreen; "
                                     "builtin; senderID: 0x{}; contacts: contacts: {}; destinations: []; "
                                     "latentSystemGestureDestinations: {}>".format(sender, contacts, kept)))
    return lines


def pace_log(*entries):
    """What `log show` printed for the pace query: its note, the entries and its closing count."""
    return "\n".join(['Filtering the log data using "..."'] + [json.dumps(entry) for entry in entries]
                     + ['{"count":%d,"finished":1}' % len(entries)]) + "\n"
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


# A simulator's `launchctl list`, with the app's and its runner's jobs as iOS 26.5 names them.
APP_PID, BACKBOARDD_PID, SPRINGBOARD_PID, TESTMANAGERD_PID = 4555, 4101, 4102, 4103
APP_PS = (f" {APP_PID} Tue Dec 22 10:57:41 2026     /Users/Test Runner/Library/Developer/CoreSimulator/Devices/"
          f"{UDID}/data/Containers/Bundle/Application/FC405C8B-A226-4FB4-AF44-CA12C58C3CC1/Surround.app/Surround")
LAUNCHCTL_LISTING = ("PID\tStatus\tLabel\n{}\t0\tcom.apple.backboardd\n{}\t0\tcom.apple.SpringBoard\n"
                     "-\t0\tcom.apple.ReportCrash\n{}\t0\tcom.apple.testmanagerd\n"
                     "{}\t0\tUIKitApplication:com.honganhkhoa.Surround[8a1c][rb-legacy]\n"
                     "4556\t0\tUIKitApplication:com.honganhkhoa.SurroundUITests.xctrunner[1f2e][rb-legacy]\n"
                     ).format(BACKBOARDD_PID, SPRINGBOARD_PID, TESTMANAGERD_PID, APP_PID)
# Two samples as `top -l 0 -s 5 -n 12 -o cpu -stats pid,command,cpu,time,state,mem` printed them on
# macOS 27.2, shortened: a time can hold a space, a command a space, and the columns widen.
TOP_OUTPUT = """Processes: 612 total, 4 running, 608 sleeping, 3051 threads 
2026/12/06 08:55:52
Load Avg: 3.00, 3.67, 3.40 
CPU usage: 18.49% user, 13.21% sys, 68.29% idle 
SharedLibs: 272M resident, 67M data, 67M linkedit.
PhysMem: 6900M used (1200M wired, 900M compressor), 190M unused.
VM: 881T vsize, 57G framework vsize, 100(0) swapins, 200(0) swapouts.

PID    COMMAND          %CPU TIME     STATE    MEM  
99387  dataaccessd      0.0  00:00.27 sleeping 11M  
Processes: 612 total, 5 running, 1 stuck, 606 sleeping, 3051 threads 
2026/12/06 08:55:57
Load Avg: 4.50, 3.70, 3.41 
CPU usage: 50.00% user, 30.00% sys, 20.00% idle 
PhysMem: 6900M used (1200M wired, 900M compressor), 1.5G unused.
VM: 881T vsize, 57G framework vsize, 103(3) swapins, 207(7) swapouts.

PID    COMMAND          %CPU TIME     STATE    MEM   
623    Surround         95.5 173 hrs  running  821M  
0      kernel_task      25.5 72:51:06 running  113M+ 
20315  Google Chrome He 11.5 00:00.83 running  9056K+
Processes: 612 total, 3 running, 609 sleeping, 3051 threads 
2026/12/06 08:56:02
Load Avg: 2.25, 3.50, 3.40 
CPU usage: 10.00% user, 10.00% sys, 80.00% idle 
PhysMem: 6900M used (1200M wired, 900M compressor), 700M unused.
VM: 881T vsize, 57G framework vsize, 103(0) swapins, 207(0) swapouts.

PID    COMMAND          %CPU TIME     STATE    MEM  
623    Surround         4.5  173 hrs  sleeping 821M  
"""
# What `vm_stat -c 2 1` printed on macOS 27.2, its last columns left out: totals since boot, then an interval.
VM_STAT_OUTPUT = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
    free   active   specul inactive throttle    wired  prgable   faults     copy    0fill reactive   purged file-backed anonymous cmprssed cmprssor  dcomprs   comprs  pageins  pageout  swapins swapouts
   10421   375904     2365   385450        0   418644       28   46190M 7257195K   29323M 1541979K  198059K      228276    535443  1964390   854053 1072127K 2210617K 1023853K  1437327 29987642 58470762
   10215   375637     2375   385450        0   419158       38     6641       38     1439        0        0      228302    535160  1964290   854002      101        0       26        3        0        2
"""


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
        if isinstance(line, list):  # [seconds to wait, line]
            time.sleep(line[0])
            line = line[1]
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
        model = os.environ.get("FAKE_DEVICE", "iPad-Pro-11-inch-M4")
        device = {{"udid": os.environ["FAKE_UDID"].lower(), "state": states[0],
                   "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType." + model}}
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + os.environ.get("FAKE_IOS_VERSION", "26-5")
        print(json.dumps({{"devices": {{runtime: [device]}}}}))
    elif arguments[:3] == ["simctl", "io", arguments[2]] and arguments[3] == "screenshot":
        Path(arguments[4]).write_bytes(b"fake screenshot")
    elif arguments[:2] == ["simctl", "spawn"] and arguments[3:5] == ["notifyutil", "-p"]:
        sys.exit(int(os.environ.get("FAKE_NOTIFY_EXIT", "0")))
    elif arguments[:2] == ["simctl", "spawn"] and arguments[3:5] == ["launchctl", "list"]:
        import time
        time.sleep(float(os.environ.get("FAKE_LAUNCHCTL_SECONDS", "0")))
        listing = Path(os.environ["FAKE_LAUNCHCTL"])
        print(listing.read_text() if listing.exists() else {listing!r}, end="", flush=True)
        time.sleep(float(os.environ.get("FAKE_LAUNCHCTL_HOLD_SECONDS", "0")))  # Printed every job, then hangs.
        sys.exit(int(os.environ.get("FAKE_LAUNCHCTL_EXIT", "0")))
    elif arguments[:2] == ["simctl", "spawn"] and arguments[3:5] == ["log", "stream"]:
        import time
        with open(os.environ["FAKE_STREAM_CALLS"], "a") as calls:
            calls.write(json.dumps(arguments) + "\\n")
        if os.environ.get("FAKE_STREAM_HOLDER"):
            # Something that holds the pipe after simctl ends; simctl passes its stop on to a real stream.
            holder = os.fork()
            if holder == 0:
                os.setsid()
                time.sleep(float(os.environ.get("FAKE_STREAM_SECONDS", "30")))
                os._exit(0)
            Path(os.environ["FAKE_STREAM_HOLDER"]).write_text(str(holder))
        print('Filtering the log data using "' + arguments[-1] + '"', flush=True)
        time.sleep(float(os.environ.get("FAKE_STREAM_DELAY", "0")))
        stream = Path(os.environ["FAKE_STREAM"])
        if stream.exists():
            print(stream.read_text(), end="", flush=True)
        if os.environ.get("FAKE_STREAM_EXIT", "0") != "0":
            sys.exit(int(os.environ["FAKE_STREAM_EXIT"]))
        time.sleep(float(os.environ.get("FAKE_STREAM_SECONDS", "30")))
    elif arguments[:2] == ["simctl", "spawn"] and arguments[3:5] == ["log", "show"]:
        import time
        if Path(os.environ["FAKE_SIM_STATE"]).read_text().split(",")[0] != "Booted":
            # What simctl answered in CI run 46155950355's second attempt.
            print("An error was encountered processing the command (domain=com.apple.CoreSimulator.SimError, "
                  "code=405):\\nProcess spawn via launchd failed because device is not booted.", flush=True)
            sys.exit(149)
        # The step's log asks for signposts, SpringBoard's reads for its process, the idle waits' reads for
        # XCTest's lines; the touch log for none of them.
        if "--signpost" in arguments:
            source = "STEP_LOG"
        elif 'process == "testmanagerd"' in arguments[-1]:
            source = "LAUNCH_LOG"
        elif arguments[-1] == 'process == "SpringBoard"':
            source = "SPRINGBOARD_LOG"
        elif "_UISystemGestureWindow" in arguments[-1]:
            source = "DISMISSAL_LOG"
        elif {idle!r} in arguments[-1]:
            source = "IDLE_LOG"
        else:
            source = "TOUCH_LOG"
        time.sleep(float(os.environ.get("FAKE_" + source + "_SECONDS", "0")))
        log = Path(os.environ["FAKE_" + source])
        if log.exists():
            print(log.read_text(), end="", flush=True)
        time.sleep(float(os.environ.get("FAKE_" + source + "_HOLD_SECONDS", "0")))  # Wrote it all, then hangs.
        sys.exit(int(os.environ.get("FAKE_" + source + "_EXIT", "0")))
    else:
        sys.exit("unexpected xcrun " + " ".join(arguments))
""").format(python=sys.executable, listing=LAUNCHCTL_LISTING, idle=supervise.XCTEST_IDLE_PREDICATE)

# Host tools that print what the real ones print, then wait to be stopped, as
# `top -l` and `vm_stat -c` do between samples. Each records its pid.
FAKE_HOST_TOOL = textwrap.dedent("""\
    #!{python}
    import os, sys, time
    from pathlib import Path
    name = Path(sys.argv[0]).name
    with open(os.environ["FAKE_HOST_PIDS"], "a") as pids:
        pids.write("%s %d %s\\n" % (name, os.getpid(), " ".join(sys.argv[1:])))
    canned = Path(os.environ["FAKE_HOST_OUTPUT"]) / name
    print(canned.read_text() if canned.exists() else "", end="", flush=True)
    time.sleep(float(os.environ.get("FAKE_HOST_SECONDS", "60")))
""").format(python=sys.executable)

# `sample` writes its call graph to -file; `ps` prints one process's times.
FAKE_SAMPLE = textwrap.dedent("""\
    #!{python}
    import json, os, sys, time
    from pathlib import Path
    arguments = sys.argv[1:]
    with open(os.environ["FAKE_SAMPLE_CALLS"], "a") as calls:
        calls.write(json.dumps(arguments) + "\\n")
    # FAKE_SAMPLE_SECONDS_<duration> slows only the samples of that duration: the probe's last one second.
    time.sleep(float(os.environ.get("FAKE_SAMPLE_SECONDS_" + arguments[1], os.environ.get("FAKE_SAMPLE_SECONDS", "0"))))
    # Like `sample`, it says when it has sampled, then reads symbols before it writes.
    # FAKE_SAMPLE_EMPTY says nothing and takes no stack, as a starved sampler's heading-only call graph.
    empty = os.environ.get("FAKE_SAMPLE_EMPTY") == "1"
    if not empty:
        print("Sampling completed, processing symbols...", flush=True)
    time.sleep(float(os.environ.get("FAKE_SAMPLE_SYMBOL_SECONDS", "0")))
    code = int(os.environ.get("FAKE_SAMPLE_EXIT", "0"))
    if code == 0:
        Path(arguments[arguments.index("-file") + 1]).write_text(
            "Call graph:\\n\\nTotal number in stack (recursive counted multiple, when >=5):\\n" if empty else
            "Call graph:\\n    2000 Thread_1   DispatchQueue_1\\n")
    else:
        print("sample cannot examine process %s for unknown reasons" % arguments[0], file=sys.stderr)
    sys.exit(code)
""").format(python=sys.executable)
FAKE_TASKPOLICY = textwrap.dedent("""\
    #!{python}
    import json, os, sys
    with open(os.environ["FAKE_TASKPOLICY_CALLS"], "a") as calls:
        calls.write(json.dumps(sys.argv[1:]) + "\\n")
""").format(python=sys.executable)
FAKE_PS = textwrap.dedent("""\
    #!{python}
    import os, sys
    if sys.argv[-1] == "pid=,lstart=,comm=":
        print(os.environ.get("FAKE_APP_PS", ""))
    else:
        print("%5s   0:12.34  98.0 R    123456" % sys.argv[-1])
""").format(python=sys.executable)
# The Mac's uptime takes 3 s to read at the step's end, its second read.
FAKE_SLOW_SYSCTL = textwrap.dedent("""\
    #!{python}
    import os, sys, time
    if sys.argv[-1] != "kern.boottime":
        print("24000000")
        sys.exit(0)
    with open(os.environ["FAKE_SYSCTL_CALLS"], "a") as calls:
        calls.write("kern.boottime\\n")
    with open(os.environ["FAKE_SYSCTL_CALLS"]) as calls:
        if len(calls.read().splitlines()) > 1:
            time.sleep(3)
    print("{{ sec = 1765000000, usec = 0 }} Sat Dec  6 00:00:00 2025")
""").format(python=sys.executable)


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


# The first dismissal of the Settings link in run 493.
DEMO_TEST = "DemoGameUITests/testGameTakesTouchesAfterLinkOverLockedThemeDemo"
DEMO_SELECTOR = "SurroundUITests/" + DEMO_TEST
DEMO_CASE = "'-[SurroundUITests." + DEMO_TEST.replace("/", " ") + "]'"
DEMO_FAILURE = "XCTAssertTrue failed - A tap outside closes the popover"
DEMO_SUMMARY = {"result": "Failed", "failedTests": 1, "testFailures": [{
    "targetName": "SurroundUITests", "testIdentifierString": DEMO_TEST + "()", "failureText": DEMO_FAILURE}]}
DEMO_CONSOLE = [
    "Test Case " + DEMO_CASE + " started.",
    "    t =     0.00s Start Test at 2026-12-24 14:06:42.375",
    '    t =    65.12s Tap "PopoverDismissRegion" Other',
    "    t =    65.12s     Wait for com.honganhkhoa.Surround to idle",
    '    t =    65.12s     Find the "PopoverDismissRegion" Other',
    '    t =    65.15s     Check for interrupting elements affecting "PopoverDismissRegion" Other',
    "    t =    65.27s     Synthesize event",
    "    t =    65.59s     Wait for com.honganhkhoa.Surround to idle",
    "    t =    65.60s Checking existence of `Popover (First Match)`",
    "    t =    70.74s Checking existence of `Popover (First Match)`",
    "DemoGameUITests.swift:294: error: " + DEMO_CASE.strip("'") + " : " + DEMO_FAILURE,
    "    t =    70.95s Tear Down",
    "Test Case " + DEMO_CASE + " failed (72.518 seconds).",
]


def dismissal_lines(start, system=(.047, .463), **changes):
    """Times in seconds from Synthesize event. The tap lifts after 113 ms."""
    touch = dict(down=start + .045, lifted=start + .113, cancelled=start + .221, latent=True)
    touch.update(changes)
    rows = touch_lines("123AB", start + .043, **touch)
    rows.append(dict(rows[0], timestamp=ndjson_time(start + .220),
                     eventMessage="digitizer detached (sender 123AB) builtIn:1"))
    send = "Sending UIEvent type: 0; subtype: 0; to window: <{}: 0x1>; contextId: {}"
    for offset in system:
        rows.append(springboard_line(start + offset, send.format("_UISystemGestureWindow", "0xAB"), "EventDispatch"))
    for offset in (.049, .130):
        rows.append(xctest_line(start + offset, send.format("UIWindow", "0x2EC418ED")))
    return sorted(rows, key=lambda row: row["timestamp"])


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

    def test_tap_query_timeout_requires_the_same_test_target_and_failure_in_both_records(self):
        for target in (TAP_TARGET, '"quickMatch.board.13" Switch'):
            text = TAP_TIMEOUT.replace(TAP_TARGET, target)
            console = [line.replace(TAP_TARGET, target) for line in TAP_CONSOLE]
            evidence = supervise.tap_query_timeouts(console)
            self.assertEqual(evidence, {OWN_GAME: text})
            summary = self.query_timeout(text, OWN_GAME.split("/", 1)[1] + "()")
            attempt = dict(self.ATTEMPT, tapQueryTimeouts=evidence)
            self.assertEqual(self.decide(summary, reports=(), attempt=attempt), ([OWN_GAME], None))
            self.assertEqual(supervise.tests_needing_touch_evidence(summary, evidence), [])
            self.assertIsNone(self.decide(summary, reports=())[0])
            for other in (self.query_timeout(text), self.query_timeout(text.replace(target, '"other" Button'),
                                                                     OWN_GAME.split("/", 1)[1] + "()")):
                self.assertIsNone(self.decide(other, reports=(), attempt=attempt)[0])

    def test_tap_query_timeout_rejects_later_finds_other_activities_and_incomplete_evidence(self):
        touch = "    t = 165.73s         Synthesize event"
        for console in (
                TAP_CONSOLE[1:], TAP_CONSOLE[:-1], TAP_CONSOLE[:4] + TAP_CONSOLE[5:],
                TAP_CONSOLE[:3] + [touch] + TAP_CONSOLE[3:],
                TAP_CONSOLE[:5] + [HOME_FIND] + TAP_CONSOLE[5:],
                TAP_CONSOLE[:5] + [QUERY_TIMEOUT_STARTED] + TAP_CONSOLE[5:],
                TAP_CONSOLE[:6] + [TAP_CONSOLE[6]] + TAP_CONSOLE[6:],
                TAP_CONSOLE + TAP_CONSOLE[:1],
                [line.replace(" (retry 1)", " (retry 2)") for line in TAP_CONSOLE],
                [line.replace(TAP_TARGET, '"other" Button') if i == 4 else line
                 for i, line in enumerate(TAP_CONSOLE)],
                [line.replace("testOwnGame", "testOther") if i == 6 else line
                 for i, line in enumerate(TAP_CONSOLE)],
                [line.replace(TAP_TARGET, '"other" Cell') for line in TAP_CONSOLE],
                [line.replace(TAP_TIMEOUT, "XCTAssertTrue failed - " + TAP_TIMEOUT) for line in TAP_CONSOLE],
                [line.replace(TAP_TIMEOUT, TAP_TIMEOUT + " Retrying") for line in TAP_CONSOLE],
                [line.replace("Timed out while evaluating UI query", "process main thread busy")
                 for line in TAP_CONSOLE]):
            with self.subTest(console=console):
                self.assertEqual(supervise.tap_query_timeouts(console), {})

    def test_tap_query_timeout_keeps_crash_hang_time_and_other_failure_guards(self):
        attempt = dict(self.ATTEMPT, tapQueryTimeouts=supervise.tap_query_timeouts(TAP_CONSOLE),
                       failedTestSeconds={OWN_GAME: 273.990})
        self.assertIn("needs 374 s", self.decide(TAP_SUMMARY, reports=(), remaining=373, attempt=attempt)[1])
        self.assertIn("Surround", self.decide(TAP_SUMMARY, reports=("Surround",), attempt=attempt)[1])
        busy = dict(attempt, appNotIdle={OWN_GAME: "App event loop idle notification not received"})
        self.assertIn("did not go idle", self.decide(TAP_SUMMARY, reports=(), attempt=busy)[1])
        extra = dict(TAP_SUMMARY["testFailures"][0], failureText="XCTAssertTrue failed")
        mixed = dict(TAP_SUMMARY, testFailures=TAP_SUMMARY["testFailures"] + [extra])
        self.assertIn("XCTAssertTrue failed", self.decide(mixed, reports=(), attempt=attempt)[1])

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


class LaunchAssertionTests(unittest.TestCase):
    def test_first_eight_launches_can_fail_with_skips_in_between(self):
        summary, console, _ = launch_burst(8)
        summary["testFailures"].reverse()
        pids = supervise.launch_pids(summary)
        skip = ["Test Case '-[SurroundUITests.DeviceTests testPhone]' started.",
                "Test Case '-[SurroundUITests.DeviceTests testPhone]' skipped (0.1 seconds)."]
        self.assertEqual(supervise.recovery_pid(skip + console[:7] + skip + console[7:], pids), "20008")
        candidates, reason = supervise.rerun_candidates(summary)
        self.assertIsNone(reason)
        self.assertEqual(set(candidates), set(pids))
        self.assertEqual(supervise.rerun_seconds(candidates, {}, 300), 900)
        attempt = dict(DecisionTests.ATTEMPT, launchAssertions={"confirmed": True, "pids": pids})
        self.assertIsNone(supervise.rerun_decision(attempt, summary, None, [], False, 899, 300)[0])
        self.assertEqual(supervise.rerun_decision(attempt, summary, None, [], False, 900, 300)[0], sorted(pids))
        self.assertIsNone(supervise.launch_pids(launch_burst(9)[0]))

    def test_a_second_cause_or_ambiguous_pid_cannot_use_either_recovery(self):
        summary, _, _ = launch_burst(2)
        first, second = summary["testFailures"]
        for other in (first, dict(second, failureText=first["failureText"]),
                      dict(second, failureText=second["failureText"].replace("20001", "0")),
                      dict(second, failureText=second["failureText"].replace(
                          "Timed out while acquiring background assertion.", "No failure details provided")),
                      ASSERTION_SUMMARY["testFailures"][0], CRASH_SUMMARY["testFailures"][0]):
            mixed = dict(summary, testFailures=[first, other])
            cancelled = {supervise.selector_of(f) for f in mixed["testFailures"]}
            self.assertIsNone(supervise.rerun_candidates(mixed, cancelled)[0])
        self.assertIsNone(supervise.launch_pids(dict(summary, failedTests=3)))
        self.assertIsNone(supervise.rerun_decision(
            DecisionTests.ATTEMPT, summary, None, [], False, 1500, 300)[0])

    def test_console_must_show_an_unbroken_burst_and_a_complete_run(self):
        summary, console, _ = launch_burst(2)
        pids = supervise.launch_pids(summary)
        self.assertEqual(supervise.recovery_pid(console, pids), "20002")
        for lines in (console[7:14] + console[14:-2] + console[:7] + console[-2:],
                      console[:3] + ["    t = 0.50s Setting up automation session"] + console[3:],
                      console[:3] + [console[2]] + console[3:], console[:-2],
                      console[:-2] + ["xcodebuild: error: disconnected"] + console[-2:],
                      [line.replace("pid 20000:", "pid 20001:") for line in console],
                      [line.replace(":20000", ":20001") for line in console],
                      [line.replace(":20002", ":20000") for line in console]):
            self.assertIsNone(supervise.recovery_pid(lines, pids))

    def test_daemon_must_confirm_the_delayed_errors_and_the_next_surround_pid(self):
        summary, _, entries = launch_burst(2)
        pids = supervise.launch_pids(summary)

        def recovered(events):
            return supervise.launch_recovered(pace_log(*events).splitlines(), pids, "20002")

        self.assertTrue(recovered(entries))
        self.assertFalse(supervise.launch_recovered(pace_log(*entries).splitlines()[:-1], pids, "20002"))
        for index in range(len(entries)):
            self.assertFalse(recovered(entries[:index] + entries[index + 1:]))
        for index, change in (
                (0, {"processID": 12345}), (0, {"processImagePath": "/SpringBoard"}),
                (1, {"timestamp": ndjson_time(supervise.log_timestamp(entries[0]["timestamp"]) + 0.3)}),
                (4, {"timestamp": entries[1]["timestamp"]}),
                (5, {"timestamp": entries[1]["timestamp"]}),
                (-1, {"eventMessage": entries[-1]["eventMessage"].replace("20002", "99999")}),
                (-1, {"eventMessage": entries[-1]["eventMessage"].replace("YES", "NO")}),
                (-1, {"timestamp": entries[4]["timestamp"]})):
            altered = entries.copy()
            altered[index] = dict(altered[index], **change)
            self.assertFalse(recovered(altered))


class DemoDismissalTests(unittest.TestCase):
    def test_only_a_single_link_dismissal_with_its_own_evidence_can_rerun(self):
        failure, = DEMO_SUMMARY["testFailures"]
        evidence = {DEMO_SELECTOR: {"lateRelease": {"springBoardUpAfterLiftMS": 350}}}
        self.assertEqual(supervise.rerun_candidates(DEMO_SUMMARY, dismissals=evidence),
                         ({DEMO_SELECTOR: {"lateRelease"}}, None))
        different = dict(failure, failureText="Another assertion")
        for summary in [dict(DEMO_SUMMARY, failedTests=2),
                        dict(DEMO_SUMMARY, testFailures=[failure, failure]),
                        dict(DEMO_SUMMARY, testFailures=[failure, different]),
                        dict(DEMO_SUMMARY, testFailures=[different]),
                        dict(DEMO_SUMMARY, testFailures=[dict(failure, targetName="Other")])]:
            with self.subTest(summary=summary):
                self.assertIsNone(supervise.rerun_candidates(summary, dismissals=evidence)[0])
        largest = "GameControlUITests/testAtTheLargestTextSizeAHoldOpensThePopover"
        summary = dict(DEMO_SUMMARY, testFailures=[dict(failure, testIdentifierString=largest + "()")])
        other = {"SurroundUITests/" + largest: evidence[DEMO_SELECTOR]}
        self.assertIsNone(supervise.rerun_candidates(summary, dismissals=other)[0])
        self.assertIsNone(supervise.rerun_candidates(DEMO_SUMMARY, dismissals=other)[0])

    def test_late_release_still_needs_time_and_a_clean_run(self):
        def decide(remaining=173, reports=(), **changes):
            attempt = dict(DecisionTests.ATTEMPT, failedTestSeconds={DEMO_SELECTOR: 72.518}, **changes)
            return supervise.rerun_decision(attempt, DEMO_SUMMARY, None, reports, False, remaining, 300,
                                            dismissals={DEMO_SELECTOR: {"lateRelease": {"sender": "0x1"}}})

        self.assertEqual(decide(), ([DEMO_SELECTOR], None))
        self.assertIsNone(decide(remaining=172)[0])
        self.assertIsNone(decide(reports=[{"process": "Surround", "bundleID": None}])[0])
        self.assertIsNone(decide(externalSignal=15)[0])
        self.assertIsNone(decide(stoppedAtDeadline=True)[0])
        self.assertIsNone(decide(consoleMarkers={"executionTimeAllowanceFailures": 1})[0])
        busy = {DEMO_SELECTOR: "App event loop idle notification not received"}
        self.assertIn("may be a hang", decide(appNotIdle=busy)[1])

    def test_only_the_final_tap_before_the_matching_assertion_counts(self):
        # An earlier opening and a later poll are both normal.
        earlier = [line.replace("65.", "55.") for line in DEMO_CONSOLE[2:9]]
        lines = DEMO_CONSOLE[:2] + earlier + DEMO_CONSOLE[2:]
        start = supervise.local_seconds("2026-12-24 14:06:42.375")
        self.assertEqual(supervise.dismissal_window(lines, DEMO_SELECTOR),
                         (start + 65.27, start + 65.59, start + 70.74))
        for old, new in [('Tap "PopoverDismissRegion" Other', "Tap Window"),
                         ("Synthesize event", "Find the Window"),
                         ("70.74s Checking existence", "70s Tap"),
                         ("65.59s", "65.26s"),
                         ("Start Test at", "Missing time"),
                         (DEMO_FAILURE, "Another failure"),
                         ("failed (72", "passed (72")]:
            with self.subTest(change=new):
                self.assertIsNone(supervise.dismissal_window([line.replace(old, new) for line in lines], DEMO_SELECTOR))
        self.assertIsNone(supervise.dismissal_window(lines, DEMO_SELECTOR + "Other"))
        self.assertIsNone(supervise.dismissal_window(lines[:-1], DEMO_SELECTOR))
        self.assertIsNone(supervise.dismissal_window(lines[:-1] + lines[-3:], DEMO_SELECTOR))

    @staticmethod
    def dispatch(**options):
        lines = supervise.touch_log_entries(touch_log(*dismissal_lines(10, **options)).splitlines())
        return supervise.dismissal_dispatch(lines, 10, 10.32, 16)

    def test_either_one_or_both_system_dispatches_may_come_after_detachment(self):
        self.assertEqual(self.dispatch()["springBoardUpAfterLiftMS"], 350)
        self.assertEqual(self.dispatch(system=(3.834, 3.839))["springBoardUpAfterLiftMS"], 3726)
        for change in [dict(system=(.047, .130)), dict(system=(.047,)), dict(latent=False),
                       dict(lifted=None), dict(touching=True), dict(drops=[10.1]), dict(cancelled=None)]:
            with self.subTest(change=change):
                self.assertIsNone(self.dispatch(**change))

    def test_the_tap_needs_one_complete_contact_and_the_same_app_window(self):
        log = touch_log(*dismissal_lines(10))
        for old, new in [("contextID: 0x2EC418ED", "contextID: 0x1"),
                         ("contextId: 0x2EC418ED", "contextId: 0x1"),
                         ("contact 2 presence: none", "contact 3 presence: none"),
                         ("detached (sender 123AB)", "detached (sender 123AC)")]:
            with self.subTest(change=new):
                events = supervise.touch_log_entries(log.replace(old, new, 1).splitlines())
                self.assertIsNone(supervise.dismissal_dispatch(events, 10, 10.32, 16))
        events = supervise.touch_log_entries(log.splitlines())
        for i in range(len(events)):
            self.assertIsNone(supervise.dismissal_dispatch(events[:i] + events[i + 1:], 10, 10.32, 16))
        self.assertIsNone(supervise.dismissal_dispatch(events, 10, 10.19, 16))
        self.assertIsNone(supervise.dismissal_dispatch(events, 10, 10.32, 10.46))
        self.assertIsNone(supervise.dismissal_dispatch(events + [(10.3, "systemGestureStateChange: 1")], 10, 10.32, 16))
        # read_window includes both whole seconds at the boundaries.
        self.assertIsNotNone(supervise.dismissal_dispatch(events + [(16.2, "digitizer attached (sender 1)")],
                                                          10, 10.32, 16))

    def test_unrelated_failures_and_incomplete_reads_leave_the_tap_unclassified(self):
        attempt = {"failures": supervise.summarize_failures(DEMO_SUMMARY)}
        with tempfile.TemporaryDirectory() as directory, mock.patch.object(supervise, "collect") as collect:
            output = Path(directory)
            (output / "console.log").write_text("\n".join(DEMO_CONSOLE))

            def report(first, left=100, stopped=False):
                return supervise.demo_dismissal_logs(UDID, [first], output, lambda: left, lambda: stopped)

            failure, = attempt["failures"]
            for other in [dict(failure, test="Other/test()"), dict(failure, failure="different"),
                          dict(failure, target="Other")]:
                self.assertEqual(report({"failures": [other]}), {})
            self.assertEqual(report({"failures": [failure, failure]}), {})
            self.assertIn("notRead", report(attempt, left=2)[DEMO_SELECTOR])
            self.assertIn("notRead", report(attempt, stopped=True)[DEMO_SELECTOR])
            collect.assert_not_called()
            begin = supervise.local_seconds("2026-12-24 14:06:42.375") + 65.27

            def truncated(command, path, limit, stopped):
                path.write_text(touch_log(*dismissal_lines(begin)).replace(TOUCH_LOG_END, '{"count":10,"finished":1}'))
                return {"exitCode": 0}

            collect.side_effect = truncated
            record = report(attempt)[DEMO_SELECTOR]
            self.assertIn("notRead", record)
            self.assertNotIn("lateRelease", record)

    def test_an_on_time_release_on_a_failed_rerun_keeps_its_trace_without_a_warning(self):
        begin = supervise.local_seconds("2026-12-24 14:06:42.375") + 65.27
        log = pace_log(*dismissal_lines(begin, system=(.047, .130), latent=False))

        def read(command, path, limit, stopped):
            path.write_text(log)
            return {"exitCode": 0}

        with tempfile.TemporaryDirectory() as directory, mock.patch.object(supervise, "collect", read), \
                mock.patch.object(supervise, "annotate") as warning:
            output = Path(directory)
            (output / "rerun-console.log").write_text("\n".join(DEMO_CONSOLE))
            attempts = [{}, {"failures": supervise.summarize_failures(DEMO_SUMMARY)}]
            records = supervise.demo_dismissal_logs(UDID, attempts, output, lambda: 100, lambda: False)
            record = records["rerun " + DEMO_SELECTOR]
            self.assertEqual((output / record["log"]).read_text(), log)
            self.assertNotIn("lateRelease", record)
            warning.assert_not_called()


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
        # The query keeps every disappearance, since a latent cancel has no contact
        # left; only the parser asks for a contact still touching.
        self.assertIn("digitizer did disappear", supervise.TOUCH_LOG_PREDICATE)
        self.assertNotIn("touching;", supervise.TOUCH_LOG_PREDICATE)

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

    def test_the_reasons_of_skipped_tests_are_read_from_the_console(self):
        with tempfile.TemporaryDirectory() as directory:
            console = Path(directory) / "console.log"
            for lines, reasons in (
                    (skip_lines(), "Requires the actual compact Messages root; run on an iPhone or Duo Closed"),
                    (skip_lines() * 2 + ["/a/B.swift:1: -[T.B testC] : Test skipped - iPad only."],
                     "Requires the actual compact Messages root; run on an iPhone or Duo Closed; iPad only"),
                    (["/a/B.swift:1: -[T.B testC] : Test skipped",
                      "Test Case '-[T.B testC]' skipped (0.013 seconds)."], "")):
                console.write_bytes("\n".join(["Test Suite 'Selected tests' started"] + lines + [""]).encode() + b"\xff")
                self.assertEqual(supervise.skip_reasons(console), reasons)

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


class DiagnosticsTests(unittest.TestCase):
    """What the supervisor records beside a step: host samples, test windows and the stall watch."""

    def test_top_samples_keep_spaces_in_times_and_commands_and_widening_columns(self):
        samples = supervise.parse_top(TOP_OUTPUT.splitlines(True))
        self.assertEqual(len(samples), 3)
        busy = samples[1]
        self.assertEqual(busy["at"], datetime(2026, 12, 6, 8, 55, 57).timestamp())
        self.assertEqual((busy["load"], busy["idle"], busy["unusedMB"], busy["swapins"], busy["swapouts"]),
                         (4.5, 20.0, 1536.0, 3, 7))
        self.assertEqual(busy["processes"], [("Surround", 95.5), ("kernel_task", 25.5), ("Google Chrome He", 11.5)])
        self.assertEqual(supervise.megabytes("2816K"), 2.75)
        self.assertIsNone(supervise.megabytes("lots"))

    def test_top_summary_leaves_out_the_first_sample_and_reads_a_window(self):
        samples = supervise.parse_top(TOP_OUTPUT.splitlines(True))
        summary = supervise.summarize_top(samples)
        self.assertEqual(summary["samples"], 2)
        self.assertEqual(summary["idleCPUPercent"], {"min": 20.0, "p10": 20.0, "median": 20.0})
        self.assertEqual(summary["loadAverage1Minute"], {"median": 2.25, "max": 4.5})
        self.assertEqual(summary["unusedMemoryMB"], {"min": 700, "median": 700})
        self.assertEqual((summary["swapins"], summary["swapouts"]), (3, 7))
        self.assertEqual(summary["busiest"][0], {"command": "Surround", "meanCPUPercent": 50.0, "maxCPUPercent": 95.5})
        self.assertEqual([entry["command"] for entry in summary["busiest"]], ["Surround", "kernel_task", "Google Chrome He"])
        window = supervise.summarize_top(samples, datetime(2026, 12, 6, 8, 56).timestamp(),
                                         datetime(2026, 12, 6, 8, 56, 5).timestamp(), busiest=0)
        self.assertEqual((window["samples"], window["idleCPUPercent"]["min"]), (1, 80.0))
        self.assertNotIn("busiest", window)
        self.assertEqual(supervise.summarize_top(samples[:1]), {"samples": 0})

    def test_top_leaves_out_rows_beyond_the_host_and_sums_each_command(self):
        # A third sample, in which a short-lived process claims more than the host has, as xpcproxy_sim did
        # at 770 million percent on a hosted runner, and two processes share a name.
        more = TOP_OUTPUT + """Processes: 612 total, 3 running, 609 sleeping, 3051 threads 
2026/12/06 08:56:07
Load Avg: 2.25, 3.50, 3.40 
CPU usage: 10.00% user, 10.00% sys, 80.00% idle 

PID    COMMAND          %CPU      TIME     STATE    MEM  
88     xpcproxy_sim     770362852 00:00.00 unknown  0B   
624    diagnosticd      60.5      01:00.00 running  20M  
625    diagnosticd      40.0      01:00.00 running  20M  
623    Surround         2.0       173 hrs  sleeping 821M  
"""
        summary = supervise.summarize_top(supervise.parse_top(more.splitlines(True)), most=500)
        self.assertEqual((summary["samples"], summary["rowsOverHostCPU"]), (3, 1))
        # Both diagnosticd rows of one sample are one sum, for the mean and the maximum alike.
        self.assertEqual(summary["busiest"][:2], [
            {"command": "Surround", "meanCPUPercent": 34.0, "maxCPUPercent": 95.5},
            {"command": "diagnosticd", "meanCPUPercent": 33.5, "maxCPUPercent": 100.5}])
        self.assertNotIn("xpcproxy_sim", [entry["command"] for entry in summary["busiest"]])
        # By default the limit is 100% for each of the host's logical processors: with one, Surround's 95.5
        # stays and xpcproxy_sim and a diagnosticd row of 150.5 go; with two, the diagnosticd row stays.
        busier = more.replace("624    diagnosticd      60.5 ", "624    diagnosticd      150.5")
        for processors, over in ((1, 2), (2, 1), (None, 2)):
            with self.subTest(processors=processors), \
                    mock.patch.object(supervise.os, "cpu_count", return_value=processors):
                self.assertEqual(supervise.summarize_top(supervise.parse_top(busier.splitlines(True)))[
                    "rowsOverHostCPU"], over)
        # Each row is held to the limit, not a command's sum: Surround's 95.5, xpcproxy_sim and one diagnosticd.
        self.assertEqual(supervise.summarize_top(supervise.parse_top(more.splitlines(True)), most=50)[
            "rowsOverHostCPU"], 3)

    def stamped_vm_stat(self, start=1765011350, lines=None):
        return ["{} {}\n".format(supervise.utc_stamp(start + 5 * index), line)
                for index, line in enumerate(VM_STAT_OUTPUT.splitlines() if lines is None else lines)]

    def test_vm_stat_rows_count_each_interval_and_the_time_it_arrived(self):
        # vm_stat prints its header again every 21 rows, and the row after each header counts since boot.
        # These print pageins in K, so the interval that ends at the second one cannot be told and is left out.
        banner, header, since_boot, interval = VM_STAT_OUTPUT.splitlines()
        page, rows, left_out = supervise.parse_vm_stat(self.stamped_vm_stat(
            lines=[banner, header, since_boot, interval, interval, banner, header, since_boot, interval]))
        self.assertEqual(page, 16384)
        self.assertEqual([when for when, _ in rows], [1765011350 + 15, 1765011350 + 20, 1765011350 + 40])
        self.assertEqual(left_out, [1765011350 + 35])
        self.assertEqual((rows[0][1]["faults"], rows[0][1]["pageins"]), (6641, 26))
        self.assertEqual((supervise.vm_count("46190M"), supervise.vm_count("7257195K")),
                         (46190 * 10 ** 6, 7257195 * 10 ** 3))
        summary = supervise.summarize_vm_stat(page, rows, left_out=left_out)
        self.assertEqual((summary["intervals"], summary["intervalsLeftOut"]), (3, 1))
        self.assertEqual(summary["freeMB"], {"min": 160, "median": 160})
        self.assertEqual(summary["pageins"], {"total": 78, "maxInInterval": 26})
        self.assertEqual(summary["swapouts"], {"total": 6, "maxInInterval": 2})
        self.assertEqual(summary["compressorMB"], {"max": 13344})
        self.assertEqual(supervise.summarize_vm_stat(page, rows, 0, 1, left_out), {"intervals": 0})
        self.assertEqual(supervise.summarize_vm_stat(page, rows, 1765011350 + 30, 1765011350 + 36, left_out),
                         {"intervals": 0, "intervalsLeftOut": 1})

    def test_vm_stat_recovers_the_interval_that_ends_at_each_since_boot_row(self):
        # Since-boot rows that print the six counts in full (faults and the like may be shortened): the
        # second one's counts less the first's and the two intervals' are the interval that ended at it.
        banner, header, _, interval = VM_STAT_OUTPUT.splitlines()
        gauges = "   10421   375904     2365   385450        0   418644       28   46190M 7257195K   29323M 1541979K  198059K      228276    535443  1964390   854053"

        def since_boot(dcomprs, comprs, pageins, pageout, swapins, swapouts):
            return gauges + "".join(" {:>8}".format(count) for count in (dcomprs, comprs, pageins, pageout,
                                                                          swapins, swapouts))

        # The intervals add 202, 0, 52, 6, 0 and 4; the one that ends at the second row adds 7, 5, 40, 1, 0, 4.
        first, second = since_boot(1000, 2000, 3000, 400, 50, 60), since_boot(1209, 2005, 3092, 407, 50, 68)
        page, rows, left_out = supervise.parse_vm_stat(self.stamped_vm_stat(
            lines=[banner, header, first, interval, interval, banner, header, second, interval]))
        self.assertEqual(([when for when, _ in rows], left_out),
                         ([1765011350 + 15, 1765011350 + 20, 1765011350 + 35, 1765011350 + 40], []))
        self.assertEqual(rows[2][1], {"dcomprs": 7, "comprs": 5, "pageins": 40, "pageout": 1, "swapins": 0,
                                      "swapouts": 4})
        summary = supervise.summarize_vm_stat(page, rows, left_out=left_out)
        self.assertEqual((summary["intervals"], "intervalsLeftOut" in summary), (4, False))
        self.assertEqual(summary["pageins"], {"total": 118, "maxInInterval": 40})
        # Free memory and the compressor come from the other rows.
        self.assertEqual((summary["freeMB"], summary["compressorMB"]), ({"min": 160, "median": 160}, {"max": 13344}))
        # A row between that cannot be read or is of another width, a count shortened to K, or counts that went
        # back leave it out.
        unread = interval.replace("10215", "x")
        wide = interval + "        7"
        shortened = since_boot(1209, 2005, "3092K", 407, 50, 68)
        back = since_boot(1209, 2005, 3000, 407, 50, 68)
        for lines in ([banner, header, first, interval, unread, banner, header, second],
                      [banner, header, first, interval, wide, banner, header, second],
                      [banner, header, first, interval, interval, banner, header, shortened],
                      [banner, header, first, interval, interval, banner, header, back]):
            with self.subTest(lines=lines[4:]):
                _, rows, left_out = supervise.parse_vm_stat(self.stamped_vm_stat(lines=lines))
                self.assertEqual(left_out, [1765011350 + 35])
                self.assertNotIn(1765011350 + 35, [when for when, _ in rows])
        # A since-boot row that cannot be read is still the since-boot row: the next row is an interval, the
        # interval that ends at the next since-boot row is left out, and the one after is recovered again.
        third = since_boot(1315, 2008, 3128, 411, 50, 72)
        _, rows, left_out = supervise.parse_vm_stat(self.stamped_vm_stat(
            lines=[banner, header, first.replace("10421", "x"), interval, interval, banner, header, second,
                   interval, banner, header, third]))
        self.assertEqual([when for when, _ in rows],
                         [1765011350 + 15, 1765011350 + 20, 1765011350 + 40, 1765011350 + 55])
        self.assertEqual(left_out, [1765011350 + 35])
        self.assertEqual(rows[3][1], {"dcomprs": 5, "comprs": 3, "pageins": 10, "pageout": 1, "swapins": 0,
                                      "swapouts": 2})
        # When it is not the first, the interval that ended at it is left out as well, and one whose time cannot
        # be read is not counted.
        unread_second = second.replace("10421", "x")
        _, rows, left_out = supervise.parse_vm_stat(self.stamped_vm_stat(
            lines=[banner, header, first, interval, interval, banner, header, unread_second, interval, banner,
                   header, third]))
        self.assertEqual(([when for when, _ in rows], left_out),
                         ([1765011350 + 15, 1765011350 + 20, 1765011350 + 40], [1765011350 + 35, 1765011350 + 55]))
        stamped = self.stamped_vm_stat(
            lines=[banner, header, first, interval, interval, banner, header, second, interval, banner, header, third])
        stamped[7] = "not-a-stamp " + second + "\n"
        _, rows, left_out = supervise.parse_vm_stat(stamped)
        self.assertEqual(([when for when, _ in rows], left_out),
                         ([1765011350 + 15, 1765011350 + 20, 1765011350 + 40], [1765011350 + 55]))
        # A line of another width where the since-boot row belongs is no row. It may have been that row or a
        # stray line before it, so the row after it is taken for the since-boot row and left out, and nothing is
        # counted from it: no interval holds counts since boot. The next since-boot row starts the count again,
        # also when the row taken for one could not be read, and in the first block too. A line of another width
        # between rows is lost, and only the interval that ends at the next since-boot row is left out: the one
        # after it is recovered again.
        fourth = since_boot(1416, 2008, 3154, 414, 50, 74)
        for lines, given, lost in (
                ([banner, header, first, interval, interval, banner, header, second.rsplit(" ", 1)[0], interval,
                  interval, banner, header, third, banner, header, fourth], [15, 20, 45, 75], [40, 60]),
                ([banner, header, first, interval, banner, header, "vm_stat: an error", unread_second, interval,
                  banner, header, third, banner, header, fourth], [15, 40, 70], [35, 55]),
                ([banner, header, "vm_stat: an error", first.replace("10421", "x"), interval, banner, header, second,
                  banner, header, third], [20, 50], [35]),
                ([banner, header, first, interval, wide, banner, header, second, banner, header, third],
                 [15, 50], [35])):
            with self.subTest(lines=lines[5:]):
                _, rows, left_out = supervise.parse_vm_stat(self.stamped_vm_stat(lines=lines))
                self.assertEqual(([when - 1765011350 for when, _ in rows], [when - 1765011350 for when in left_out]),
                                 (given, lost))

    def test_host_summary_reads_each_failed_test_window(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder)
            (output / "host-top.txt").write_text(TOP_OUTPUT)
            (output / "host-vm_stat.txt").write_text("".join(self.stamped_vm_stat()))
            attempts = [{"failedTestStarts": {SELECTOR: datetime(2026, 12, 6, 8, 55, 54).timestamp()},
                         "failedTestSeconds": {SELECTOR: 4.0, QUERY_SELECTOR: 9.0}},
                        {"failedTestStarts": {SELECTOR: 1765011360.0}, "failedTestSeconds": {SELECTOR: 10.0}}]
            windows = supervise.failed_test_windows(attempts)
            self.assertEqual([label for label, _, _ in windows], [SELECTOR, "rerun " + SELECTOR])
            summary = supervise.HostSampler(output, 60).summary(windows)
        first, rerun = summary["failedTests"]
        self.assertEqual((first["test"], first["top"]["samples"], first["top"]["idleCPUPercent"]["min"]),
                         (SELECTOR, 1, 20.0))
        self.assertEqual([entry["command"] for entry in first["top"]["busiest"]], ["Surround", "kernel_task", "Google Chrome He"])
        self.assertEqual((rerun["vm_stat"]["intervals"], rerun["top"]["samples"]), (1, 0))
        self.assertEqual(summary["top"]["samples"], 2)
        missing = supervise.HostSampler(Path("/nonexistent"), 60).summary([])
        self.assertIn("error", missing["top"])
        self.assertIn("error", missing["vm_stat"])
        # An interval left out is counted for the step and for a failed test whose window holds it.
        banner, header, since_boot, interval = VM_STAT_OUTPUT.splitlines()
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder)
            (output / "host-vm_stat.txt").write_text("".join(self.stamped_vm_stat(
                lines=[banner, header, since_boot, interval, interval, banner, header, since_boot, interval])))
            summary = supervise.HostSampler(output, 60).summary(
                [("around", 1765011350 + 30, 1765011350 + 36), ("before", 1765011350 + 10, 1765011350 + 20)])
        self.assertEqual((summary["vm_stat"]["intervals"], summary["vm_stat"]["intervalsLeftOut"]), (3, 1))
        around, before = summary["failedTests"]
        self.assertEqual((around["vm_stat"], before["vm_stat"]["intervals"], "intervalsLeftOut" in before["vm_stat"]),
                         ({"intervals": 0, "intervalsLeftOut": 1}, 2, False))

    def test_own_game_process_requires_one_exact_simulator_installation(self):
        others = "\n".join([APP_PS.replace(UDID, "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"),
                            APP_PS.replace("FC405C8B-A226-4FB4-AF44-CA12C58C3CC1", "dead"),
                            APP_PS + "UITests-Runner", "4555 Surround", APP_PS.rsplit("/", 1)[0]])
        with mock.patch.object(supervise.subprocess, "run") as ps:
            ps.return_value.stdout = others
            self.assertEqual(supervise.simulator_app_process(UDID)[:2], (None, "missing"))
            ps.return_value.stdout += "\n" + APP_PS
            process, outcome, seconds = supervise.simulator_app_process(UDID)
            self.assertEqual(outcome, "found")
            self.assertGreaterEqual(seconds, 0)
            self.assertEqual(process[:2], (APP_PID, "Tue Dec 22 10:57:41 2026"))
            self.assertIn("Test Runner", process[-1])
            ps.return_value.stdout += "\n" + APP_PS.replace(str(APP_PID), "7123")
            self.assertEqual(supervise.simulator_app_process(UDID)[:2], (None, "ambiguous"))
            ps.side_effect = subprocess.TimeoutExpired("ps", 2)
            self.assertEqual(supervise.simulator_app_process(UDID)[:2], (None, "timeout"))
            ps.side_effect = OSError("ps unavailable")
            self.assertEqual(supervise.simulator_app_process(UDID)[:2], (None, "error"))

    def test_springboard_identity_requires_the_selected_job_and_executable(self):
        path = "/Library/Developer/iOS 26.5.simruntime/Contents/Resources/RuntimeRoot/System/Library/CoreServices/SpringBoard.app/SpringBoard"
        row = f" {SPRINGBOARD_PID} Tue Dec 22 10:57:41 2026 {path}"
        with mock.patch.object(supervise.subprocess, "run") as ps:
            ps.return_value.stdout = row
            self.assertEqual(supervise.springboard_process(SPRINGBOARD_PID)[0],
                             (SPRINGBOARD_PID, "Tue Dec 22 10:57:41 2026", path))
            for other in (row + "Services", row.replace(str(SPRINGBOARD_PID), "4567"), APP_PS):
                ps.return_value.stdout = other
                self.assertEqual(supervise.springboard_process(SPRINGBOARD_PID)[:2], (None, "missing"))

    def test_simulator_jobs_name_exact_jobs_and_one_app_only(self):
        self.assertEqual(supervise.simulator_jobs(LAUNCHCTL_LISTING),
                         {"app": APP_PID, "backboardd": BACKBOARDD_PID, "SpringBoard": SPRINGBOARD_PID,
                          "testmanagerd": TESTMANAGERD_PID})
        twice = LAUNCHCTL_LISTING + "4600\t0\tUIKitApplication:com.honganhkhoa.Surround[9b2d][rb-legacy]\n"
        self.assertNotIn("app", supervise.simulator_jobs(twice))
        others = "PID\tStatus\tLabel\n-\t0\tcom.apple.backboardd\n77\t0\tcom.apple.SpringBoard.Extra\n"
        self.assertEqual(supervise.simulator_jobs(others), {})

    def test_the_touch_log_keeps_drops_and_every_cancel_but_counts_the_same_touches(self):
        for wanted in ('category == "Common" AND eventMessage CONTAINS "Digitizer event dropped"',
                       'eventMessage CONTAINS "digitizer did disappear")', 'eventMessage CONTAINS "unknown digitizer"',
                       'eventMessage BEGINSWITH "digitizer attached"', 'eventMessage BEGINSWITH "contact "'):
            self.assertIn(wanted, supervise.TOUCH_LOG_PREDICATE)
        self.assertNotIn("touching;", supervise.TOUCH_LOG_PREDICATE)
        lines = touch_log(TEARDOWN_CANCEL, UNKNOWN_DIGITIZER, DROPPED, moved(LATENT_CANCEL, sender="0x1029186E00167"),
                          DIGITIZER_GONE).splitlines()
        # A touch's attach and its contact's lines are no cancelled touch either.
        self.assertEqual(supervise.cancelled_touches(touch_log(
            moved(DRAG_ATTACHED, 1.5), moved(DRAG_DOWN, 1.5), UNKNOWN_DIGITIZER, DIGITIZER_GONE).splitlines()),
            [CANCELLED_AT])
        # A contact-less cancel of the same touchscreen, and a drop, are no cancelled touch.
        self.assertEqual(supervise.cancelled_touches(lines), [CANCELLED_AT])
        self.assertEqual(supervise.cancelled_touches([line for line in lines if "touching;" not in line]), [])
        entries = supervise.touch_log_entries(lines)
        self.assertEqual(len(entries), 5)
        self.assertEqual(entries[0][0], datetime(2026, 11, 28, 10, 24, 10, tzinfo=timezone.utc).timestamp())

    def test_only_drops_and_a_latent_cancel_in_one_touch_label_the_popovers_fault(self):
        start = datetime(2026, 11, 28, 10, 24, 4, 686000, tzinfo=timezone.utc).timestamp()
        starts, seconds = {CANCELLED_SELECTOR: start}, {CANCELLED_SELECTOR: 32.738}

        def label(*entries):
            return supervise.dropped_touch_events(supervise.touch_log_entries(touch_log(*entries).splitlines()),
                                                  starts, seconds)
        both = label(TEARDOWN_CANCEL, *DRAG_OFF)
        self.assertEqual(both, {CANCELLED_SELECTOR: {
            "droppedEvents": 2, "latentCancels": 1, "firstDropAtUTC": "2026-11-28T10:24:24.750Z", "popoverFault": True,
            "touches": [{"sender": "0x105f690000011", "attachedAtUTC": "2026-11-28T10:24:23.180Z",
                         "downAtUTC": "2026-11-28T10:24:23.182Z", "liftedAtUTC": "2026-11-28T10:24:25.505Z",
                         "cancelledAtUTC": "2026-11-28T10:24:25.613Z", "droppedEvents": 2,
                         "firstDropAtUTC": "2026-11-28T10:24:24.750Z", "lastDropAtUTC": "2026-11-28T10:24:24.770Z",
                         "latentContexts": ["0x2EC418ED"], "stillTouching": False}]}})
        # Drops in one touch and a latent destination kept by the next are not the fault.
        apart = label(*touch_lines("105F690000012", start + 10, start + 10.01, start + 10.5, start + 10.6,
                                   drops=[start + 10.2]),
                      *touch_lines("105F690000013", start + 14, start + 14.01, start + 14.2, start + 14.3, latent=True))
        self.assertEqual((apart[CANCELLED_SELECTOR]["droppedEvents"], apart[CANCELLED_SELECTOR]["latentCancels"],
                          apart[CANCELLED_SELECTOR]["popoverFault"], len(apart[CANCELLED_SELECTOR]["touches"])),
                         (1, 1, False, 2))
        self.assertFalse(label(DROPPED)[CANCELLED_SELECTOR]["popoverFault"])
        self.assertEqual(label(LATENT_CANCEL)[CANCELLED_SELECTOR],
                         {"droppedEvents": 0, "latentCancels": 1, "firstDropAtUTC": None, "popoverFault": False,
                          "touches": []})
        self.assertEqual(label(TEARDOWN_CANCEL, DIGITIZER_GONE), {})
        self.assertEqual(label(*[moved(entry, 60) for entry in DRAG_OFF]), {})

    def test_touches_run_from_their_attach_to_the_cancel_that_names_their_sender(self):
        base = datetime(2026, 11, 28, 10, 24, 4, tzinfo=timezone.utc).timestamp()
        lines = (touch_lines("105F690000020", base + 1)  # Typing: no contact goes down, and no cancel yet.
                 + touch_lines("105F690000021", base + 2, base + 2.01, base + 2.2, base + 2.3)
                 + touch_lines("105F690000022", base + 5, base + 5.01, None, None, drops=[base + 6]))
        # After an unknown digitizer both of a sender's states are cancelled, in either order: the touch ends
        # at the first, and the second adds its contact still touching and its latent destination. The typing
        # touch ends late.
        lines += [touch_lines("105F690000022", 0, cancelled=base + 7)[-1],
                  touch_lines("105F690000022", 0, cancelled=base + 7.001, latent=True, touching=True)[-1],
                  touch_lines("105F690000020", 0, cancelled=base + 8)[-1]]
        sessions = supervise.touch_sessions(supervise.touch_log_entries(touch_log(*lines).splitlines()))
        self.assertEqual([(s["sender"], s["down"] is not None, round(s["cancelled"] - base, 3), len(s["drops"]),
                           s["latentContexts"], s["stillTouching"]) for s in sessions],
                         [("0x105f690000020", False, 8, 0, [], False), ("0x105f690000021", True, 2.3, 0, [], False),
                          ("0x105f690000022", True, 7, 1, ["0x2EC418ED"], True)])
        # The other order: the state with the contact is cancelled first, and the empty one adds nothing.
        other = (touch_lines("105F690000024", base + 10, base + 10.01, None, base + 10.5, touching=True)
                 + [touch_lines("105F690000024", 0, cancelled=base + 10.5)[-1]])
        session, = supervise.touch_sessions(supervise.touch_log_entries(touch_log(*other).splitlines()))
        self.assertEqual((round(session["cancelled"] - base, 3), session["latentContexts"], session["stillTouching"]),
                         (10.5, [], True))
        # The drop came while the latest touch was live; one between touches belongs to none.
        lonely = touch_lines("105F690000023", base + 9, base + 9.01, base + 9.2, base + 9.3)
        lonely.append(dict(lonely[0], timestamp=ndjson_time(base + 9.5), eventMessage=DROPPED["eventMessage"]))
        sessions = supervise.touch_sessions(supervise.touch_log_entries(touch_log(*lonely).splitlines()))
        self.assertEqual(sessions[0]["drops"], [])

    def test_minute_ticks_name_each_late_one_with_its_test(self):
        minute = datetime(2026, 11, 28, 10, 25, tzinfo=timezone.utc).timestamp()
        windows = [{"test": "A", "outcome": "passed", "start": minute - 50, "end": minute + 30},
                   {"test": "B", "outcome": "failed", "start": minute + 40, "end": minute + 100}]
        ticks = lambda *lines: supervise.minute_ticks(
            supervise.touch_log_entries(touch_log(*lines).splitlines()), windows)
        # On time is 33 ms before the minute; 21.5 s late in B; 2 s late between tests.
        record = ticks(springboard_line(minute - 0.033), springboard_line(minute + 60 + 21.5),
                       springboard_line(minute + 120 + 2), springboard_line(minute + 170.5, MINUTE_UNCHANGED))
        self.assertEqual(record, {
            "line": "Handle mach timer callback", "ticks": 3, "firstAtUTC": "2026-11-28T10:24:59.967Z",
            "lastAtUTC": "2026-11-28T10:27:02.000Z", "maxLateSeconds": 21.5,
            "late": [{"atUTC": "2026-11-28T10:26:21.500Z", "lateSeconds": 21.5, "test": "B", "outcome": "failed"},
                     {"atUTC": "2026-11-28T10:27:02.000Z", "lateSeconds": 2.0, "test": None, "outcome": None}],
            "longestGapSeconds": 81.533, "missedMinutes": []})
        # A tick held across a whole minute stands for both and reads as on time; the minute no tick stood for
        # is listed with the test running then.
        record = ticks(springboard_line(minute - 0.033), springboard_line(minute + 120.4),
                       springboard_line(minute + 180 - 0.033))
        self.assertEqual((record["late"], record["longestGapSeconds"]), ([], 120.433))
        self.assertEqual(record["missedMinutes"], [{
            "firstMissedUTC": "2026-11-28T10:26:00.000Z", "minutes": 1, "tickBeforeUTC": "2026-11-28T10:24:59.967Z",
            "tickAfterUTC": "2026-11-28T10:27:00.400Z", "test": "B", "outcome": "failed"}])
        # iOS 18.6 logs no callback; its time-unchanged line stands in.
        record = ticks(springboard_line(minute + 0.04, MINUTE_UNCHANGED), springboard_line(minute + 60 - 0.044, MINUTE_UNCHANGED))
        self.assertEqual((record["line"], record["ticks"], record["late"], record["maxLateSeconds"]),
                         (MINUTE_UNCHANGED, 2, [], 0.04))
        self.assertEqual(ticks(), {"line": None, "ticks": 0})

    def test_the_step_counts_every_touch_and_lists_those_that_dropped_or_kept_a_gesture(self):
        base = datetime(2026, 11, 28, 10, 24, 4, tzinfo=timezone.utc).timestamp()
        windows = [{"test": "A", "outcome": "passed", "start": base, "end": base + 20}]
        lines = (touch_lines("105F690000030", base + 1)
                 + touch_lines("105F690000031", base + 2, base + 2.01, base + 2.2, base + 2.3)
                 + touch_lines("105F690000032", base + 5, base + 5.01, base + 7, base + 7.1, drops=[base + 6.6],
                               latent=True)
                 + touch_lines("105F690000033", base + 25, base + 25.01, base + 25.2, base + 25.3, latent=True))
        sessions = supervise.touch_sessions(supervise.touch_log_entries(touch_log(*lines).splitlines()))
        record = supervise.step_touches(sessions, windows)
        self.assertEqual({key: value for key, value in record.items() if key != "listed"},
                         {"touches": 4, "wentDown": 3, "withDrops": 1, "withLatentDestination": 2,
                          "dropsAndLatentInOneTouch": 1, "notListed": 0})
        self.assertEqual([(touch["sender"], touch["test"], touch["droppedEvents"]) for touch in record["listed"]],
                         [("0x105f690000032", "A", 1), ("0x105f690000033", None, 0)])

    def test_springboards_longest_silence_is_measured_inside_each_touch_that_went_down(self):
        base = datetime(2026, 11, 28, 10, 24, 4, tzinfo=timezone.utc).timestamp()
        lines = (touch_lines("105F690000040", base + 1)
                 + touch_lines("105F690000041", base + 2, base + 2.01, base + 4.3, base + 4.4, drops=[base + 3.6],
                               latent=True)
                 + touch_lines("105F690000042", base + 6, base + 6.01, base + 6.2, base + 6.3))
        sessions = supervise.touch_sessions(supervise.touch_log_entries(touch_log(*lines).splitlines()))
        times = [base + 1.5, base + 2.1, base + 2.4, base + 3.8, base + 4.35, base + 6.1, base + 6.15]
        found = supervise.touch_silences(times, sessions, base, base + 10)
        self.assertEqual([(touch["attachedAtUTC"], touch["longestSilenceSeconds"], touch["springBoardLines"])
                          for touch in found],
                         [("2026-11-28T10:24:06.000Z", 1.4, 4), ("2026-11-28T10:24:10.000Z", 0.15, 2)])
        self.assertEqual(supervise.touch_silences(times, sessions, base + 5, base + 10)[0]["attachedAtUTC"],
                         "2026-11-28T10:24:10.000Z")

    def test_percentile_takes_the_nearest_rank(self):
        self.assertIsNone(supervise.percentile([], 0.5))
        self.assertEqual(supervise.percentile([4, 1, 3, 2], 0.5), 2)
        self.assertEqual(supervise.percentile(range(1, 11), 0.9), 9)
        self.assertEqual(supervise.percentile([7], 0.1), 7)

    def test_the_stall_watch_asks_once_for_an_activity_that_stays_quiet(self):
        asked = []
        watch = supervise.StallWatch(lambda *request: asked.append(request))
        watch.feed(CANCELLED_TOUCH_STARTED, 0)
        watch.feed(APP_IDLE_WAIT, 1)
        watch.check(20.9)
        # xcodebuild's own notes are not news from the test.
        watch.feed("2026-12-05 07:12:34.567 xcodebuild[1234:5678] [MT] IDETestOperationsObserverDebug: note", 15)
        watch.check(21)
        self.assertEqual([request[:4] for request in asked],
                         [("appIdleWait", CANCELLED_SELECTOR, "Wait for com.honganhkhoa.Surround to idle", 20)])
        still = asked[0][4]
        self.assertTrue(still())
        watch.check(60)
        self.assertEqual(len(asked), 1)
        watch.feed('    t =    25.00s     Find the "activity.list" Other', 25)
        self.assertFalse(still())
        # The wait that stayed quiet is kept, from its start to the line that ended it, for its log.
        wait, = watch.idle_waits
        self.assertEqual((wait["test"], wait["endedWith"]), (CANCELLED_SELECTOR, 'Find the "activity.list" Other'))
        self.assertAlmostEqual(wait["end"] - wait["start"], 24, delta=0.05)
        self.assertAlmostEqual(wait["start"], time.time() - (time.monotonic() - 1), delta=1)
        watch.feed("    t =    25.50s     Synthesize event", 30)
        watch.check(33.9)
        watch.check(34)
        self.assertEqual([request[0] for request in asked], ["appIdleWait", "touchConfirmation"])
        # Another process's idle wait, and an activity after its test ended, ask for nothing.
        watch.feed(SPRINGBOARD_IDLE_WAIT, 40)
        watch.check(100)
        watch.feed(CANCELLED_TOUCH_FAILED, 101)
        watch.feed(APP_IDLE_WAIT, 102)
        watch.check(200)
        self.assertEqual(len(asked), 2)
        # A scaled watch asks sooner.
        waits = []
        scaled = supervise.StallWatch(lambda *request: asked.append(request), 0.05, waits)
        scaled.feed(CANCELLED_TOUCH_STARTED, 0)
        scaled.feed(APP_IDLE_WAIT, 0)
        scaled.check(1)
        self.assertEqual(len(asked), 3)
        # A wait under way when its attempt ends ends with it.
        scaled.close(3)
        self.assertEqual((len(waits), waits[0]["endedWith"]), (1, None))
        self.assertAlmostEqual(waits[0]["end"] - waits[0]["start"], 3, delta=0.05)
        # Only the app's idle waits are kept.
        self.assertEqual(len(watch.idle_waits), 1)

    def test_springboard_focus_keeps_one_timer_through_rotation_notifications(self):
        # In run 514 the query had been pending for 13 s when the interface turned.
        asked = []
        watch = supervise.StallWatch(lambda *args: asked.append(args), watch_springboard_focus=True)
        watch.feed("Test Case '-[SurroundUITests.GameContinuityUITests "
                   "testALongChatKeepsItsPlaceAcrossNativeRotation]' started.", 0)
        watch.feed("    t =    73.57s Setting device orientation to Portrait", 1)
        watch.feed("    t =    73.58s     Device orientation changed to Portrait", 1.01)
        watch.feed("    t =    86.50s     Interface orientation changed to Portrait", 14)
        watch.check(30.99)
        self.assertEqual(asked, [])
        watch.check(31)
        watch.check(60)
        request, = asked
        self.assertEqual(request[:4], ("springBoardFocus", "SurroundUITests/GameContinuityUITests/"
                                       "testALongChatKeepsItsPlaceAcrossNativeRotation",
                                       "Setting device orientation to Portrait", 30))
        self.assertTrue(request[4]())
        watch.feed(APP_IDLE_WAIT, 61)
        self.assertFalse(request[4]())
        watch.check(81)
        self.assertEqual(asked[-1][0], "appIdleWait")

    def test_springboard_focus_expires_on_error_and_does_not_carry_over_between_tests(self):
        asked = []
        watch = supervise.StallWatch(lambda *args: asked.append(args), watch_springboard_focus=True)
        started = ("Test Case '-[SurroundUITests.ProfileUITests "
                   "testCompactAccountMenuPushesOwnProfileAndOpensSettings]' started.")
        check = '    t =   165.22s     Check for interrupting elements affecting "Done" Button'
        watch.feed(started, 0)
        watch.feed(check, 1)
        watch.check(31)
        request, = asked
        self.assertEqual(request[:4], ("springBoardFocus", "SurroundUITests/ProfileUITests/"
                                       "testCompactAccountMenuPushesOwnProfileAndOpensSettings",
                                       'Check for interrupting elements affecting "Done" Button', 30))
        self.assertTrue(request[4]())
        watch.feed("SurroundJourneyUITestCase.swift:366: error: -[SurroundUITests.ProfileUITests "
                   "testCompactAccountMenuPushesOwnProfileAndOpensSettings] : Failed to get list of active "
                   "applications: Timed out while fetching attributes 'XC_kAXXCAttributeFocusedApplications'", 66)
        self.assertFalse(request[4]())
        # Run 523 stalled while setting portrait, before any orientation change or launch.
        link = "Test Case '-[SurroundUITests.SurroundUITests testAGameThatComesAsHomeIsLeftShowsThereLater]' started."
        watch.feed(link, 70)
        watch.feed("    t =     0.08s Setting device orientation to Portrait", 71)
        watch.check(101)
        self.assertEqual(asked[-1][:2], ("springBoardFocus", "SurroundUITests/SurroundUITests/"
                                         "testAGameThatComesAsHomeIsLeftShowsThereLater"))
        self.assertTrue(asked[-1][4]())
        watch.feed(link, 102)
        self.assertFalse(asked[-1][4]())
        watch.check(140)
        self.assertEqual(len(asked), 2)

    def test_springboard_focus_requires_opt_in_and_a_current_orientation_or_interruption_check(self):
        orient = "    t =   1.00s Setting device orientation to Landscape Left"
        check = '    t =   1.00s Check for interrupting elements affecting "Done" Button'
        changed = "    t =   2.00s Interface orientation changed to Landscape Right"
        for enabled, lines in [
                (False, [OWN_GAME_STARTED, orient]),
                (False, [OWN_GAME_STARTED, check]),
                (True, [orient]),
                (True, [OWN_GAME_STARTED, changed]),
                (True, [OWN_GAME_STARTED, check, changed]),
                (True, [OWN_GAME_STARTED, orient, HOME_FIND]),
                (True, [CANCELLED_TOUCH_STARTED, check, CANCELLED_TOUCH_FAILED])]:
            with self.subTest(enabled=enabled, lines=lines):
                request = mock.Mock()
                watch = (supervise.StallWatch(request, watch_springboard_focus=True) if enabled
                         else supervise.StallWatch(request))
                for now, line in enumerate(lines):
                    watch.feed(line, now)
                watch.check(60)
                request.assert_not_called()

    def test_keyboard_watch_reserves_its_capture_for_the_search_and_traces_every_long_wait(self):
        for selector in (KEYBOARD_SELECTOR, None):
            asked = []
            watch = supervise.StallWatch(lambda *args: asked.append(args[0]), watch_keyboard_idle=selector)
            watch.feed(KEYBOARD_STARTED.replace("ActivityBarUITests", "OtherUITests"), 0)
            watch.feed(SEARCH_TAP, 0.5)
            watch.feed(APP_IDLE_WAIT, 1)
            watch.check(21)
            watch.feed(KEYBOARD_STARTED, 30)
            watch.feed(APP_IDLE_WAIT, 31)  # A slow launch gets an ordinary capture.
            watch.check(51)
            watch.feed(SEARCH_FIND, 51.5)
            watch.feed(APP_IDLE_WAIT, 52)
            watch.check(71.9)
            watch.feed(APP_IDLE_WAIT, 72)
            watch.check(92)
            watch.check(93)
            watch.feed(NOT_IDLE, 132)
            watch.feed(APP_IDLE_WAIT, 133)
            watch.check(153)
            watch.close(193)
            watch.reset()
            self.assertIsNone(watch.test_started)
            self.assertFalse(watch.keyboard_armed)
            watch.feed(KEYBOARD_STARTED, 200)
            watch.feed(SEARCH_TAP, 201)
            watch.feed(APP_IDLE_WAIT, 202)
            watch.check(222)
            enabled = selector is not None
            first = "keyboardIdleWait" if enabled else "appIdleWait"
            self.assertEqual(asked, ["appIdleWait", "appIdleWait", first, "appIdleWait", "appIdleWait"])
            self.assertEqual(["keyboardStart" in w for w in watch.idle_waits], [False] + [enabled] * 4)
            if enabled:
                _, launch, wait, later, rerun = watch.idle_waits
                self.assertAlmostEqual(wait["start"] - wait["keyboardStart"], 42, delta=0.05)
                self.assertEqual(launch["keyboardStart"], wait["keyboardStart"])
                self.assertEqual(later["keyboardStart"], wait["keyboardStart"])
                self.assertNotEqual(rerun["keyboardStart"], wait["keyboardStart"])

    def test_keyboard_watch_rearms_after_an_attempt_without_a_long_search_wait(self):
        asked = []
        selector = KEYBOARD_SELECTOR.replace("testTheBarHidesWithTheKeyboard", "testRenamed")
        started = KEYBOARD_STARTED.replace("testTheBarHidesWithTheKeyboard", "testRenamed")
        watch = supervise.StallWatch(lambda *args: asked.append(args[0]), watch_keyboard_idle=selector)
        watch.feed(started, 0)
        watch.feed(SEARCH_FIND, 1)
        watch.feed(SPRINGBOARD_IDLE_WAIT, 2)
        watch.check(22)
        watch.feed(started.replace("started.", "failed (23.000 seconds)."), 23)
        self.assertIsNone(watch.test_started)
        self.assertFalse(watch.keyboard_armed)
        watch.feed(started, 30)
        watch.feed(APP_IDLE_WAIT, 31)
        watch.check(51)
        watch.feed(SEARCH_TAP, 52)
        watch.feed(APP_IDLE_WAIT, 53)
        watch.check(73)
        self.assertEqual(asked, ["appIdleWait", "keyboardIdleWait"])

    def test_keyboard_trace_keeps_its_slot_and_counts_only_the_wait_even_with_longer_waits(self):
        waits = [dict(test=CANCELLED_SELECTOR, start=n, end=n + 60, endedWith=None)
                 for n in range(0, 600, 100)]
        waits.extend(dict(test=KEYBOARD_SELECTOR, keyboardStart=attempt, start=start, end=end, endedWith=None)
                     for attempt, start, end in [(600, 601, 622), (600, 645, 670), (600, 675, 710), (800, 810, 850)])
        request, reply = [pair[1] for pair in supervise.XCTEST_IDLE_LINES[:2]]
        lines = [(613, request), (614, reply), (644.8, request), (663, "snapshot"), (671, reply),
                 (676, request), (700, reply), (811, request)]
        with tempfile.TemporaryDirectory() as output, \
                mock.patch.object(supervise, "read_window", return_value=(lines, {}, None)) as read:
            records = supervise.idle_wait_logs(UDID, waits, Path(output), lambda: 600, lambda: False, keep=False)
        self.assertEqual(read.call_count, supervise.IDLE_WAIT_READS)
        self.assertEqual(read.call_args_list[0].args[:4], (UDID, 599, 726, supervise.KEYBOARD_PREDICATE))
        self.assertEqual(read.call_args_list[1].args[:4], (UDID, 799, 866, supervise.KEYBOARD_PREDICATE))
        launch, first, later, rerun, *others = records["longest"]
        self.assertEqual(launch["log"], "xctest-idle-log-1.ndjson")
        self.assertEqual((first["log"], later["log"]), (launch["log"], launch["log"]))
        self.assertEqual(rerun["log"], "xctest-idle-log-2.ndjson")
        self.assertEqual(sum("query" in r for r in records["longest"]), supervise.IDLE_WAIT_READS)
        self.assertEqual(len(others), supervise.IDLE_WAIT_READS - 2)
        self.assertEqual((first["counts"]["animationsIdleRequests"], first["counts"]["animationsIdleReplies"]),
                         (1, 0))
        self.assertEqual((later["counts"]["animationsIdleRequests"], later["counts"]["animationsIdleReplies"]),
                         (1, 1))
        self.assertEqual(rerun["animationsUnansweredSinceUTC"], supervise.utc_stamp(811))
        self.assertEqual(first["animationsUnansweredSinceUTC"], supervise.utc_stamp(644.8))
        self.assertEqual(first["keyboardTraceStartUTC"], supervise.utc_stamp(600))
        self.assertTrue(all("log" not in w for w in others))
        late = supervise.idle_wait_logs(UDID, waits, None, lambda: 0, lambda: False, keep=False)["longest"][0]
        self.assertEqual(late["keyboardTraceStartUTC"], first["keyboardTraceStartUTC"])
        self.assertIn("notRead", late)

    def test_own_game_queries_require_the_ipad_opt_in_and_exact_test_and_ignore_orphan_retries(self):
        for enabled, lines in [
                (False, [OWN_GAME_STARTED, OPEN_GAME, DETAIL_QUERY]),
                (False, [OWN_GAME_STARTED, ENTRY_FIND]),
                (True, [CANCELLED_TOUCH_STARTED, OPEN_GAME, DETAIL_QUERY]),
                (True, [OWN_GAME_STARTED, SWITCH_GAME, CANCELLED_TOUCH_STARTED, ENTRY_FIND]),
                (True, [OWN_GAME_STARTED, OPEN_GAME, '    t = 12.34s Tap "Home" Button']),
                (True, [OWN_GAME_STARTED, SWITCH_GAME, ENTRY_QUERY + " (retry 1)"]),
                (True, [OWN_GAME_STARTED, ENTRY_FIND + " (retry 2)"])]:
            with self.subTest(enabled=enabled, lines=lines):
                asked = []
                watch = supervise.StallWatch(lambda *args: asked.append(args), watch_own_game_queries=enabled)
                for now, line in enumerate(lines):
                    watch.feed(line, now)
                    watch.check(now)
                watch.check(60)
                self.assertEqual(asked, [])

    def test_own_game_process_lookup_starts_once_per_launch_and_attempt_only_when_watched(self):
        for enabled in (False, True):
            prepare = mock.Mock(side_effect=[object(), object(), object()])
            watch = supervise.StallWatch(mock.Mock(), watch_own_game_queries=enabled, prepare_query_app=prepare)
            for line in [CANCELLED_TOUCH_STARTED, ENTRY_FIND, OWN_GAME_STARTED, OPEN_GAME,
                         ENTRY_QUERY + " (retry 1)"]:
                watch.feed(line, 0)
            prepare.assert_not_called()
            watch.feed(ENTRY_QUERY, 1)
            watch.feed(ENTRY_FIND, 2)
            self.assertEqual(prepare.call_count, int(enabled))
            watch.feed(" t = 3.0s Terminate com.honganhkhoa.Surround:4555", 3)
            self.assertIsNone(watch.query_app)
            watch.feed(" t = 4.0s Launch com.honganhkhoa.Surround", 4)
            watch.feed(HOME_FIND, 5)
            watch.feed(OWN_GAME_STARTED, 6)
            self.assertIsNone(watch.query_app)
            watch.feed(DETAIL_QUERY, 7)
            self.assertEqual(prepare.call_count, 3 if enabled else 0)

    def test_own_game_queries_include_later_polls_and_finds_in_the_same_phase(self):
        # In run 445 the first check took 9.27 s, then a second took 20.40 s and Find took 31.76 s.
        asked = []
        watch = supervise.StallWatch(lambda *args: asked.append(args), watch_own_game_queries=True)
        watch.feed(OWN_GAME_STARTED, 0)
        watch.feed(SWITCH_GAME, 130)
        watch.feed(ENTRY_QUERY.replace("246.42", "137.28"), 137.28)
        watch.check(146.55)
        self.assertEqual(asked, [])
        watch.feed(ENTRY_QUERY.replace("246.42", "146.55"), 146.55)
        watch.check(166.95)
        watch.feed(ENTRY_FIND, 166.95)
        watch.check(198.71)
        self.assertEqual([a[2] for a in asked], ['Checking existence of `"game.activeGames.entry.26268399" Button`',
                                                'Find the "game.activeGames.entry.26268399" Button'])
        self.assertEqual([a[5]["phase"] for a in asked], ["switch-own-game"] * 2)
        self.assertFalse(asked[0][4]())
        self.assertTrue(asked[1][4]())

    def test_own_game_queries_span_the_whole_journey_and_keep_the_latest_checkpoint(self):
        asked = []
        watch = supervise.StallWatch(lambda *args: asked.append(args), watch_own_game_queries=True)
        watch.feed(OWN_GAME_STARTED, 0)
        watch.feed(HOME_FIND, 1)
        watch.check(11)
        watch.feed(OPEN_GAME.replace("open-own-game", "open-live-game"), 12)
        watch.feed(DETAIL_QUERY.replace("26268398", "26268404"), 13)
        watch.check(23)
        watch.feed(OWN_GAME_STARTED, 24)
        watch.feed(ENTRY_FIND, 25)
        watch.check(35)
        self.assertEqual([a[0] for a in asked], ["ownGameQuery"] * 3)
        self.assertIsNone(asked[0][5])
        self.assertEqual(asked[1][5]["phase"], "open-live-game")
        self.assertIsNone(asked[2][5])
        self.assertEqual([a[4]() for a in asked], [False, False, True])

    def test_own_game_queries_sample_once_at_ten_seconds_and_expire_with_the_activity(self):
        asked = []
        watch = supervise.StallWatch(lambda *args: asked.append(args), watch_own_game_queries=True)
        watch.feed(OWN_GAME_STARTED, 0)
        watch.feed(OPEN_GAME, 1)
        watch.feed('    t = 12.34s Tap "Home" Button', 2)
        watch.feed(DETAIL_QUERY, 3)
        watch.check(12.99)
        self.assertEqual(asked, [])
        watch.check(13)
        watch.check(15)
        detail, = asked
        self.assertEqual(detail[:4], ("ownGameQuery", OWN_GAME, 'Checking existence of `"game.detail.26268398" Any`', 10))
        self.assertTrue(detail[4]())
        watch.feed(SWITCH_GAME, 16)
        self.assertFalse(detail[4]())
        watch.feed(ENTRY_QUERY, 17)
        watch.check(27)
        self.assertTrue(asked[1][4]())
        watch.feed(ENTRY_QUERY + " (retry 1)", 48)
        watch.check(60)
        self.assertTrue(asked[1][4]())
        watch.feed(ENTRY_FIND + " (retry 2)", 79)
        self.assertFalse(asked[1][4]())
        self.assertEqual(len(asked), 2)
        self.assertEqual(watch.idle_waits, [])

        # A new attempt can print exactly the same sequence without ending the previous test.
        for _ in range(2):
            watch.reset()
            for line in (OWN_GAME_STARTED, OPEN_GAME, DETAIL_QUERY):
                watch.feed(line, 0)
            watch.check(10)
            self.assertTrue(asked[-1][4]())
            self.assertFalse(asked[-2][4]())
            watch.close(11)
            self.assertFalse(asked[-1][4]())

    def test_pace_lines_give_each_stall_its_length_from_its_begin_time(self):
        end = datetime(2026, 11, 28, 10, 24, 10, tzinfo=timezone.utc).timestamp()
        no_begin = dict(stall("updateSequence", end, 0.1), eventMessage="__##__signpost.description##__##")
        late_begin = stall("commit", end, 0.1)
        late_begin["machTimestamp"] -= TICKS_PER_SECOND  # It would begin after it ended.
        plain = dict(stall("updateSequence", end, 0.3), category="UpdateCycle")  # Kept only in memory.
        lines = pace_log(stall("updateSequence", end, 0.5), stall("commit", end + 1, 0.25),
                         stall("updateSequence", end + 2, 1.5, bare=True), no_begin, late_begin, plain,
                         renderbox_error(end + 3), renderbox_error(end + 4, "RBLayer: stale image queue, 0x1"),
                         renderbox_error(end + 5, "RBDevice: something new")).splitlines()
        lines.append(json.dumps(stall("commit", end + 6, 0.1))[:60])  # Cut short as the read stopped.
        stalls, renderbox, counts = supervise.pace_entries(lines)
        self.assertEqual([(found["kind"], found["pid"], found["end"], round(found["ticks"] / TICKS_PER_SECOND, 3))
                          for found in stalls],
                         [("updateSequence", 4555, end, 0.5), ("commit", 4555, end + 1, 0.25),
                          ("updateSequence", 4555, end + 2, 1.5)])
        self.assertEqual([line["kind"] for line in renderbox], ["noSurface", "staleImageQueue", "other"])
        # log's note and its closing count are notes; only the line cut short did not parse.
        self.assertEqual(counts, {"lines": 12, "notes": 2, "unparsed": 1, "noBeginTime": 2})

    def test_each_test_and_each_rerun_gets_a_window_even_without_an_end_line(self):
        attempts = [{"endedAt": 1000.0, "tests": [
            {"test": "A/B/testOne", "outcome": "passed", "seconds": 10.0, "startedAt": 100.0},
            {"test": "A/B/testCrashed", "outcome": None, "seconds": None, "startedAt": 120.0},
            {"test": "A/B/testSkipped", "outcome": "skipped", "seconds": 0.001, "startedAt": 200.0},
            {"test": "A/B/testNoStart", "outcome": "passed", "seconds": 5.0, "startedAt": None},
            {"test": "A/B/testLast", "outcome": None, "seconds": None, "startedAt": 300.0}]},
            {"endedAt": 1500.0, "tests": [{"test": "A/B/testCrashed", "outcome": "passed", "seconds": 20.0,
                                           "startedAt": 1200.0}]}]
        self.assertEqual([(window["test"], window["outcome"], window["start"], window["end"])
                          for window in supervise.report_windows(attempts)],
                         [("A/B/testOne", "passed", 100.0, 110.0), ("A/B/testCrashed", None, 120.0, 200.0),
                          ("A/B/testSkipped", "skipped", 200.0, 200.001), ("A/B/testLast", None, 300.0, 1000.0),
                          ("rerun A/B/testCrashed", "passed", 1200.0, 1220.0)])

    def test_the_pace_report_sums_up_each_kind_apart_for_each_test(self):
        start = datetime(2026, 11, 28, 10, 24, 0, tzinfo=timezone.utc).timestamp()
        windows = [{"test": "A/B/testOne", "outcome": "failed", "start": start, "end": start + 30},
                   {"test": "A/B/testQuiet", "outcome": "passed", "start": start + 40, "end": start + 60},
                   {"test": "A/B/testSkipped", "outcome": "skipped", "start": start + 60, "end": start + 60.001}]
        lines = pace_log(
            stall("commit", start + 5, 4.5),  # The launch's first commit, however long.
            stall("commit", start + 8, 0.2), stall("commit", start + 9, 0.3),
            stall("updateSequence", start + 8, 0.1), stall("updateSequence", start + 9, 0.5),
            stall("updateSequence", start + 20, 1.0),
            stall("updateSequence", start + 30.5, 0.05),  # Just after the test, so still its own.
            stall("commit", start - 30, 0.4, pid=4000),  # The step before's last launch.
            stall("updateSequence", start - 29, 0.4, pid=4000),
            renderbox_error(start + 10), renderbox_error(start + 10.1), renderbox_error(start + 50, "x"))
        stalls, renderbox, _ = supervise.pace_entries(lines.splitlines())
        report = supervise.pace_report(stalls, renderbox, windows, TICKS_PER_SECOND)
        one, quiet, skipped = report["tests"]
        self.assertEqual(one["updateSequence"], {"n": 4, "p50": 0.1, "p90": 1.0, "max": 1.0, "atLeast250ms": 2,
                                                 "totalSeconds": 1.65})
        self.assertEqual(one["commit"], {"n": 2, "p50": 0.2, "p90": 0.3, "max": 0.3, "atLeast250ms": 1,
                                         "totalSeconds": 0.5})
        self.assertEqual(one["launchCommits"], [4.5])
        self.assertEqual(one["longest"], {"kind": "launchCommit", "seconds": 4.5,
                                          "endUTC": "2026-11-28T10:24:05.000Z"})
        self.assertEqual(one["lastStallBeforeEndSeconds"], -0.5)
        self.assertEqual(one["renderboxErrors"], {"noSurface": 2})
        self.assertNotIn("noStallSignposts", one)
        # A test with no stall lost its signposts or had no app running; a skipped one says nothing.
        self.assertTrue(quiet["noStallSignposts"])
        self.assertEqual(quiet["updateSequence"]["n"], 0)
        self.assertIsNone(quiet["updateSequence"]["p50"])
        self.assertEqual(quiet["renderboxErrors"], {"other": 1})
        self.assertNotIn("noStallSignposts", skipped)
        self.assertEqual(report["outsideTests"], {"4000": {"stalls": 2, "firstUTC": "2026-11-28T10:23:30.000Z",
                                                           "lastUTC": "2026-11-28T10:23:31.000Z"}})
        self.assertEqual(report["step"]["launchCommit"]["n"], 1)
        self.assertEqual(report["step"]["updateSequence"]["n"], 4)
        self.assertEqual((report["stallSignposts"], report["renderboxErrors"]), (9, 3))

    def test_reports_stay_inside_the_steps_margin(self):
        class Late:
            external_signals = []

            def remaining(self):
                return -supervise.REPORT_MARGIN_SECONDS + 5

        status = {"attempts": [{"startedAt": 100.0, "tests": []}]}
        supervise.step_reports(Late(), argparse.Namespace(simulator=UDID), status, Path("/nonexistent"), True)
        self.assertEqual(status["stepLog"], {"notRead": "only 5 s remained of the step's margin"})
        status = {"attempts": []}
        supervise.step_reports(Late(), argparse.Namespace(simulator=UDID), status, Path("/nonexistent"), True)
        self.assertEqual(status["stepLog"], {"notRead": "no attempt ran"})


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
        for name, script in (("top", FAKE_HOST_TOOL), ("vm_stat", FAKE_HOST_TOOL), ("sample", FAKE_SAMPLE),
                             ("ps", FAKE_PS), ("taskpolicy", FAKE_TASKPOLICY)):
            (self.root / "bin" / name).write_text(script)
            (self.root / "bin" / name).chmod(0o755)
        (self.root / "host-output").mkdir()
        (self.root / "host-output" / "top").write_text(TOP_OUTPUT)
        (self.root / "host-output" / "vm_stat").write_text(VM_STAT_OUTPUT)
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
                        FAKE_LAUNCH_LOG=str(self.root / "launch-log.ndjson"),
                        FAKE_STEP_LOG=str(self.root / "step-log.ndjson"),
                        FAKE_SPRINGBOARD_LOG=str(self.root / "springboard-log.ndjson"),
                        FAKE_DISMISSAL_LOG=str(self.root / "dismissal-log.ndjson"),
                        FAKE_IDLE_LOG=str(self.root / "idle-log.ndjson"),
                        FAKE_LAUNCHCTL=str(self.root / "launchctl.txt"),
                        FAKE_STREAM=str(self.root / "stream.ndjson"), FAKE_STREAM_CALLS=str(self.root / "stream.jsonl"),
                        FAKE_HOST_PIDS=str(self.root / "host.pids"), FAKE_HOST_OUTPUT=str(self.root / "host-output"),
                        FAKE_SAMPLE_CALLS=str(self.root / "sample.jsonl"),
                        FAKE_TASKPOLICY_CALLS=str(self.root / "taskpolicy.jsonl"),
                        FAKE_UDID=UDID, PYTHONDONTWRITEBYTECODE="1")
        for name in ("GITHUB_ACTIONS", "RUNNER_TEMP"):
            self.env.pop(name, None)
        (self.root / "sim-state").write_text("Booted")

    def tearDown(self):
        # Each fake xcodebuild leads its own process group, as the real one does.
        pids = self.root / "fake.pids"
        for pid in (pids.read_text().split() if pids.exists() else []):
            try:
                os.killpg(int(pid), signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
        for _, pid in self.host_tools():
            if alive(pid):
                os.kill(pid, signal.SIGKILL)
        sleeper = self.root / "sleeper.pid"
        if sleeper.exists() and alive(int(sleeper.read_text())):
            os.kill(int(sleeper.read_text()), signal.SIGKILL)
        self.temporary.cleanup()

    def host_tools(self):
        """(name, pid) of each host tool the supervisor started."""
        path = self.root / "host.pids"
        return [(line.split()[0], int(line.split()[1])) for line in path.read_text().splitlines()] if path.exists() else []

    def command(self, deadline=600, min_rerun=0, interrupt_grace=5, touch_log_limit=20, stall_scale=1,
                watch_drops=False, watch_queries=False, watch_keyboard=False, rerun_release=False, watch_focus=False):
        return [sys.executable, str(SCRIPT), "--simulator", UDID, "--deadline-seconds", str(deadline)] + (
                ["--watch-springboard-focus"] if watch_focus else []) + (
                ["--rerun-late-popover-release"] if rerun_release else []) + (
                ["--watch-dropped-events"] if watch_drops else []) + (
                ["--watch-keyboard-idle", KEYBOARD_SELECTOR] if watch_keyboard else []) + (
                ["--watch-own-game-queries"] if watch_queries else []) + [
                "--diagnostics", str(self.diagnostics), "--min-rerun-seconds", str(min_rerun),
                "--touch-log-seconds", str(touch_log_limit), "--stall-scale", str(stall_scale),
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

    def test_passing_part_keeps_its_status_console_and_host_samples(self):
        # A second gives the host tools time to start, as every real step does.
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "console": PASSING_CONSOLE,
                                                "sleep": 1}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"Test Suite 'Selected tests' started", result.stdout)
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(list((self.root / "TestResults").glob(".console-*")), [])
        self.assertIn(b"Test Suite 'Selected tests' started", (self.diagnostics / "console.log").read_bytes())
        status = self.status()
        self.assertEqual(status["exitCode"], 0)
        self.assertNotIn("rerun", status)
        self.assertIsNone(status["stackProbe"])
        self.assertEqual(status["stacks"], {"captures": [], "skipped": {}, "skippedUntilProbeCallGraph": 0,
                                            "watchError": None})
        timed, skipped = status["attempts"][0]["tests"]
        # The console's own start time, read in the host's time zone, as XCTest printed it.
        self.assertEqual(timed, {"test": CANCELLED_SELECTOR, "outcome": "passed", "seconds": 32.738,
                                 "startedAt": datetime(2026, 11, 28, 10, 24, 4, 686000).timestamp()})
        self.assertEqual((skipped["test"], skipped["outcome"], skipped["seconds"]),
                         ("SurroundUITests/ActivityBarUITests/testSkipped", "skipped", 0.001))
        self.assertAlmostEqual(skipped["startedAt"], time.time(), delta=60)
        # Both host tools ran for no longer than the step's longest possible run, and stopped with it.
        tools = dict(self.host_tools())
        self.assertEqual(sorted(tools), ["top", "vm_stat"])
        self.assertFalse(any(alive(pid) for pid in tools.values()))
        launched = {line.split()[0]: line.split()[2:] for line in (self.root / "host.pids").read_text().splitlines()}
        # (600 s deadline + 5 + 0.5 s of signal grace + 600 s) / 5 s, and two more.
        self.assertEqual(launched["top"][:4], ["-l", "243", "-s", "5"])
        self.assertEqual(launched["vm_stat"], ["-c", launched["top"][1], "5"])
        self.assertEqual((self.diagnostics / "host-top.txt").read_text(), TOP_OUTPUT)
        stamped = (self.diagnostics / "host-vm_stat.txt").read_text().splitlines()
        self.assertEqual([line.split(" ", 1)[1] for line in stamped], VM_STAT_OUTPUT.splitlines())
        host = status["host"]
        self.assertEqual(host["top"]["samples"], 2)
        self.assertEqual(host["top"]["idleCPUPercent"], {"min": 20.0, "p10": 20.0, "median": 20.0})
        self.assertEqual(host["vm_stat"]["intervals"], 1)
        self.assertEqual(host["vm_stat"]["pageout"], {"total": 3, "maxInInterval": 3})
        self.assertEqual(host["failedTests"], [])

    def test_held_stdout_is_drained_for_a_bounded_time_and_its_holder_killed(self):
        started = time.monotonic()
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "inheritStdout": True}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertLess(time.monotonic() - started, 15)
        self.assertEqual(self.status()["exitCode"], 0)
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
                                  ("skipped, but xcodebuild failed", {"exit": 65, "summary": SKIPPED_SUMMARY,
                                                                      "console": skip_lines(SELECTOR)}, 65),
                                  ("skipped another test", {"exit": 0, "summary": SKIPPED_SUMMARY,
                                                            "console": skip_lines(COMPACT_SELECTOR)}, 65),
                                  ("no bundle", {"exit": 0, "console": skip_lines(SELECTOR)}, 65)):
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": self.crash(), "rerun": rerun})
                self.assertEqual(result.returncode, code, result.stdout)
                self.assertIn(b"::error title=Simulator crash::The rerun of", result.stdout)
                self.assertNotIn(b"recovered", result.stdout)
                self.assertEqual(len(self.calls()), 2)

    def test_a_crashed_test_that_skips_itself_recovers_and_the_warning_gives_its_reason(self):
        # Three steps were red for this in CI (November 30, December 2 and December 19, 2026): the
        # simulator crashed while a test for compact Messages launched the app on an iPad.
        result = self.run_supervisor({"first": self.crash(summary=crashes_in(COMPACT)), "rerun": {
            "exit": 0, "summary": SKIPPED_SUMMARY, "console": skip_lines()}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"; it skipped on a rerun (Requires the actual compact Messages root; run on an iPhone or "
                      b"Duo Closed). The first result bundle keeps the failure; ", result.stdout)
        self.assertIn(b"::warning title=Simulator crash recovered::", result.stdout)
        self.assertNotIn(b"::error", result.stdout)
        self.assertEqual(len(self.calls()), 2)
        self.assertEqual(self.status()["exitCode"], 0)

    def test_each_rerun_test_must_pass_or_skip_after_its_own_crash(self):
        # Two tests are rerun. The first run's own skips do not count for them.
        crashes = crashes_in(COMPACT, CRASHED)
        crash_and_timeout = dict(crashes, testFailures=crashes["testFailures"][:1] + QUERY_TIMEOUT_SUMMARY["testFailures"])
        other = "SurroundUITests/MessagesNavigationUITests/testEmptyHistoryReplayStaysAboveComposerWithoutInput"
        recovered = (b"; 1 passed and 1 skipped on a rerun (Requires the actual compact Messages root; run on an "
                     b"iPhone or Duo Closed). ")
        refused = b" did not pass; see "
        for name, first, passed, skipped, status, failures, code, text in (
                ("one passed, one skipped", crashes, [SELECTOR], COMPACT_SELECTOR, 0, 0, 0, recovered),
                ("one skipped, one never ran", crashes, [], COMPACT_SELECTOR, 0, 0, 65, refused),
                ("one passed, one skipped, and a failure", crashes, [SELECTOR], COMPACT_SELECTOR, 0, 1, 65, refused),
                ("one passed, another test skipped", crashes, [SELECTOR], other, 0, 0, 65, refused),
                ("the timed-out test passed, the crashed one skipped", crash_and_timeout, [QUERY_SELECTOR],
                 COMPACT_SELECTOR, 0, 0, 0, recovered),
                ("the crashed test passed, the timed-out one skipped", crash_and_timeout, [COMPACT_SELECTOR],
                 QUERY_SELECTOR, 0, 0, 65, b" did not pass (" + QUERY_SELECTOR.encode() + b" skipped itself, "),
                # The failure is the reason then, and xcodebuild names it.
                ("the crashed test failed, the timed-out one skipped", crash_and_timeout, [], QUERY_SELECTOR, 65, 1,
                 65, refused)):
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": self.crash(summary=first), "rerun": {
                    "exit": status, "summary": dict(PASSED_SUMMARY, passedTests=len(passed), skippedTests=1,
                                                    failedTests=failures),
                    "console": sum((result_lines(test, "passed") for test in passed), []) + skip_lines(skipped)}})
                self.assertEqual(result.returncode, code, result.stdout)
                self.assertIn(text, result.stdout)
                self.assertEqual(len(self.calls()), 2)

    def test_after_the_other_causes_only_a_pass_counts(self):
        # After these causes the app may be at fault, for example when a layout that the test is for
        # never appears, and a test that skipped has not checked it.
        timed_out = QUERY_TIMEOUT_SUMMARY["testFailures"]
        crashed_too = dict(crashes_in(QUERY_TIMED_OUT), testFailures=timed_out + crashes_in(QUERY_TIMED_OUT)["testFailures"])
        for first, test, title in ((self.query_timeout, QUERY_SELECTOR, b"UI query timeout"),
                                   (self.lost_connection, LOST_SELECTOR, b"App ended by XCTest"),
                                   (self.cancelled_touch, CANCELLED_SELECTOR, b"Cancelled touch"),
                                   (lambda: self.crash(summary=crashed_too), QUERY_SELECTOR, b"Simulator crash")):
            with self.subTest(title):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": first(), "rerun": {
                    "exit": 0, "summary": SKIPPED_SUMMARY, "console": skip_lines(test)}})
                self.assertEqual(result.returncode, 65, result.stdout)
                self.assertIn(b"::error title=" + title + b"::The rerun of " + test.encode(), result.stdout)
                self.assertIn(b" did not pass (it skipped itself, which counts only for a test that a simulator "
                              b"crash alone failed); see ", result.stdout)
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

    def launch_timeouts(self, missing_reply=False):
        self.env.update(TZ="UTC", FAKE_IOS_VERSION="18-6")
        summary, console, entries = launch_burst()
        summary["testFailures"].reverse()  # xcresult does not guarantee console order.
        if missing_reply:
            entries.pop()
        log = touch_log(*entries).replace(TOUCH_LOG_END, '{"count":%d,"finished":1}' % len(entries))
        (self.root / "launch-log.ndjson").write_text(log)
        return {"exit": 65, "summary": summary, "console": console}

    def test_launch_timeouts_rerun_only_the_four_failed_tests_and_require_each_to_pass(self):
        tests = [f"SurroundUITests/MessagesNavigationUITests/testLaunch{i}" for i in range(4)]
        for last, expected in ((tests[-1], 0), (QUERY_SELECTOR, 65)):
            with self.subTest(last=last):
                self.tearDown()
                self.setUp()
                # The pass count is the same even when an unrelated test takes the fourth one's place.
                console = [line for test in tests[:-1] + [last] for line in result_lines(test, "passed")]
                rerun = {"exit": 0, "summary": dict(PASSED_SUMMARY, passedTests=4), "console": console}
                result = self.run_supervisor({"first": self.launch_timeouts(), "rerun": rerun}, deadline=1500)
                self.assertEqual(result.returncode, expected, result.stdout)
                warning = b"::warning title=Launch assertion timeout recovered::"
                self.assertEqual(warning in result.stdout, expected == 0)
                self.assertEqual(len(self.calls()), 2)
                _, command = self.calls()
                self.assertEqual([arg for arg in command if "-testing" in arg],
                                 ["-only-testing:" + test for test in tests])
                status = self.status()
                self.assertTrue(status["attempts"][0]["launchAssertions"]["confirmed"])
                self.assertEqual(status["rerun"]["causes"], ["launchAssertion"])
                self.assertEqual(status["rerun"]["neededSeconds"], 500)
                self.assertIn(["simctl", "bootstatus", UDID], self.calls("xcrun.jsonl"))
                self.assertEqual(self.touch_log_calls(), [])
                self.assertTrue((self.diagnostics / "simulator-launch-log.ndjson").is_file())

    def test_launch_timeouts_without_evidence_or_time_stay_red(self):
        for case in ("missing reply", "failed read", "too little time", "iPadOS 26", "iPhone", "app crash"):
            with self.subTest(case=case):
                self.tearDown()
                self.setUp()
                first = self.launch_timeouts(missing_reply=case == "missing reply")
                if case == "failed read":
                    self.env["FAKE_LAUNCH_LOG_EXIT"] = "1"  # Complete output, but the read failed.
                if case == "iPadOS 26":
                    self.env["FAKE_IOS_VERSION"] = "26-5"
                if case == "iPhone":
                    self.env["FAKE_DEVICE"] = "iPhone-16"
                if case == "app crash":
                    first["reports"] = [APP_REPORT]
                deadline = 200 if case == "too little time" else 1500
                result = self.run_supervisor({"first": first}, deadline=deadline)
                self.assertEqual(result.returncode, 65, result.stdout)
                self.assertEqual(len(self.calls()), 1)
                self.assertEqual(self.touch_log_calls(), [])
                self.assertIsNone(self.status()["rerun"]["tests"])
                self.assertEqual((self.diagnostics / "simulator-launch-log.ndjson").exists(),
                                 case in ("missing reply", "failed read"))
                self.assertNotIn(["simctl", "bootstatus", UDID], self.calls("xcrun.jsonl"))

    def test_tap_query_timeout_reruns_only_that_test_once_and_a_skip_stays_red(self):
        first = self.query_timeout(summary=TAP_SUMMARY, console=TAP_CONSOLE)
        for rerun, expected in (({"exit": 0, "summary": PASSED_SUMMARY}, 0),
                                ({"exit": 0, "summary": SKIPPED_SUMMARY, "console": skip_lines(OWN_GAME)}, 65),
                                (first, 65)):
            with self.subTest(rerun=rerun):
                self.tearDown()
                self.setUp()
                result = self.run_supervisor({"first": first, "rerun": rerun})
                self.assertEqual(result.returncode, expected, result.stdout)
                status = self.status()
                self.assertEqual(status["attempts"][0]["tapQueryTimeouts"], {OWN_GAME: TAP_TIMEOUT})
                self.assertEqual(status["rerun"]["causes"], ["queryTimeout"])
                self.assertEqual(status["rerun"]["neededSeconds"], 374)
                self.assertIsNone(status["cancelledTouches"])
                _, command = self.calls()
                self.assertEqual([arg for arg in command if "-testing" in arg], ["-only-testing:" + OWN_GAME])

    def test_tap_query_timeout_after_synthesis_does_not_get_a_query_rerun(self):
        console = TAP_CONSOLE[:3] + [" t = 165.74s Synthesize event"] + TAP_CONSOLE[3:]
        result = self.run_supervisor({"first": self.query_timeout(summary=TAP_SUMMARY, console=console)})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertIn(TAP_TIMEOUT, self.status()["rerun"]["reasonNotRerun"])
        self.assertEqual(len(self.calls()), 1)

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
        return [call for call in self.calls("xcrun.jsonl")
                if call[:2] == ["simctl", "spawn"] and supervise.TOUCH_LOG_PREDICATE in call]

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

    def test_a_step_that_asks_watches_for_dropped_events_and_samples_springboard_and_the_app(self):
        # Two drops of one burst a second into the test, while it runs.
        (self.root / "stream.ndjson").write_text(touch_log(DROPPED, moved(DROPPED, 0.02)))
        self.env["FAKE_STREAM_DELAY"] = "1"
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "console": [
            CANCELLED_TOUCH_STARTED, CANCELLED_TOUCH_START_PRINTED,
            [3, CANCELLED_TOUCH_FAILED.replace("failed", "passed")]]}}, watch_drops=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"[SurroundCI] backboardd dropped touch events in " + CANCELLED_SELECTOR.encode() +
                      b"; sampling stacks into ", result.stdout)
        status = self.status()
        watch = status["droppedEventWatch"]
        self.assertEqual((watch["streams"], watch["droppedEventLines"], watch["bursts"], watch["failedStreams"]),
                         (1, 2, 1, []))
        stream, = self.calls("stream.jsonl")
        self.assertEqual(stream, ["simctl", "spawn", UDID, "log", "stream", "--style", "ndjson", "--timeout", "60",
                                  "--predicate", supervise.DROP_WATCH_PREDICATE])
        times, = watch["streamTimes"]
        self.assertLessEqual(times["startedAtUTC"], times["firstLineAtUTC"])
        self.assertLessEqual(times["firstLineAtUTC"], times["endedAtUTC"])
        self.assertLessEqual(times["endedAtUTC"], status["stepLog"]["query"]["startedAtUTC"])
        capture, = status["stacks"]["captures"]
        self.assertEqual((capture["kind"], capture["test"], capture["quietSeconds"]),
                         ("droppedEvents", CANCELLED_SELECTOR, None))
        taken, = capture["rounds"]
        self.assertEqual(sorted(taken["samples"]), ["SpringBoard", "app"])
        self.assertNotIn("activityStillLatest", taken)
        self.assertIn(b"Digitizer event dropped", (self.diagnostics / "dropped-events-stream.ndjson").read_bytes())
        # When the step ends the watch stops at once, even while something holds the stream's pipe after
        # simctl has ended, and every line it read is on disk.
        self.tearDown()
        self.setUp()
        (self.root / "stream.ndjson").write_text(touch_log(DROPPED, moved(DROPPED, 0.02)))
        holder = self.root / "stream-holder.pid"
        self.env.update(FAKE_STREAM_HOLDER=str(holder), FAKE_STREAM_SECONDS="20")
        try:
            started = time.monotonic()
            result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "sleep": 2}},
                                         watch_drops=True)
            self.assertLess(time.monotonic() - started, 15)
        finally:
            try:
                os.kill(int(holder.read_text()), signal.SIGKILL)
            except (OSError, ValueError):
                pass
        self.assertEqual(result.returncode, 0, result.stdout)
        watch = self.status()["droppedEventWatch"]
        self.assertEqual((watch["droppedEventLines"], watch.get("stillRunningAtFinish")), (2, None))
        self.assertEqual((self.diagnostics / "dropped-events-stream.ndjson").read_bytes().count(
            b"Digitizer event dropped"), 2)
        # A stream that fails is recorded and tried again later; it decides nothing.
        self.tearDown()
        self.setUp()
        self.env["FAKE_STREAM_EXIT"] = "149"
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "sleep": 2}}, watch_drops=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        watch = self.status()["droppedEventWatch"]
        self.assertEqual((watch["streams"], [failed["exitCode"] for failed in watch["failedStreams"]]), (1, [149]))
        # Other steps run no stream.
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "sleep": 1}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIsNone(self.status()["droppedEventWatch"])
        self.assertEqual(self.calls("stream.jsonl"), [])

    def test_drops_and_a_latent_cancel_in_a_failed_test_are_named_without_a_rerun(self):
        result = self.run_supervisor({"first": self.cancelled_touch(log=touch_log(TEARDOWN_CANCEL, *DRAG_OFF))})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.calls()), 1)
        self.assertIn(b"::warning title=Dropped touch events::backboardd dropped 2 touch events during " +
                      CANCELLED_SELECTOR.encode() + b", and the cancel of a touch that dropped them kept a system "
                      b"gesture open", result.stdout)
        self.assertIn(b"[SurroundCI] No rerun: " + CANCELLED.encode() + b" failed with:", result.stdout)
        touches = self.status()["cancelledTouches"]
        self.assertEqual(touches["cancelledAtUTC"], {})
        self.assertEqual(touches["droppedEvents"][CANCELLED_SELECTOR]["popoverFault"], True)
        # The query began two seconds before the test; its first line, a teardown cancel, shows the log reached back.
        self.assertEqual((touches["queryStartUTC"], touches["firstLineUTC"], touches["lastLineUTC"], touches["lines"]),
                         ("2026-11-28T10:24:02.000Z", "2026-11-28T10:24:10.000Z", "2026-11-28T10:24:25.613Z", 7))
        self.assertEqual(touches["droppedEvents"][CANCELLED_SELECTOR]["touches"][0]["latentContexts"], ["0x2EC418ED"])
        # A cancelled touch beside them is still rerun, and still named.
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": self.cancelled_touch(
            log=touch_log(UNKNOWN_DIGITIZER, DIGITIZER_GONE, *DRAG_OFF)),
            "rerun": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"::warning title=Dropped touch events::", result.stdout)
        self.assertEqual(self.status()["rerun"]["causes"], ["cancelledTouch"])

    def quiet_activity(self, line, quiet, after=None, failed=False):
        """A test whose activity `line` stays quiet for `quiet` seconds before the test ends; with
        `after`, another activity comes that many seconds in."""
        console = [CANCELLED_TOUCH_STARTED, CANCELLED_TOUCH_START_PRINTED, line]
        if after is not None:
            console.append([after, '    t =    30.00s     Find the "activity.list" Other'])
            quiet -= after
        console.append([quiet, CANCELLED_TOUCH_FAILED if failed else CANCELLED_TOUCH_FAILED.replace("failed", "passed")])
        if failed:
            return {"exit": 65, "summary": CANCELLED_TOUCH_SUMMARY, "console": console}
        return {"exit": 0, "summary": PASSED_SUMMARY, "console": console}

    def samples(self):
        return self.calls("sample.jsonl")

    def test_only_an_exact_retry_preserves_the_original_own_game_query(self):
        for end in (HOME_FIND + " (retry 1)", ENTRY_FIND, ENTRY_QUERY + " (retry 1)", OPEN_GAME,
                    " t = 56.00s Synthesize event", "file.swift:1: error: -[T.C test] : Failed to tap",
                    " t = 60.00s Terminate com.honganhkhoa.Surround:4555", OWN_GAME_STARTED):
            with self.subTest(end=end):
                asked = []
                watch = supervise.StallWatch(lambda *args: asked.append(args), watch_own_game_queries=True)
                watch.feed(OWN_GAME_STARTED, 0)
                watch.feed(ENTRY_FIND, 1)
                watch.feed(ENTRY_FIND + " (retry 1)", 9)
                watch.check(11)
                watch.feed(ENTRY_FIND + " (retry 2)", 40)
                watch.check(55)
                request, = asked
                self.assertEqual(request[3], 10)
                self.assertTrue(request[4]())
                watch.feed(end, 56)
                self.assertFalse(request[4]())

    def test_an_own_game_query_samples_only_the_app_once_and_still_reruns_on_timeout(self):
        self.env.update(FAKE_APP_PS=APP_PS, FAKE_LAUNCHCTL_EXIT="1")
        failure = dict(QUERY_TIMEOUT_SUMMARY["testFailures"][0], testIdentifierString=OWN_GAME.split("/", 1)[1] + "()",
                       testName=OWN_GAME.rsplit("/", 1)[1] + "()")
        first = self.query_timeout(summary=dict(QUERY_TIMEOUT_SUMMARY, testFailures=[failure]),
                                   console=[OWN_GAME_STARTED, SWITCH_GAME, ENTRY_QUERY,
                                            [3, OWN_GAME_STARTED.replace("started.", "failed (361.288 seconds).")]])
        result = self.run_supervisor({"first": first, "rerun": {"exit": 0, "summary": PASSED_SUMMARY}},
                                     stall_scale=0.05, watch_queries=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        status = self.status()
        self.assertEqual(status["rerun"]["causes"], ["queryTimeout"])
        self.assertIn("-only-testing:" + OWN_GAME, self.calls()[1])
        capture, = status["stacks"]["captures"]
        self.assertEqual((capture["kind"], capture["test"]), ("ownGameQuery", OWN_GAME))
        self.assertEqual(capture["queryProcess"]["source"], "ps")
        self.assertGreaterEqual(capture["discoveryDelaySeconds"], 0)
        self.assertEqual(capture["queryProcess"]["prefetch"], "found")
        self.assertEqual(capture["queryProcess"]["verification"], "matched")
        self.assertGreaterEqual(capture["queryProcess"]["prefetchSeconds"], 0)
        self.assertGreaterEqual(capture["queryProcess"]["verificationSeconds"], 0)
        self.assertNotIn("launchctl", capture)
        self.assertNotIn("Test Runner", json.dumps(status))
        self.assertEqual(capture["checkpoint"], {"cycle": "2/4", "phase": "switch-own-game",
                                                 "orientation": "1", "state": "outage"})
        taken, = capture["rounds"]
        self.assertTrue(taken["sample"]["callGraph"])
        self.assertEqual(self.samples(), [[str(APP_PID), "2", "10", "-file",
                                           str(self.diagnostics / capture["directory"] / "app-1.txt")]])

    def test_focus_capture_rechecks_only_the_simulators_springboard_and_falls_back_on_pid_reuse(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event(), watch_springboard_focus=True)
        self.addCleanup(captures.finish, 0)
        candidate = (SPRINGBOARD_PID, "Tue Dec 22 10:57:41 2026", "/runtime/SpringBoard")
        replacement = (SPRINGBOARD_PID, "Tue Dec 22 11:03:40 2026", candidate[2])
        with mock.patch.object(supervise, "springboard_process") as check, mock.patch.object(
                captures, "jobs", side_effect=[{"SpringBoard": SPRINGBOARD_PID}, {"SpringBoard": 5667}]) as jobs:
            check.side_effect = [(p, "found", 0.1) for p in (candidate, candidate, replacement)]
            captures.run_probe(self.root / "marker", {})
            self.assertEqual(captures.springboard, candidate)
            record = {}
            self.assertEqual(captures.focus_jobs(self.root, record, lambda: True), {"SpringBoard": SPRINGBOARD_PID})
            self.assertEqual(record["verification"], "matched")
            self.assertEqual(jobs.call_count, 1)
            self.assertEqual(captures.focus_jobs(self.root, record, lambda: True), {"SpringBoard": 5667})
            self.assertEqual(record["verification"], "mismatch")
            self.assertEqual(check.call_args_list, [mock.call(SPRINGBOARD_PID)] * 3)
            self.assertEqual(captures.focus_jobs(self.root, {}, lambda: False), {})
            self.assertEqual(jobs.call_count, 2)

    def test_own_game_process_rechecks_the_pid_start_and_path_or_uses_the_simulator(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        with mock.patch.object(supervise.subprocess, "run") as ps, mock.patch.object(
                captures, "jobs", return_value={"app": 1234}) as fallback:
            ps.return_value.stdout = APP_PS
            future = captures.prepare_query_app()
            self.assertEqual(future.result(timeout=5)[0][0], APP_PID)
            for row in ("", APP_PS.replace("10:57:41", "10:58:02"), APP_PS.replace("FC405C8B", "AD105C8B"),
                        APP_PS.replace(UDID, "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")):
                ps.return_value.stdout = row
                record = {}
                self.assertEqual(captures.query_jobs(self.diagnostics, record, future, lambda: True), {"app": 1234})
                self.assertEqual(record["queryProcess"]["source"], "launchctl")
                self.assertEqual(record["queryProcess"]["verification"], "mismatch" if row and UDID in row else "missing")
                self.assertIn("verificationSeconds", record["queryProcess"])
                self.assertEqual(ps.call_args.args[0][1:4], ["-ww", "-p", str(APP_PID)])
            self.assertEqual(fallback.call_count, 4)
            pending = concurrent.futures.Future()
            self.assertEqual(captures.query_jobs(self.diagnostics, record, pending, lambda: True), {"app": 1234})
            self.assertEqual(record["queryProcess"]["prefetch"], "pending")
            pending.set_exception(OSError("failed to read the process list"))
            self.assertEqual(captures.query_jobs(self.diagnostics, record, pending, lambda: True), {"app": 1234})
            self.assertEqual(record["queryProcess"]["prefetch"], "unavailable")
            ps.side_effect = subprocess.TimeoutExpired("ps", 2)
            early = captures.prepare_query_app()
            early.result(timeout=5)
            self.assertEqual(captures.query_jobs(self.diagnostics, record, early, lambda: True), {"app": 1234})
            self.assertEqual(record["queryProcess"]["prefetch"], "timeout")
            self.assertIn("prefetchSeconds", record["queryProcess"])
            self.assertEqual(record["queryProcess"]["verification"], "not attempted")

    def test_own_game_retries_during_verification_and_fallback_keep_one_capture(self):
        # Run 477. The first retry arrived while the original Find was still evaluating.
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        watch = supervise.StallWatch(captures.request, watch_own_game_queries=True,
                                     prepare_query_app=captures.prepare_query_app)

        def process(simulator, pid=None):
            if pid is None:
                return (APP_PID, "start", "path"), "found", 0.04
            watch.feed(ENTRY_FIND + " (retry 1)", 196.88)
            return None, "timeout", 2.1

        def jobs(directory, record):
            watch.feed(ENTRY_FIND + " (retry 2)", 228.01)
            return {"app": APP_PID}

        with mock.patch.object(supervise, "simulator_app_process", process), mock.patch.object(
                captures, "jobs", jobs), mock.patch.object(captures, "sample", return_value={"callGraph": True}) as sample:
            watch.feed(OWN_GAME_STARTED, 0)
            watch.feed(SWITCH_GAME, 154)
            watch.feed(ENTRY_FIND, 165.75)
            watch.query_app.result(timeout=5)
            watch.check(177.16)
            captures.future.result(timeout=5)
            watch.check(260)
            sample.assert_called_once()
        capture, = captures.records
        self.assertEqual(capture["queryProcess"]["source"], "launchctl")
        self.assertEqual(capture["queryProcess"]["verification"], "timeout")
        self.assertEqual(capture["queryProcess"]["verificationSeconds"], 2.1)
        self.assertTrue(capture["rounds"][0]["sample"]["callGraph"])

    def test_own_game_query_expiring_during_verification_returns_its_slots_without_a_slow_lookup(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        watch = supervise.StallWatch(captures.request, watch_own_game_queries=True,
                                     prepare_query_app=captures.prepare_query_app)

        def process(simulator, pid=None):
            if pid is None:
                return (APP_PID, "start", "path"), "found", 0.01
            watch.feed(ENTRY_FIND, 12)
            return None, "missing", 1.5

        with mock.patch.object(supervise, "simulator_app_process", process), mock.patch.object(
                captures, "jobs") as jobs, mock.patch.object(captures, "sample") as sample:
            watch.feed(OWN_GAME_STARTED, 0)
            watch.feed(HOME_FIND, 1)
            watch.query_app.result(timeout=5)
            watch.check(11)
            captures.future.result(timeout=5)
            sample.assert_not_called()
            jobs.assert_not_called()
        self.assertEqual(captures.records[0]["activityEndedBeforeRound"], 1)
        self.assertEqual(captures.records[0]["queryProcess"], {
            "source": None, "prefetch": "found", "prefetchSeconds": 0.01,
            "verification": "missing", "verificationSeconds": 1.5, "reason": "query ended before fallback"})
        self.assertEqual((captures.counts["ownGameQuery"], captures.other_queries), (0, 0))

    def test_own_game_query_missing_a_pid_during_retries_does_not_spend_a_sample(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        watch = supervise.StallWatch(captures.request, watch_own_game_queries=True)

        def jobs(directory, record):
            if len(captures.records) <= 3:
                watch.feed(query + " (retry 1)", 40 * index + 32)
                record["launchctl"] = {"exitCode": -15, "error": "timed out after 15 s"}
                return {}
            return {"app": APP_PID}

        with mock.patch.object(captures, "jobs", jobs), mock.patch.object(
                captures, "sample", return_value={"callGraph": True}) as sample:
            watch.feed(OWN_GAME_STARTED, 0)
            for index, query in enumerate((HOME_FIND, ENTRY_FIND, HOME_FIND, HOME_FIND)):
                watch.feed(query, 40 * index + 1)
                watch.check(40 * index + 11)
                captures.future.result(timeout=5)
            sample.assert_called_once()
        for missed in captures.records[:3]:
            self.assertIn("timed out", missed["error"])
            self.assertNotIn("activityEndedBeforeRound", missed)
        self.assertEqual((captures.counts["ownGameQuery"], captures.other_queries), (1, 1))
        self.assertEqual(captures.skipped, {})

    def test_own_game_query_expiring_during_a_failed_job_list_keeps_the_error_and_returns_the_slot(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        watch = supervise.StallWatch(captures.request, watch_own_game_queries=True)

        def timeout(directory, record):
            record["launchctl"] = {"exitCode": -15, "error": "timed out after 15 s"}
            watch.feed(ENTRY_FIND, 32)
            return {}

        with mock.patch.object(captures, "jobs", timeout):
            watch.feed(OWN_GAME_STARTED, 0)
            watch.feed(ENTRY_QUERY, 1)
            watch.check(11)
            captures.future.result(timeout=5)
        capture, = captures.records
        self.assertIn("timed out", capture["error"])
        self.assertEqual((capture["activityEndedBeforeRound"], captures.counts["ownGameQuery"]), (1, 0))

    def test_an_own_game_query_waits_for_the_probe_and_rechecks_after_process_discovery(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        captures.probe_read = threading.Event()
        watch = supervise.StallWatch(captures.request, watch_own_game_queries=True)
        watch.feed(OWN_GAME_STARTED, 0)
        watch.feed(OPEN_GAME, 1)
        watch.feed(DETAIL_QUERY, 2)
        watch.check(12)
        self.assertEqual((captures.before_probe, captures.records), (1, []))
        captures.probe_read.set()
        watch.check(13)
        self.assertEqual(captures.records, [])

        def jobs(*args):
            watch.feed(ENTRY_FIND, 46)
            return {"app": APP_PID}

        with mock.patch.object(captures, "jobs", jobs), mock.patch.object(captures, "sample") as sample:
            watch.feed(SWITCH_GAME, 14)
            watch.feed(ENTRY_QUERY, 15)
            watch.check(25)
            captures.future.result(timeout=5)
            sample.assert_not_called()
        capture, = captures.records
        self.assertEqual((capture["rounds"], capture["activityEndedBeforeRound"]), ([], 1))

    def test_own_game_queries_return_only_the_slots_reserved_before_the_first_round(self):
        # The popover check on December 18 ended after 15.34 s. At 5.7 s
        # for process discovery it spent the last slot before the timeout.
        popover = DETAIL_QUERY.replace("game.detail.26268398", "game.activeGames.popover")
        for name, expired in (("popover", popover), ("entry", ENTRY_QUERY)):
            with self.subTest(name=name):
                captures = supervise.StackCaptures(UDID, self.diagnostics / name, threading.Event())
                self.addCleanup(captures.finish, 0)
                watch = supervise.StallWatch(captures.request, watch_own_game_queries=True)

                def jobs(directory, record):
                    if len(captures.records) == 2:
                        watch.feed(ENTRY_FIND, 36)
                    return {"app": APP_PID}

                with mock.patch.object(captures, "jobs", jobs), mock.patch.object(
                        captures, "sample", return_value={"callGraph": False}) as sample:
                    watch.feed(OWN_GAME_STARTED, 0)
                    for index, line in enumerate((HOME_FIND, expired, popover, HOME_FIND, ENTRY_FIND, DETAIL_QUERY)):
                        if index == 2:
                            watch.reset()
                            watch.feed(OWN_GAME_STARTED, 39)
                        watch.feed(line, index * 20 + 1)
                        watch.check(index * 20 + 11)
                        captures.future.result(timeout=5)
                self.assertEqual([r["activity"] for r in captures.records],
                                 [supervise.ACTIVITY.match(line)[1] for line in (HOME_FIND, expired, popover, ENTRY_FIND)])
                ended = captures.records[1]
                self.assertEqual((ended["rounds"], ended["activityEndedBeforeRound"]), ([], 1))
                # A launched sample still counts even if it produced no call graph.
                self.assertEqual(sample.call_count, 3)
                self.assertEqual(captures.skipped, {"ownGameQuery": 2})

    def test_own_game_queries_have_a_separate_capture_limit(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        with mock.patch.object(captures, "capture"):
            for _ in range(4):
                captures.request("ownGameQuery", OWN_GAME, DETAIL_QUERY, 10, lambda: True)
                captures.future.result(timeout=5)
            captures.request("appIdleWait", OWN_GAME, APP_IDLE_WAIT, 20, lambda: True)
            captures.future.result(timeout=5)
        self.assertEqual([record["kind"] for record in captures.records], ["ownGameQuery"] * 3 + ["appIdleWait"])
        self.assertEqual(captures.skipped, {"ownGameQuery": 1})

    def test_own_game_queries_leave_room_for_either_priority_identifier_across_attempts(self):
        other = DETAIL_QUERY.replace("26268398", "262683980")
        for priority in (DETAIL_QUERY, ENTRY_FIND):
            with self.subTest(priority=priority):
                captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
                self.addCleanup(captures.finish, 0)
                watch = supervise.StallWatch(captures.request, watch_own_game_queries=True)
                with mock.patch.object(captures, "capture"):
                    for attempt in ((HOME_FIND, other), (HOME_FIND, priority, ENTRY_QUERY)):
                        watch.reset()
                        watch.feed(OWN_GAME_STARTED, 0)
                        for index, line in enumerate(attempt):
                            watch.feed(line, index * 12 + 1)
                            watch.check(index * 12 + 11)
                            if captures.future is not None:
                                captures.future.result(timeout=5)
                self.assertEqual([r["activity"] for r in captures.records],
                                 [supervise.ACTIVITY.match(line)[1] for line in (HOME_FIND, other, priority)])
                self.assertEqual(captures.skipped, {"ownGameQuery": 2})

    def test_own_game_queries_skipped_while_busy_do_not_use_the_two_other_slots(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        with mock.patch.object(captures, "busy", return_value=True):
            captures.request("ownGameQuery", OWN_GAME, HOME_FIND, 10, lambda: True)
        with mock.patch.object(captures, "capture"):
            for line in (ENTRY_QUERY, HOME_FIND, HOME_FIND):
                captures.request("ownGameQuery", OWN_GAME, line, 10, lambda: True)
                captures.future.result(timeout=5)
        self.assertEqual([r["activity"] for r in captures.records], [ENTRY_QUERY, HOME_FIND, HOME_FIND])
        self.assertEqual(captures.skipped, {"ownGameQuery": 1})

    def test_springboard_focus_keeps_the_sample_when_the_slow_check_passes(self):
        orientation = "    t =     0.08s Setting device orientation to Portrait"
        result = self.run_supervisor({"first": self.quiet_activity(orientation, 2)}, stall_scale=0.02,
                                     watch_focus=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        self.assertEqual(capture["kind"], "springBoardFocus")
        self.assertTrue(capture["rounds"][0]["samples"]["SpringBoard"]["callGraph"])
        self.assertTrue((self.diagnostics / capture["directory"] / "SpringBoard-1.txt").exists())
        self.assertEqual([call[:3] for call in self.samples()], [[str(SPRINGBOARD_PID), "1", "10"]])

    def test_springboard_focus_spends_its_two_slots_only_when_sampling_springboard(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        sampled = []

        def sample(pid, path, seconds=supervise.SAMPLE_SECONDS, limit=supervise.SAMPLE_LIMIT_SECONDS, background=True):
            sampled.append((pid, seconds, background))
            return {"callGraph": False}  # A failed symbol read still counts.

        def jobs(directory, record):
            if len(captures.records) == 1:
                return {"testmanagerd": TESTMANAGERD_PID}
            if len(captures.records) == 2:
                active.clear()  # XCTest moved on during discovery.
            return {"app": APP_PID, "SpringBoard": SPRINGBOARD_PID, "testmanagerd": TESTMANAGERD_PID}

        active = threading.Event()
        with mock.patch.object(captures, "jobs", jobs), mock.patch.object(captures, "sample", sample):
            for test, expected in ((OWN_GAME, 0), (OWN_GAME, 0), (OWN_GAME, 1),
                                   (QUERY_SELECTOR, 2), (QUERY_SELECTOR, 2)):
                active.set()
                captures.request("springBoardFocus", test, "Setting device orientation to Portrait", 30, active.is_set)
                captures.future.result(timeout=5)
                self.assertEqual(len(sampled), expected)
        self.assertEqual(captures.records[1]["activityEndedBeforeRound"], 1)
        self.assertEqual(sampled, [(SPRINGBOARD_PID, 1, False)] * 2)
        self.assertEqual(captures.skipped, {"springBoardFocus": 1})

    def test_keyboard_sample_does_not_wait_for_a_notice_probe_or_ordinary_worker(self):
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        self.addCleanup(captures.finish, 0)
        captures.probe_read = threading.Event()
        captures.counts["appIdleWait"] = supervise.STACK_CAPTURE_LIMITS["appIdleWait"]
        ready, sampled, notified = threading.Event(), threading.Event(), threading.Event()
        captures.future = captures.pool.submit(ready.wait, 5)

        def notice(*args, **kwargs):
            notified.set()
            return {"sampledBeforeReturn": sampled.wait(3)}

        def sample(*args, **kwargs):
            seen = notified.wait(3)
            sampled.set()
            return {"notificationStarted": seen}

        try:
            with mock.patch.object(captures, "jobs", return_value={"app": APP_PID}), \
                    mock.patch.object(supervise, "collect", notice), mock.patch.object(captures, "sample", sample):
                captures.request("keyboardIdleWait", KEYBOARD_SELECTOR, APP_IDLE_WAIT, 20, lambda: True)
                captures.keyboard_future.result(timeout=5)
        finally:
            ready.set()
        self.assertEqual(captures.before_probe, 0)
        capture, = captures.records
        self.assertTrue(capture["keyboardSnapshot"]["sampledBeforeReturn"])
        self.assertTrue(capture["rounds"][0]["sample"]["notificationStarted"])

    def test_keyboard_wait_posts_once_and_keeps_one_normal_priority_sample_and_log_even_on_success(self):
        self.env.update(FAKE_SAMPLE_SYMBOL_SECONDS="0.5", FAKE_NOTIFY_EXIT="1")
        probe = dict(xctest_line(time.time(), "focus=true"), category="KeyboardInvestigation")
        (self.root / "idle-log.ndjson").write_text(touch_log(probe))
        scenario = {"exit": 0, "summary": PASSED_SUMMARY, "console": [KEYBOARD_STARTED, SEARCH_TAP, APP_IDLE_WAIT,
                    [3, KEYBOARD_STARTED.replace("started.", "passed (3.000 seconds).")]]}
        result = self.run_supervisor({"first": scenario}, watch_keyboard=True, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        self.assertEqual(capture["kind"], "appIdleWait")
        self.assertEqual(capture["keyboardSnapshot"]["exitCode"], 1)
        notice, = [c for c in self.calls("xcrun.jsonl") if "notifyutil" in c]
        self.assertEqual(notice, ["simctl", "spawn", UDID, "notifyutil", "-p",
                                  "com.honganhkhoa.Surround.debug.keyboard.snapshot"])
        taken, = capture["rounds"]
        self.assertTrue(taken["sample"]["callGraph"])
        self.assertEqual(self.calls("taskpolicy.jsonl"), [])
        wait, = self.status()["idleWaits"]["longest"]
        self.assertIn('category == "KeyboardInvestigation"', wait["query"]["command"][-1])
        self.assertIn("focus=true", (self.diagnostics / wait["log"]).read_text())

    def test_a_quiet_idle_wait_samples_the_app_three_times_and_decides_nothing(self):
        # Scaled by 0.05, the app is sampled after 1 s of quiet, its rounds starting 0.25 s apart.
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 4)}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"[SurroundCI] Wait for com.honganhkhoa.Surround to idle stayed quiet for 1 s in " +
                      CANCELLED_SELECTOR.encode() + b"; sampling stacks into ", result.stdout)
        status = self.status()
        self.assertEqual(status["exitCode"], 0)
        capture, = status["stacks"]["captures"]
        self.assertEqual((capture["kind"], capture["test"], capture["directory"]),
                         ("appIdleWait", CANCELLED_SELECTOR, "stacks/01-appIdleWait-testNothingLeadsOpensActivity"))
        self.assertEqual(capture["pids"], {"app": APP_PID, "backboardd": BACKBOARDD_PID, "SpringBoard": SPRINGBOARD_PID,
                                           "testmanagerd": TESTMANAGERD_PID})
        self.assertEqual(len(capture["rounds"]), 3)
        self.assertNotIn("activityEndedBeforeRound", capture)
        for number, sampled in enumerate(capture["rounds"], 1):
            self.assertEqual(sampled["ps"].split()[0], str(APP_PID))
            self.assertEqual((sampled["sample"]["exitCode"], sampled["sample"]["callGraph"]), (0, True))
            self.assertTrue((self.diagnostics / capture["directory"] / "app-{}.txt".format(number)).exists())
        # Without -mayDie, which would read every symbol before the first stack. Each round's sample starts on
        # its own thread, so on a busy Mac they may start out of order.
        self.assertEqual(sorted(self.samples()), [[str(APP_PID), "2", "10", "-file", str(
            self.diagnostics / capture["directory"] / "app-{}.txt".format(number))] for number in (1, 2, 3)])
        self.assertIn(["simctl", "spawn", UDID, "launchctl", "list"], self.calls("xcrun.jsonl"))

    def test_an_idle_wait_that_ends_stops_the_app_samples(self):
        # Scaled by 0.2, the app is sampled after 4 s of quiet and its rounds start a second apart; the next
        # activity comes 4.5 s in, while the first round is sampled.
        self.env["FAKE_SAMPLE_SECONDS"] = "0.6"
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 7, after=4.5)}, stall_scale=0.2)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        self.assertEqual(len(capture["rounds"]), 1)
        self.assertEqual(capture["activityEndedBeforeRound"], 2)

    def test_an_idle_wait_that_ends_while_the_jobs_are_listed_takes_no_round(self):
        # Scaled by 0.05, the app's capture is asked for 1 s in; its job list takes 1.5 s, and the next activity
        # comes at 1.3 s.
        self.env["FAKE_LAUNCHCTL_SECONDS"] = "1.5"
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 4, after=1.3)}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        self.assertEqual((capture["rounds"], capture["activityEndedBeforeRound"]), ([], 1))
        self.assertEqual(self.samples(), [])

    def test_a_quiet_synthesized_event_samples_backboardd_springboard_and_testmanagerd(self):
        # Scaled by 0.05, after 0.2 s of quiet.
        result = self.run_supervisor({"first": self.quiet_activity("    t =    19.97s     Synthesize event", 2)},
                                     stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        self.assertEqual(capture["kind"], "touchConfirmation")
        # Three rounds, a period apart (5 s, scaled to 0.25 s), each of all three processes.
        self.assertEqual(len(capture["rounds"]), 3)
        for taken in capture["rounds"]:
            self.assertEqual(sorted(taken["samples"]), ["SpringBoard", "backboardd", "testmanagerd"])
            self.assertTrue(all(sampled["callGraph"] for sampled in taken["samples"].values()))
            self.assertTrue(taken["activityStillLatest"])
        self.assertEqual(sorted(call[0] for call in self.samples()),
                         sorted([str(BACKBOARDD_PID), str(SPRINGBOARD_PID), str(TESTMANAGERD_PID)] * 3))
        self.assertTrue((self.diagnostics / capture["directory"] / "testmanagerd-3.txt").exists())

    def test_a_quiet_synthesized_event_keeps_sampling_after_xctest_moves_on(self):
        # XCTest confirms an event itself after 5 s; the stall it waited on can last longer.
        # Scaled by 0.2, the capture is requested 0.8 s after the event began, and once the simulator's job list
        # is read its rounds come a second apart; XCTest moves on at 1.4 s.
        result = self.run_supervisor({"first": self.quiet_activity("    t =    19.97s     Synthesize event", 4,
                                                                   after=1.4)}, stall_scale=0.2)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        self.assertEqual([taken["activityStillLatest"] for taken in capture["rounds"]], [True, False, False])

    def test_samples_read_symbols_in_the_background_and_rounds_keep_their_time(self):
        # Each sample takes 0.1 s to sample, then 1.5 s for symbols. Scaled by 0.05, the rounds start
        # 0.25 s apart, while the first round still reads its symbols.
        self.env.update(FAKE_SAMPLE_SECONDS="0.1", FAKE_SAMPLE_SYMBOL_SECONDS="1.5")
        result = self.run_supervisor({"first": self.quiet_activity("    t =    19.97s     Synthesize event", 4)},
                                     stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        starts = [datetime.strptime(taken["atUTC"], "%Y-%m-%dT%H:%M:%S.%fZ").timestamp() for taken in capture["rounds"]]
        self.assertEqual(len(starts), 3)
        self.assertLess(starts[2] - starts[0], 1.2)
        sampled = [record for taken in capture["rounds"] for record in taken["samples"].values()]
        self.assertTrue(all(record["callGraph"] for record in sampled))
        # Each moved to background priority once it said it had sampled, well before its symbols were read.
        self.assertTrue(all(record["backgroundAfterSeconds"] < 1.4 for record in sampled), sampled)
        moved = self.calls("taskpolicy.jsonl")
        self.assertEqual(len(moved), 9)
        self.assertTrue(all(call[:2] == ["-b", "-p"] for call in moved))

    def test_a_call_graph_without_a_thread_is_no_stacks_and_a_silent_sample_keeps_its_priority(self):
        # A sample that never says it has sampled stays at normal priority, and its empty call graph
        # counts as no stacks, as it would in the job's probe.
        self.env["FAKE_SAMPLE_EMPTY"] = "1"
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 4)}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        self.assertEqual([(taken["sample"]["exitCode"], taken["sample"]["callGraph"]) for taken in capture["rounds"]],
                         [(0, False)] * 3)
        self.assertFalse(any("backgroundAfterSeconds" in taken["sample"] for taken in capture["rounds"]))
        self.assertEqual(self.calls("taskpolicy.jsonl"), [])

    def test_a_slow_job_list_delays_the_rounds_and_never_bunches_them(self):
        # The simulator's job list may take up to 15 s. Scaled by 0.05, the rounds are 0.25 s apart and the list
        # takes 1 s, four rounds' worth: the rounds still start 0.25 s apart, counted from the first.
        self.env["FAKE_LAUNCHCTL_SECONDS"] = "1"
        result = self.run_supervisor({"first": self.quiet_activity("    t =    19.97s     Synthesize event", 4)},
                                     stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        capture, = self.status()["stacks"]["captures"]
        starts = [datetime.strptime(taken["atUTC"], "%Y-%m-%dT%H:%M:%S.%fZ").timestamp() for taken in capture["rounds"]]
        self.assertEqual(len(starts), 3)
        # Each round waits for its own time from the first. Counted from the request, all three started within 20 ms
        # of each other in 16 runs.
        self.assertGreaterEqual(starts[1] - starts[0], 0.2, starts)
        self.assertGreaterEqual(starts[2] - starts[0], 0.45, starts)

    def test_stack_captures_have_a_limit_and_never_overlap(self):
        def events(count, apart=1.5):
            # Scaled by 0.05, each event's capture is requested 0.2 s after it begins, and its rounds start
            # 0.25 s apart once the simulator's job list is read.
            return ([CANCELLED_TOUCH_STARTED, CANCELLED_TOUCH_START_PRINTED]
                    + [[apart, "    t =    {}.00s     Synthesize event".format(20 + number)] for number in range(count)]
                    + [[apart, CANCELLED_TOUCH_FAILED.replace("failed", "passed")]])
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "console": events(8)}},
                                     stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        stacks = self.status()["stacks"]
        self.assertEqual(len(stacks["captures"]), 6)
        self.assertEqual(stacks["skipped"], {"touchConfirmation": 2})
        # While one capture runs, later quiet events are skipped; the step's end lets it finish.
        self.tearDown()
        self.setUp()
        self.env["FAKE_SAMPLE_SECONDS"] = "1"
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "console": events(3, 0.5)}},
                                     stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        stacks = self.status()["stacks"]
        self.assertEqual(len(stacks["captures"]), 1)
        self.assertEqual(stacks["skipped"], {"touchConfirmation": 2})
        self.assertEqual(len(stacks["captures"][0]["rounds"]), 3)
        for taken in stacks["captures"][0]["rounds"]:
            self.assertEqual(sorted(taken["samples"]), ["SpringBoard", "backboardd", "testmanagerd"])
            self.assertTrue(all(sampled["exitCode"] == 0 for sampled in taken["samples"].values()))

    def test_a_failed_capture_leaves_the_outcome_alone(self):
        scenarios = {
            "sample fails": ({"FAKE_SAMPLE_EXIT": "1"}, False),
            "launchctl fails": ({"FAKE_LAUNCHCTL_EXIT": "1"}, False),
            "the test fails too": ({"FAKE_SAMPLE_EXIT": "1"}, True),
        }
        for name, (env, failed) in scenarios.items():
            with self.subTest(name):
                self.tearDown()
                self.setUp()
                self.env.update(env)
                # Quiet for 4 s, so the three rounds end well before the test does on a busy Mac.
                result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 4, failed=failed)},
                                             stall_scale=0.05)
                self.assertEqual(result.returncode, 65 if failed else 0, result.stdout)
                status = self.status()
                capture, = status["stacks"]["captures"]
                if "FAKE_LAUNCHCTL_EXIT" in env:
                    self.assertEqual(capture["launchctl"]["exitCode"], 1)
                    self.assertEqual(capture["error"], "the simulator's launchctl list exited 1")
                    self.assertEqual(self.samples(), [])
                else:
                    self.assertNotIn("activityEndedBeforeRound", capture)
                    self.assertEqual([(sampled["sample"]["exitCode"], sampled["sample"]["callGraph"])
                                      for sampled in capture["rounds"]], [(1, False)] * 3)
                if failed:
                    self.assertIsNone(status["rerun"]["tests"])

    def test_a_ci_job_probes_sample_once(self):
        runner_temp = self.root / "runner-temp"
        runner_temp.mkdir()
        # Each sample reads its symbols for 0.5 s once it has sampled.
        self.env.update(GITHUB_ACTIONS="true", RUNNER_TEMP=str(runner_temp), FAKE_SAMPLE_SYMBOL_SECONDS="0.5")
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "sleep": 1}})
        self.assertEqual(result.returncode, 0, result.stdout)
        probe = self.status()["stackProbe"]
        self.assertEqual((probe["directory"], probe["outcome"]), ("stacks/probe", "callGraph"))
        # backboardd only, as the step starts, reading its symbols at normal priority.
        self.assertEqual(list(probe["samples"]), ["backboardd"])
        sampled = probe["samples"]["backboardd"]
        self.assertTrue(sampled["callGraph"])
        self.assertIn("saidAfterSeconds", sampled)
        self.assertNotIn("backgroundAfterSeconds", sampled)
        # Then once more, as a capture samples, to show whether a later read is fast.
        self.assertEqual((probe["later"]["outcome"], "backgroundAfterSeconds" in probe["later"]["sample"]),
                         ("callGraph", True))
        self.assertEqual([call[:2] for call in self.samples()], [[str(BACKBOARDD_PID), "1"]] * 2)
        self.assertEqual(len(self.calls("taskpolicy.jsonl")), 1)
        marked = json.loads((runner_temp / supervise.STACK_PROBE_MARKER).read_text())
        self.assertEqual((marked["samples"], marked["later"], marked["outcome"]),
                         (probe["samples"], probe["later"], "callGraph"))
        # The job's next step copies the record and samples nothing.
        self.diagnostics = self.root / "TestResults" / "SurroundUITests-iPad-Messages-2-Diagnostics"
        self.bundle = str(self.root / "TestResults" / "SurroundUITests-iPad-Messages-2.xcresult")
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.status()["stackProbe"], {"earlierInThisJob": marked})
        self.assertEqual(len(self.samples()), 2)
        self.assertNotIn("earlierInThisJob", json.loads((runner_temp / supervise.STACK_PROBE_MARKER).read_text()))

    def ci_job(self):
        runner_temp = self.root / "runner-temp"
        runner_temp.mkdir(exist_ok=True)
        self.env.update(GITHUB_ACTIONS="true", RUNNER_TEMP=str(runner_temp))
        return runner_temp

    def next_step(self, number):
        self.diagnostics = self.root / "TestResults" / "SurroundUITests-iPad-Messages-{}-Diagnostics".format(number)
        self.bundle = str(self.root / "TestResults" / "SurroundUITests-iPad-Messages-{}.xcresult".format(number))

    def test_a_probe_that_found_no_backboardd_or_was_stopped_runs_again_once_in_the_next_step(self):
        runner_temp = self.ci_job()
        (self.root / "launchctl.txt").write_text("PID\tStatus\tLabel\n{}\t0\tcom.apple.SpringBoard\n".format(
            SPRINGBOARD_PID))
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "sleep": 1}})
        self.assertEqual(result.returncode, 0, result.stdout)
        probe = self.status()["stackProbe"]
        self.assertEqual((probe["outcome"], probe["error"], probe["attempt"]),
                         ("noProcess", "the simulator's launchctl list named none of backboardd", 1))
        self.assertEqual(self.samples(), [])
        # The next step probes again, and keeps what the first found.
        (self.root / "launchctl.txt").unlink()
        self.next_step(2)
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "sleep": 1}})
        self.assertEqual(result.returncode, 0, result.stdout)
        probe = self.status()["stackProbe"]
        self.assertEqual((probe["outcome"], probe["attempt"], probe["earlierInThisJob"]["outcome"]),
                         ("callGraph", 2, "noProcess"))
        self.assertEqual(len(self.samples()), 2)
        # A probe whose step ended first, that failed or that never wrote its record also runs again, but a
        # job probes at most twice; a timed-out probe is not repeated.
        for number, earlier, again in ((3, {"startedAtUTC": "2026-12-06T08:00:00.000Z", "attempt": 1}, True),
                                       (4, {"outcome": "stopped", "attempt": 1}, True), (5, "not json", True),
                                       (6, {"outcome": "error", "attempt": 1}, True),
                                       (7, {"outcome": "timedOut", "attempt": 1}, False),
                                       (8, {"outcome": "noProcess", "attempt": 2}, False),
                                       (9, {"startedAtUTC": "2026-12-06T08:00:00.000Z", "attempt": 2}, False)):
            with self.subTest(earlier=earlier):
                (runner_temp / supervise.STACK_PROBE_MARKER).write_text(
                    earlier if isinstance(earlier, str) else json.dumps(earlier))
                self.next_step(number)
                result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY}})
                self.assertEqual(result.returncode, 0, result.stdout)
                probe = self.status()["stackProbe"]
                self.assertEqual(("outcome" in probe, probe.get("attempt")), (again, 2 if again else None), probe)
                if isinstance(earlier, dict):
                    self.assertEqual(probe["earlierInThisJob"], earlier)
                else:
                    self.assertIn("error", probe["earlierInThisJob"])

    def test_a_probe_stopped_while_it_lists_the_jobs_records_that_it_was_stopped(self):
        self.env["FAKE_LAUNCHCTL_SECONDS"] = "5"
        self.diagnostics.mkdir(parents=True)
        marker = self.root / supervise.STACK_PROBE_MARKER
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        captures.probe_read = threading.Event()
        with mock.patch.dict(os.environ, self.env, clear=True):
            record = captures.probe(marker)
            self.assertEqual(json.loads(marker.read_text()), {"startedAtUTC": record["atUTC"], "attempt": 1})
            time.sleep(1)
            captures.finish(0)
        self.assertEqual((record["outcome"], record["error"]),
                         ("stopped", "the simulator's launchctl list was not read: stopped with the step"))
        self.assertEqual(json.loads(marker.read_text())["outcome"], "stopped")
        self.assertFalse(captures.probe_read.is_set())

    def test_a_ci_job_takes_no_idle_wait_capture_until_its_probe_has_a_call_graph(self):
        # The probe's sample takes 3 s, so the idle wait that stays quiet after 1 s comes first.
        self.ci_job()
        self.env["FAKE_SAMPLE_SECONDS_1"] = "3"
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 2)}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        status = self.status()
        self.assertEqual((status["stacks"]["captures"], status["stacks"]["skippedUntilProbeCallGraph"]), ([], 1))
        # The probe finished in the step's grace.
        self.assertEqual(status["stackProbe"]["outcome"], "callGraph")
        # Once the job's probe has its call graph, the next step's idle waits are sampled.
        self.next_step(2)
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 2)}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        status = self.status()
        self.assertEqual((len(status["stacks"]["captures"]), status["stacks"]["skippedUntilProbeCallGraph"]), (1, 0))

    def test_an_idle_wait_after_the_probes_call_graph_in_its_own_step_is_sampled(self):
        # The probe's sample takes 0.3 s; the app's idle wait begins 2 s into the test and is asked about 1 s
        # later (scaled by 0.05).
        self.ci_job()
        self.env["FAKE_SAMPLE_SECONDS_1"] = "0.3"
        scenario = self.quiet_activity(APP_IDLE_WAIT, 4)
        scenario["console"].insert(2, [2, '    t =     2.00s     Find the "activity.list" Other'])
        result = self.run_supervisor({"first": scenario}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        status = self.status()
        self.assertEqual(status["stackProbe"]["outcome"], "callGraph")
        capture, = status["stacks"]["captures"]
        self.assertEqual((capture["kind"], status["stacks"]["skippedUntilProbeCallGraph"]), ("appIdleWait", 0))

    def test_a_capture_does_not_wait_for_the_jobs_probe(self):
        # On a fresh Mac the probe reads the runtime's symbols for a minute or more.
        runner_temp = self.root / "runner-temp"
        runner_temp.mkdir()
        self.env.update(GITHUB_ACTIONS="true", RUNNER_TEMP=str(runner_temp), FAKE_SAMPLE_SECONDS_1="2")
        result = self.run_supervisor({"first": self.quiet_activity("    t =    19.97s     Synthesize event", 2)},
                                     stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        status = self.status()
        capture, = status["stacks"]["captures"]
        self.assertEqual((status["stacks"]["skipped"], status["stacks"]["skippedUntilProbeCallGraph"]), ({}, 0))
        self.assertTrue(all(sampled["callGraph"] for taken in capture["rounds"] for sampled in taken["samples"].values()))
        # The step's end gave the probe the captures' grace, and it finished in it.
        self.assertTrue(all(sampled["callGraph"] for sampled in status["stackProbe"]["samples"].values()))
        self.assertEqual(len(status["stackProbe"]["samples"]), 1)

    def test_a_job_list_cut_at_its_limit_is_read_as_far_as_it_got(self):
        # The list prints every job and hangs, as a hosted list did at its 15-s limit.
        self.env["FAKE_LAUNCHCTL_HOLD_SECONDS"] = "10"
        (self.root / "launchctl.txt").write_text(LAUNCHCTL_LISTING + "4600\t0\tcom.apple.cut-sh")
        self.diagnostics.mkdir(parents=True)
        captures = supervise.StackCaptures(UDID, self.diagnostics, threading.Event())
        record = {}
        with mock.patch.dict(os.environ, self.env, clear=True):
            pids = captures.jobs(self.diagnostics, record, limit=1)
        self.assertEqual(pids, {"app": APP_PID, "backboardd": BACKBOARDD_PID, "SpringBoard": SPRINGBOARD_PID,
                                "testmanagerd": TESTMANAGERD_PID})
        self.assertEqual(record["launchctl"]["error"], "timed out after 1 s")
        self.assertEqual(supervise.missing_jobs(record["launchctl"], ("backboardd",)),
                         "the simulator's launchctl list timed out after 1 s, and what it had printed named none "
                         "of backboardd")
        self.assertEqual(supervise.missing_jobs({"exitCode": 0}, ("app",)),
                         "the simulator's launchctl list named no single job of the app")
        self.assertEqual(supervise.missing_jobs({"error": "stopped with the step"}, ("app",)),
                         "the simulator's launchctl list was not read: stopped with the step")

    def test_a_tool_that_outlives_its_kill_is_killed_again_at_the_end(self):
        survivors = []
        sleeper = [sys.executable, "-c", "import time; time.sleep(30)"]
        with mock.patch.object(supervise, "stop_owned"):  # As a kill that did not take.
            record = supervise.collect(sleeper, self.root / "sleeper.txt", 0.3, lambda: False, survivors=survivors)
        self.assertTrue(record["stillRunningAfterKill"])
        self.assertTrue(alive(record["pid"]))
        captures = supervise.StackCaptures(UDID, self.root, threading.Event())
        captures.survivors = survivors
        captures.finish(0)
        self.assertEqual((record["stillRunningAtEnd"], alive(record["pid"])), (False, False))
        # A tool that ends keeps no pid.
        record = supervise.collect([sys.executable, "-c", "pass"], self.root / "quick.txt", 5, lambda: False,
                                   survivors=survivors)
        self.assertEqual((record["exitCode"], "pid" in record, len(survivors)), (0, False, 1))

    def test_a_step_log_read_scales_with_the_step_and_records_how_far_a_cut_read_got(self):
        self.assertEqual(supervise.report_limit(60, 1000), supervise.REPORT_QUERY_LIMIT_SECONDS)
        self.assertEqual(supervise.report_limit(2000, 1000), 300)
        self.assertEqual(supervise.report_limit(2000, 100), 100)
        # The read prints log's note and three entries, the last cut short, and hangs; a killed read never
        # prints log's closing count.
        start = time.time() - 30
        log = pace_log(stall("commit", start + 6, 4.0), stall("commit", start + 11, 0.1),
                       stall("commit", start + 16, 0.2)).splitlines()
        self.assertTrue(log[-1].startswith('{"count"'))
        (self.root / "step-log.ndjson").write_text("\n".join(log[:-2]) + "\n" + log[-2][:40])
        self.env["FAKE_STEP_LOG_HOLD_SECONDS"] = "10"
        output = self.root / "simulator-step-log.ndjson"
        with mock.patch.dict(os.environ, self.env, clear=True):
            record, sessions = supervise.read_step_log(UDID, start, [], output, 1, lambda: False)
        self.assertEqual((record["notRead"], sessions), ("timed out after 1 s", []))
        query = record["query"]
        self.assertEqual((query["limitSeconds"], query["bytes"]), (1, output.stat().st_size))
        self.assertAlmostEqual(query["logSeconds"], 30, delta=2)
        self.assertEqual(record["lastEntryUTC"], supervise.utc_stamp(start + 11))
        self.assertEqual(record["readThroughSeconds"], 11)
        self.assertIsNone(supervise.last_entry_time(self.root / "missing.ndjson"))
        # A large file is read only from its end: a tail that holds no whole entry gives none, though the file
        # has two. The tail's first line, which starts mid-entry (here 10 bytes before the first entry ends),
        # does not parse and is skipped. A file that ends in a newline reads the same.
        self.assertIsNone(supervise.last_entry_time(output, tail=30))
        tail = 10 + 1 + len(log[-3]) + 1 + 40
        # The log's timestamps hold microseconds.
        self.assertAlmostEqual(supervise.last_entry_time(output, tail=tail), start + 11, delta=1e-3)
        with open(output, "a") as stream:
            stream.write(log[-2][40:] + "\n")
        self.assertAlmostEqual(supervise.last_entry_time(output, tail=tail), start + 16, delta=1e-3)

    def test_a_failed_step_whose_log_read_was_cut_reads_its_failed_tests_touches_first(self):
        self.env["TZ"] = "UTC"
        start = datetime(2026, 11, 28, 10, 24, 4, 686000, tzinfo=timezone.utc).timestamp()
        (self.root / "step-log.ndjson").write_text(pace_log())
        (self.root / "touch-log.ndjson").write_text(touch_log(*touch_lines(
            "105F690000060", start + 20, start + 20.01, start + 22.3, start + 22.4)))
        (self.root / "springboard-log.ndjson").write_text(touch_log(*[
            springboard_line(start + offset, "event", "Common") for offset in (20.1, 21.8, 22.35)]))
        self.env["FAKE_STEP_LOG_HOLD_SECONDS"] = "10"

        class Supervisor:
            external_signals = []

            def remaining(self):
                return 600

        attempt = {"startedAt": start, "exitCode": 65,
                   "tests": [{"test": CANCELLED_SELECTOR, "startedAt": start, "seconds": 32.738, "outcome": "failed"}]}
        status = {"attempts": [attempt]}
        output = self.root / "reports-output"
        output.mkdir()
        with mock.patch.dict(os.environ, self.env, clear=True), \
                mock.patch.object(supervise, "report_limit", lambda seconds, left: min(left, 1)):
            supervise.step_reports(Supervisor(), argparse.Namespace(simulator=UDID), status, output, True)
        self.assertTrue(status["stepLog"]["notRead"].startswith("timed out"))
        read = status["stepLog"]["springBoardSilences"][CANCELLED_SELECTOR]
        self.assertEqual((read["touchQuery"]["exitCode"], read["touchLog"]), (0, "touch-log-1.ndjson"))
        self.assertEqual((read["lines"], read["touches"], read["longest"][0]["longestSilenceSeconds"]), (3, 1, 1.7))
        self.assertEqual((output / "touch-log-1.ndjson").read_text(), (self.root / "touch-log.ndjson").read_text())
        # A test in which no touch went down reads nothing more.
        (self.root / "touch-log.ndjson").write_text(touch_log())
        status = {"attempts": [attempt]}
        shutil.rmtree(output)
        output.mkdir()
        with mock.patch.dict(os.environ, self.env, clear=True), \
                mock.patch.object(supervise, "report_limit", lambda seconds, left: min(left, 1)):
            supervise.step_reports(Supervisor(), argparse.Namespace(simulator=UDID), status, output, True)
        read = status["stepLog"]["springBoardSilences"][CANCELLED_SELECTOR]
        self.assertEqual((read["touches"], "query" in read), (0, False))

    def test_the_longest_idle_waits_read_xctests_requests_and_replies(self):
        # The app's idle wait is recorded from its own line until the test ends 4 s later; the watch asks about
        # it 1 s in (scaled by 0.05). XCTest asked twice whether animations were idle and answered once; it
        # answered the run loop at once.
        now = time.time()
        (self.root / "idle-log.ndjson").write_text(touch_log(
            xctest_line(now - 3, supervise.XCTEST_IDLE_LINES[0][1]),
            xctest_line(now - 2.9, supervise.XCTEST_IDLE_LINES[1][1] + " with error: (null)"),
            xctest_line(now - 2.8, supervise.XCTEST_IDLE_LINES[2][1]),
            xctest_line(now - 2.79, supervise.XCTEST_IDLE_LINES[3][1]),
            xctest_line(now - 2.5, supervise.XCTEST_IDLE_LINES[0][1])))
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 4)}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        waits = self.status()["idleWaits"]
        wait, = waits["longest"]
        self.assertEqual((waits["waits"], wait["test"], wait["counts"]), (1, CANCELLED_SELECTOR, {
            "animationsIdleRequests": 2, "animationsIdleReplies": 1, "runLoopIdleRequests": 1,
            "runLoopIdleReplies": 1, "unmatchedAnimationStops": 0}))
        self.assertEqual(wait["animationsUnansweredSinceUTC"], supervise.utc_stamp(now - 2.5))
        self.assertAlmostEqual(wait["seconds"], 4, delta=0.5)
        self.assertIn("passed", wait["endedWith"])
        read, = [call for call in self.calls("xcrun.jsonl") if call[-1] == supervise.XCTEST_IDLE_PREDICATE]
        self.assertEqual(read[5:7], ["--start", "@{}".format(int(datetime.strptime(
            wait["startUTC"], "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc).timestamp() - 1))])
        # A passing step keeps none of the lines; a failed one keeps them.
        self.assertNotIn("log", wait)
        self.assertFalse(list(self.diagnostics.glob("xctest-idle-log-*")))
        self.tearDown()
        self.setUp()
        (self.root / "idle-log.ndjson").write_text(touch_log(xctest_line(time.time(), supervise.XCTEST_IDLE_LINES[4][1])))
        result = self.run_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 4, failed=True)}, stall_scale=0.05)
        self.assertEqual(result.returncode, 65, result.stdout)
        wait, = self.status()["idleWaits"]["longest"]
        self.assertEqual((wait["counts"]["unmatchedAnimationStops"], wait["log"]), (1, "xctest-idle-log-1.ndjson"))
        self.assertTrue((self.diagnostics / wait["log"]).exists())
        # A step without a quiet idle wait reads none.
        self.tearDown()
        self.setUp()
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY}})
        self.assertEqual(self.status()["idleWaits"], {"waits": 0, "longest": []})

    def test_an_idle_wait_under_way_when_xcodebuild_exits_ends_with_its_attempt(self):
        # xcodebuild exits 3 s into a quiet idle wait, with no line to end it; the read of the step's log then
        # takes 2 s, which the wait does not include.
        self.env["FAKE_STEP_LOG_SECONDS"] = "2"
        scenario = {"exit": 0, "summary": PASSED_SUMMARY, "sleep": 3,
                    "console": [CANCELLED_TOUCH_STARTED, CANCELLED_TOUCH_START_PRINTED, APP_IDLE_WAIT]}
        result = self.run_supervisor({"first": scenario}, stall_scale=0.05)
        self.assertEqual(result.returncode, 0, result.stdout)
        wait, = self.status()["idleWaits"]["longest"]
        self.assertIsNone(wait["endedWith"])
        self.assertAlmostEqual(wait["seconds"], 3, delta=0.5)

    def test_an_idle_wait_under_way_when_the_stall_watch_fails_ends_with_the_watch(self):
        class Raising:
            def __call__(self, *arguments):
                raise BrokenPipeError("the runner's stderr closed")

        waits = []
        supervisor = supervise.Supervisor(argparse.Namespace(deadline_seconds=60))
        supervisor.watch = supervise.StallWatch(Raising(), 0.05, waits)
        start = time.monotonic()
        supervisor.watch_console("feed", CANCELLED_TOUCH_STARTED, start)
        supervisor.watch_console("feed", APP_IDLE_WAIT, start)
        supervisor.watch_console("check", start + 2)
        self.assertEqual((supervisor.watch, supervisor.watch_error),
                         (None, "BrokenPipeError: the runner's stderr closed"))
        wait, = waits
        self.assertEqual(wait["endedWith"], "the stall watch failed")
        self.assertAlmostEqual(wait["end"], time.time(), delta=1)
        # Waits are read only by their recorded ends.
        self.assertEqual(supervise.idle_wait_logs(UDID, [dict(wait, end=None)], self.root, lambda: 600,
                                                  lambda: False, keep=False), {"waits": 1, "longest": []})

    def test_a_dropped_event_watch_that_fails_mid_stream_records_when_its_stream_ended(self):
        # Asking for stacks at the first drop fails, as a write to a full disk would.
        (self.root / "stream.ndjson").write_text(touch_log(DROPPED))
        watch = supervise.DropWatch(UDID, self.root, mock.Mock(side_effect=OSError("disk full")), lambda: None)
        with mock.patch.dict(os.environ, self.env, clear=True):
            watch.start()
            watch.thread.join(timeout=10)
        # The watch stopped its own stream before it ended, not finish().
        self.assertEqual((watch.thread.is_alive(), watch.child.poll() is None, watch.child.stdout.closed),
                         (False, False, True))
        record = watch.finish()
        self.assertEqual((record["error"], record["streams"]), ("OSError: disk full", 1))
        times, = record["streamTimes"]
        self.assertEqual(set(times), {"startedAtUTC", "firstLineAtUTC", "endedAtUTC"})

    def step_log_calls(self):
        return [call for call in self.calls("xcrun.jsonl") if "--signpost" in call]

    def springboard_calls(self):
        return [call for call in self.calls("xcrun.jsonl") if call[-1] == supervise.SPRINGBOARD_LOG_PREDICATE]

    def test_failed_player_search_keeps_the_trace_and_warning_in_the_one_step_read(self):
        selector = "SurroundUITests/MessagesNavigationUITests/testPlayerSearchProfileBackAndMessageOnlyActions"
        failure = "XCTAssertTrue failed - Expected a usable messages.search.profile.429553 on the visible destination."
        summary = dict(ASSERTION_SUMMARY, testFailures=[{
            "targetName": "SurroundUITests", "testIdentifierString": selector.split("/", 1)[1] + "()",
            "failureText": failure}])
        console = result_lines(selector, "failed", CANCELLED_TOUCH_START_PRINTED, "error: {} : " + failure)
        trace = dict(xctest_line(CANCELLED_AT, "player search task=4 start length=3"),
                     subsystem="com.honganhkhoa.Surround", category="KeyboardInvestigation")
        warning = dict(xctest_line(CANCELLED_AT, "onChange(of: SearchIdentity) action tried to update multiple times per frame."),
                       subsystem="com.apple.SwiftUI", category="Invalid Configuration")
        lines = pace_log(trace, warning)
        (self.root / "step-log.ndjson").write_text(lines)
        result = self.run_supervisor({"first": {"exit": 65, "summary": summary, "console": console}})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.status()["attempts"]), 1)
        self.assertEqual(len(self.step_log_calls()), 1)
        predicate = self.step_log_calls()[0][-1]
        self.assertIn(supervise.STEP_LOG_PREDICATE, predicate)
        self.assertIn('category == "KeyboardInvestigation"', predicate)
        self.assertIn('eventMessage CONTAINS "SearchIdentity"', predicate)
        self.assertEqual((self.diagnostics / "simulator-step-log.ndjson").read_text(), lines)

    def test_a_step_reads_its_log_once_and_keeps_the_lines_only_when_it_fails(self):
        self.env["TZ"] = "UTC"  # The console's start times are the runner's, UTC on CI.
        start = datetime(2026, 11, 28, 10, 24, 4, 686000, tzinfo=timezone.utc).timestamp()
        (self.root / "step-log.ndjson").write_text(pace_log(
            stall("commit", start + 6, 4.0), stall("updateSequence", start + 10, 0.3),
            stall("commit", start + 11, 0.1), springboard_line(start - 4.686 + 15.5),
            animation_count_line(start + 5, "Correcting XCTest's count of running animations"),
            *(animation_count_line(start + 6, "An animation's start came twice: " + name)
              for name in ("opacity", "no key path")),
            *(animation_count_line(start + 7, "An animation's start came after its end: " + name)
              for name in ("position", "bounds.size", "contentsTransform")),
            *(animation_count_line(start + 8, "An animation's end came without a start: " + name)
              for name in ("position", "bounds.size", "contentsTransform", "opacity")),
            *touch_lines("105F690000050", start + 12, start + 12.01, start + 12.2, start + 12.3)))
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "console": PASSING_CONSOLE}})
        self.assertEqual(result.returncode, 0, result.stdout)
        status = self.status()
        step_log = status["stepLog"]
        # One query, from two seconds before the attempt began, after the tests.
        self.assertEqual(self.step_log_calls(), [[
            "simctl", "spawn", UDID, "log", "show", "--start", "@{}".format(int(status["attempts"][0]["startedAt"] - 2)),
            "--signpost", "--style", "ndjson", "--predicate", supervise.STEP_LOG_PREDICATE]])
        self.assertEqual((step_log["query"]["exitCode"], step_log["counts"]),
                         (0, {"lines": 20, "notes": 2, "unparsed": 0, "noBeginTime": 0}))
        self.assertEqual(step_log["query"]["limitSeconds"], supervise.REPORT_QUERY_LIMIT_SECONDS)
        self.assertEqual(step_log["animationCount"],
                         {"launches": 1, "startsTwice": 2, "startsAfterEnd": 3, "endsWithoutStart": 4})
        timed, skipped = step_log["pace"]["tests"]
        self.assertEqual((timed["test"], timed["outcome"], timed["launchCommits"]), (CANCELLED_SELECTOR, "passed", [4.0]))
        self.assertEqual((timed["updateSequence"]["n"], timed["commit"]["n"], timed["commit"]["max"]), (1, 1, 0.1))
        self.assertEqual((skipped["outcome"], "noStallSignposts" in skipped), ("skipped", False))
        # SpringBoard's tick 15.5 s late fell in the test; the touch went down and dropped nothing.
        ticks = step_log["springBoardMinuteTicks"]
        self.assertEqual((ticks["ticks"], ticks["late"]), (1, [{"atUTC": "2026-11-28T10:24:15.500Z",
                                                                "lateSeconds": 15.5, "test": CANCELLED_SELECTOR,
                                                                "outcome": "passed"}]))
        self.assertEqual((step_log["touches"]["touches"], step_log["touches"]["wentDown"],
                          step_log["touches"]["listed"]), (1, 1, []))
        # A passing step reads no SpringBoard lines, and keeps none of the log's.
        self.assertNotIn("springBoardSilences", step_log)
        self.assertEqual(self.springboard_calls(), [])
        self.assertFalse((self.diagnostics / "simulator-step-log.ndjson").exists())
        # A failed step keeps what the log gave.
        self.tearDown()
        self.setUp()
        (self.root / "step-log.ndjson").write_text(pace_log(stall("updateSequence", start + 10, 0.3)))
        result = self.run_supervisor({"first": self.cancelled_touch(log=touch_log())})
        self.assertEqual(result.returncode, 65, result.stdout)
        step_log = self.status()["stepLog"]
        self.assertEqual(step_log["pace"]["tests"][0]["outcome"], "failed")
        self.assertEqual(step_log["pace"]["tests"][0]["updateSequence"]["n"], 1)
        self.assertEqual(step_log["springBoardSilences"], {})  # No touch went down in the failed test.
        self.assertEqual((self.diagnostics / "simulator-step-log.ndjson").read_text(),
                         (self.root / "step-log.ndjson").read_text())

    def test_late_demo_release_is_diagnostic_only_by_default(self):
        self.env["TZ"] = "UTC"
        begin = datetime(2026, 12, 24, 14, 7, 47, 645000, tzinfo=timezone.utc).timestamp()
        log = pace_log(*dismissal_lines(begin))
        (self.root / "dismissal-log.ndjson").write_text(log)
        result = self.run_supervisor({"first": {"exit": 65, "summary": DEMO_SUMMARY, "console": DEMO_CONSOLE}})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.calls()), 1)
        status = self.status()
        self.assertIsNone(status["rerun"]["tests"])
        self.assertIn(b"::warning title=Late popover release::", result.stdout)
        record = status["stepLog"]["demoDismissals"][DEMO_SELECTOR]
        self.assertEqual(record["lateRelease"]["springBoardUpAfterLiftMS"], 350)
        self.assertEqual(record["lateRelease"]["appUpAtUTC"], "2026-12-24T14:07:47.775Z")
        self.assertEqual((self.diagnostics / record["log"]).read_text(), log)
        self.assertEqual([call for call in self.calls("xcrun.jsonl") if "_UISystemGestureWindow" in call[-1]], [[
            "simctl", "spawn", UDID, "log", "show", "--start", "@{}".format(int(begin)),
            "--end", "@{}".format(int(begin + 5.47) + 1), "--style", "ndjson",
            "--predicate", supervise.DISMISSAL_LOG_PREDICATE]])

    def run_dismissal(self, rerun, selector=DEMO_SELECTOR, **dispatch):
        self.env["TZ"] = "UTC"
        begin = datetime(2026, 12, 24, 14, 7, 47, 645000, tzinfo=timezone.utc).timestamp()
        (self.root / "dismissal-log.ndjson").write_text(pace_log(*dismissal_lines(begin, **dispatch)))
        case = "-[{}.{} {}]".format(*selector.split("/"))
        console = [line.replace(DEMO_CASE.strip("'"), case) for line in DEMO_CONSOLE]
        failure = dict(DEMO_SUMMARY["testFailures"][0], testIdentifierString=selector.split("/", 1)[1] + "()")
        first = {"exit": 65, "summary": dict(DEMO_SUMMARY, testFailures=[failure]), "console": console}
        return self.run_supervisor({"first": first, "rerun": rerun}, rerun_release=True)

    def test_late_release_reruns_only_the_failed_link_and_keeps_the_trace_after_recovery(self):
        menu = "SurroundUITests/GameControlUITests/testALinkClosesWhateverCoversTheWindow"
        result = self.run_dismissal({"exit": 0, "summary": PASSED_SUMMARY,
                                     "console": result_lines(menu, "passed")}, selector=menu)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(b"::warning title=Late popover release recovered::", result.stdout)
        first, rerun = self.calls()
        self.assertEqual([option for option in rerun if "-testing" in option], ["-only-testing:" + menu])
        status = self.status()
        self.assertEqual(status["rerun"]["causes"], ["lateRelease"])
        self.assertEqual(status["rerun"]["neededSeconds"], 173)
        record = status["stepLog"]["demoDismissals"][menu]
        self.assertEqual(record["lateRelease"]["springBoardUpAfterLiftMS"], 350)
        self.assertEqual((self.diagnostics / record["log"]).read_bytes(),
                         (self.root / "dismissal-log.ndjson").read_bytes())
        self.assertEqual(len([c for c in self.calls("xcrun.jsonl") if "_UISystemGestureWindow" in c[-1]]), 1)

    def test_a_second_late_release_stays_red_and_keeps_both_traces_without_rereading_the_first(self):
        result = self.run_dismissal({"exit": 65, "summary": DEMO_SUMMARY, "console": DEMO_CONSOLE})
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.calls()), 2)
        records = self.status()["stepLog"]["demoDismissals"]
        self.assertEqual(set(records), {DEMO_SELECTOR, "rerun " + DEMO_SELECTOR})
        self.assertEqual(len({r["log"] for r in records.values()}), 2)
        self.assertEqual(len([c for c in self.calls("xcrun.jsonl") if "_UISystemGestureWindow" in c[-1]]), 2)

    def test_an_on_time_release_cannot_rerun_the_assertion(self):
        result = self.run_dismissal({}, system=(.047, .130))
        self.assertEqual(result.returncode, 65, result.stdout)
        self.assertEqual(len(self.calls()), 1)
        self.assertNotIn("lateRelease", self.status()["stepLog"]["demoDismissals"][DEMO_SELECTOR])
        self.assertEqual(len([c for c in self.calls("xcrun.jsonl") if "_UISystemGestureWindow" in c[-1]]), 1)

    def test_late_release_needs_the_same_test_to_pass(self):
        result = self.run_dismissal({"exit": 0, "summary": PASSED_SUMMARY,
                                     "console": result_lines(QUERY_SELECTOR, "passed")})
        self.assertEqual(len(self.calls()), 2)
        self.assertEqual(result.returncode, 65, result.stdout)

    def test_a_failed_step_reads_springboard_inside_its_failed_tests_touches(self):
        self.env["TZ"] = "UTC"
        start = datetime(2026, 11, 28, 10, 24, 4, 686000, tzinfo=timezone.utc).timestamp()
        (self.root / "step-log.ndjson").write_text(pace_log(*touch_lines(
            "105F690000060", start + 20, start + 20.01, start + 22.3, start + 22.4, drops=[start + 21.6], latent=True)))
        lines = [springboard_line(start + offset, "event", "Common") for offset in (20.1, 20.3, 21.8, 22.35)]
        (self.root / "springboard-log.ndjson").write_text(touch_log(*lines))
        result = self.run_supervisor({"first": self.cancelled_touch(log=touch_log())})
        self.assertEqual(result.returncode, 65, result.stdout)
        silences = self.status()["stepLog"]["springBoardSilences"]
        read = silences[CANCELLED_SELECTOR]
        # One read of the failed test's window, from two seconds before it to two after.
        self.assertEqual(self.springboard_calls(), [[
            "simctl", "spawn", UDID, "log", "show", "--start", "@{}".format(int(start - 2)),
            "--end", "@{}".format(int(start + 32.738 + 2) + 1), "--style", "ndjson",
            "--predicate", supervise.SPRINGBOARD_LOG_PREDICATE]])
        self.assertEqual((read["lines"], read["touches"], read["longest"][0]["longestSilenceSeconds"],
                          read["longest"][0]["droppedEvents"], read["log"]), (4, 1, 1.5, 1, "springboard-log-1.ndjson"))
        self.assertEqual((self.diagnostics / read["log"]).read_text(), (self.root / "springboard-log.ndjson").read_text())
        # A silence under a second keeps no lines.
        self.tearDown()
        self.setUp()
        (self.root / "step-log.ndjson").write_text(pace_log(*touch_lines(
            "105F690000061", start + 20, start + 20.01, start + 20.2, start + 20.3)))
        (self.root / "springboard-log.ndjson").write_text(touch_log(springboard_line(start + 20.1, "event", "Common")))
        result = self.run_supervisor({"first": self.cancelled_touch(log=touch_log())})
        self.assertEqual(result.returncode, 65, result.stdout)
        read = self.status()["stepLog"]["springBoardSilences"][CANCELLED_SELECTOR]
        self.assertEqual((read["longest"][0]["longestSilenceSeconds"], "log" in read), (0.2, False))
        self.assertFalse(list(self.diagnostics.glob("springboard-log-*")))

    def test_the_log_of_a_simulator_that_is_not_booted_is_not_read(self):
        (self.root / "sim-state").write_text("Shutdown")
        result = self.run_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "console": PASSING_CONSOLE}})
        self.assertEqual(result.returncode, 0, result.stdout)
        step_log = self.status()["stepLog"]
        self.assertEqual(step_log["notRead"], "simctl spawn exited 149")
        self.assertNotIn("pace", step_log)
        self.assertEqual([call for call in self.calls("xcrun.jsonl") if call[:2] == ["simctl", "boot"]], [])

    def test_a_signal_during_the_reports_ends_the_step(self):
        self.env["FAKE_STEP_LOG_SECONDS"] = "20"
        process = self.start_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY, "console": PASSING_CONSOLE}})
        deadline = time.monotonic() + 20
        while not self.step_log_calls() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(self.step_log_calls())
        process.send_signal(signal.SIGTERM)
        output = self.finish_supervisor(process)
        self.assertEqual(process.returncode, 128 + signal.SIGTERM, output)
        status = self.status()
        self.assertEqual(status["exitCode"], 128 + signal.SIGTERM)
        self.assertEqual(status["stepLog"]["notRead"], "stopped with the step")

    def test_a_signal_while_the_diagnostics_wind_down_still_writes_their_status(self):
        # A capture's samples take 20 s, so it still runs when the test ends, and the step's end gives it the
        # captures' grace. A signal then cuts the grace short, the host tools stop, status.json is written
        # and the step ends as the signal asks.
        for signum in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(signal=signum):
                self.tearDown()
                self.setUp()
                self.env["FAKE_SAMPLE_SECONDS"] = "20"
                process = self.start_supervisor({"first": self.quiet_activity(APP_IDLE_WAIT, 3)}, stall_scale=0.05)
                deadline = time.monotonic() + 30
                while not self.step_log_calls() and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue(self.step_log_calls())
                time.sleep(1)
                process.send_signal(signum)
                signalled = time.monotonic()
                output = self.finish_supervisor(process)
                self.assertLess(time.monotonic() - signalled, 10, output)
                self.assertEqual(process.returncode, 128 + signum, output)
                status = self.status()
                self.assertEqual(status["exitCode"], 128 + signum)
                capture, = status["stacks"]["captures"]
                self.assertEqual(capture["rounds"][0]["sample"]["error"], "stopped with the step")
                self.assertEqual([name for name, pid in self.host_tools() if alive(pid)], [])

    def test_a_signal_while_the_end_is_recorded_still_ends_the_step(self):
        # The step's end reads the Mac's uptime before it checks for a signal, so a signal during that read
        # still ends the step as the signal asks.
        sysctl = self.root / "bin" / "sysctl"
        sysctl.write_text(FAKE_SLOW_SYSCTL)
        sysctl.chmod(0o755)
        calls = self.root / "sysctl.txt"
        self.env["FAKE_SYSCTL_CALLS"] = str(calls)
        reads = lambda: len(calls.read_text().splitlines()) if calls.exists() else 0
        process = self.start_supervisor({"first": {"exit": 0, "summary": PASSED_SUMMARY}})
        deadline = time.monotonic() + 30
        while reads() < 2 and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertEqual(reads(), 2)
        time.sleep(0.5)
        process.send_signal(signal.SIGINT)
        output = self.finish_supervisor(process)
        self.assertEqual(process.returncode, 128 + signal.SIGINT, output)
        status = self.status()
        self.assertEqual(status["exitCode"], 128 + signal.SIGINT)
        self.assertIsNotNone(status["vmUptimeAtEndSeconds"])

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
