#!/usr/bin/env python3
"""Run one CI UI-test step under a deadline and rerun only the simulator's and XCTest's own victims.

Usage: supervise-ipad-ui-test-part.py --simulator UUID --deadline-seconds 2760 \
    --diagnostics DIR -- xcodebuild test-without-building ... -resultBundlePath NAME.xcresult

At the deadline xcodebuild's process group receives SIGINT, then SIGTERM and
SIGKILL, so xcodebuild can still finish its result bundle inside the CI step
limit. DIR keeps every step's console, status.json, the host's `top` and
`vm_stat` samples, and the stacks sampled while an XCTest activity stalled;
once the outcome is final, status.json also gets what the simulator's log
says of the step: the app's pace, SpringBoard's minute ticks, the touches and
the corrections of XCTest's animation count.
When the first run fails, DIR also keeps the crash reports and
CoreSimulator.log lines written during it, and status.json the rerun
decision; a failed rerun adds its own under a rerun- prefix, and a failed
step keeps the log lines read at its end. None of that decides anything but
the rerun. Tests are rerun
once, into NAME-Rerun.xcresult, only when every failure is a test crashed by
SIGTERM or SIGKILL, XCTest timing out while it evaluated a UI query, XCTest
losing its connection to the app under a UI query, a failure of a test
during which the simulator cancelled a synthesized touch, or a single
confirmed late popover release with --rerun-late-popover-release. Neither the app nor
its test runner left a crash report, but the app's when XCTest's own in-app
code raised its exception under a failed UI query; and, for a crash, a
SimRenderServer crash report or CoreSimulator's rendering-service recovery
appeared during the run; for a query timeout or a lost connection, XCTest
never reported the app failing to go idle during that test; for a lost
connection, such a crash report names the process it lost; for a cancelled
touch, the simulator's own log shows it between that test's start and its
end. A separate iPadOS 18 recovery covers only an initial run of launch
timeouts confirmed by testmanagerd after the failed apps were terminated.
Before the rerun, the simulator must read Booted and `simctl bootstatus`
must report its boot finished; a simulator that xcodebuild left shut down is
booted the same way before its log is read, when a rerun could still follow.
The step passes when each rerun test passed. A test that a simulator crash
alone failed may skip itself instead, as a test for another device does in any
run, when the rerun's console names it as skipped.
Python 3.9+; macOS xcrun.
"""

import argparse
from collections import deque
import bisect
import concurrent.futures
from datetime import datetime, timezone
import json
import math
import os
from pathlib import Path
import re
import selectors
import shutil
import signal
import subprocess
import sys
import threading
import time


# The failure text XCTest records for the test that was running when the
# simulator rebooted underneath it.
CRASH_FAILURE = re.compile(r"Test crashed with signal (?:term|kill)\.?")
# The failure text XCTest records when one accessibility query outlasts its own
# timeout. On hosted runners such queries stall in episodes late in a job
# (October 2026) and fail whichever test is running. XCTest reports an app main
# thread it finds busy differently ("process main thread busy"), which is never
# rerun; a hang that only makes queries time out reads like a stall.
QUERY_TIMEOUT_FAILURE = re.compile(
    r"Failed to (?:get matching snapshots?|resolve query): Timed out while evaluating UI query\.?")
# A tap looks up its target both before and during event synthesis. Only
# the first lookup can qualify, and only with matching console evidence.
TAP_QUERY_TIMEOUT = re.compile(
    r'Failed to tap ("[A-Za-z0-9_.-]+" (?:Button|Switch)): Timed out while evaluating UI query\.?')
TEST_ERROR = re.compile(r"^.+\.swift:\d+: error: -\[(\w+)\.(\w+) (\w+)\] : (.+)$")
# The failure text XCTest records when the app goes away under a UI query. It
# names a rerun cause only beside the app's crash report for one fault of
# XCTest's own. XCTest's library inside the app, XCTAutomationSupport,
# evaluates a query on the app's main thread. When one evaluation outlasts 60
# seconds the library gives up and detaches the snapshot's data source, but the
# block on the main thread goes on, asks for one more attribute and asserts
# ("Illegal fault request ... snapshot has no data source", in
# -[XCElementSnapshot _fetchSimpleValueForKey:]). Nothing catches the
# exception, so the app aborts. Its crash report names no reason, but its last
# exception backtrace starts with that assertion, frame by frame (below),
# under the main run loop and with none of the app's code above. The test
# fails with this text, or with the query timeout above when XCTest's own
# timeout came first.
# In the hosted runs of November 13-30, 2026 this happened twice, on iPadOS
# 26.5 and iPadOS 18.6. In the second the app's main thread ran nothing but
# that search for 65 seconds, while the whole simulator ran at about 8% of its
# pace. Any other crash report of the app still forbids a rerun.
LOST_CONNECTION_FAILURE = re.compile(
    r"Failed to (?:get matching snapshots?|resolve query): "
    r"Lost connection to the application \(pid (\d+)\)\..*", re.DOTALL)
XCTEST_IN_APP = "XCTAutomationSupport"
# How that assertion starts the report's last exception backtrace: the throw,
# Foundation's assertion handler, and the fetch. The two hosted reports and
# one provoked on iOS 18.6 under Xcode 27.2 start alike. Nothing else may lie
# above XCTest's frames. Foundation and CoreFoundation can raise exceptions of
# their own under a query, for a key that a snapshot does not have, say, and
# such a report starts with their frames instead: it is not XCTest's.
THROW_FRAMES = (("CoreFoundation", "__exceptionPreprocess"), ("libobjc.A.dylib", "objc_exception_throw"))
# A report names the handler's frame by the function after the handler in
# Foundation, at offset 0: the throw is the handler's last instruction, so the
# address it would return to is the next function's first (iOS 18.6 and 26.5).
ASSERTION_HANDLER = "-[NSAssertionHandler handleFailureInMethod:object:file:lineNumber:description:]"
AFTER_ASSERTION_HANDLER = "_userInfoForFileAndLine"
# The compiler keeps the assertion in a part of the fetch that it numbers,
# ".cold.2" in each report. The fetch holds two more assertions of XCTest's
# own in other parts (Xcode 27.2), and the numbers are the compiler's to
# change, so any part of the fetch counts.
XCTEST_FETCH = re.compile(r"-\[XCElementSnapshot _fetchSimpleValueForKey:\](?:\.cold\.\d+)?")
# In both hosted cases the report was captured while its test still ran, 1.4
# and 3.8 s before the test ended. The search goes on in the app after the
# test runner gives it up, so it could end the app after its test did: a
# report this long after a test still belongs to it.
ABORT_WITHIN_SECONDS = 30
FAILED_TEST_CASE = re.compile(r"Test Case '-\[(\w+)\.(\w+) (\w+)\]' failed \((\d+(?:\.\d+)?) seconds\)")
STARTED_TEST_CASE = re.compile(r"Test Case '-\[(\w+)\.(\w+) (\w+)\]' started")
ENDED_TEST_CASE = re.compile(r"Test Case '-\[[^]]+\]' (?:passed|failed|skipped)")
# Each test's result and length. A rerun's skips are read with it, and so is
# the pace of every test.
TEST_CASE_RESULT = re.compile(
    r"Test Case '-\[(\w+)\.(\w+) (\w+)\]' (passed|failed|skipped) \((\d+(?:\.\d+)?) seconds\)")
# XCTest's line for a test that skipped itself, with the reason the test gave.
SKIPPED_TEST = re.compile(r"\] : Test skipped - (.+)")
WAIT_FOR_IDLE = re.compile(r"Wait for (\S+) to idle")
# XCTest's first line of a UI test, in the simulator's time zone, which is the host's.
START_TEST_AT = re.compile(r"Start Test at (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)")
# XCTest plays each tap, press or drag through a virtual touchscreen that
# testmanagerd attaches for that one event. On hosted runners backboardd now and
# then receives the first touch before it has registered the touchscreen: it
# logs "*** unknown digitizer", starts a second touch state for the same
# sender, drops the events after the touch-down ("didn't see a previous touch
# down or range-in event for pathIndex:2; skipping event"), and cancels the
# contact when the touchscreen detaches ("cancel -- digitizer did disappear",
# its state still listing the contact as touching). The app gets a touch that
# began and was cancelled, so a button dims and its action never runs, while
# XCTest still reports the event confirmed. Whatever the test then waits for
# never comes. In the hosted runs of November 14-28, 2026 this was 16 of the 40
# failed UI tests whose step logs were read, on iPadOS 18.6, iPadOS 26.5 and an
# iOS 26.5 iPhone, 0.16 to 0.19 s from the first line to the second. None of the
# query timeouts, service errors and other failures among them had it. Neither
# line alone is the fault: twice an unknown digitizer's touch was lifted and
# its test passed, and a system gesture that takes a touch over cancels it too
# ("canceling paths contacts ... -- Soft"), with the touchscreen still attached.
UNKNOWN_DIGITIZER = "*** unknown digitizer"
DIGITIZER_DISAPPEARED = "digitizer did disappear"
STILL_TOUCHING = "touching;"
SENDER_ID = re.compile(r"senderID: (0x[0-9A-Fa-f]+)")
# The log also keeps every other cancel when a touchscreen detaches, which
# ends each synthesized event, so the first line shows that the log reached
# back at least to the first touch after the query's start; each
# touchscreen's attach and its contact's presence lines, which cut
# the log into touches; and backboardd's drops of touch events (category
# Common), which only label a failure (DROPPED_EVENTS, below). None of them
# changes which touches count. All are Default or Error lines, which the
# simulator's log kept for the whole of each CI step read, so no --info.
TOUCH_LOG_PREDICATE = ('process == "backboardd" AND subsystem == "com.apple.BackBoard" '
                       'AND ((category == "TouchEvents" AND (eventMessage BEGINSWITH "digitizer attached" '
                       'OR eventMessage BEGINSWITH "contact " OR eventMessage CONTAINS "unknown digitizer" '
                       'OR eventMessage CONTAINS "digitizer did disappear")) '
                       'OR (category == "Common" AND eventMessage CONTAINS "Digitizer event dropped"))')
# A cancel that leaves a system gesture open names the app among its latent
# destinations; "()" names none.
LATENT_DESTINATIONS = "latentSystemGestureDestinations: ("
NO_LATENT_DESTINATION = "latentSystemGestureDestinations: ()"
# A synthesized touch runs from its touchscreen's attach to the first cancel
# that names its sender. "contact 2 presence: touching" when the contact goes
# down and "none" when it lifts name no touchscreen: they belong to the latest
# one attached. A touchscreen whose contact never goes down is XCTest typing:
# 29 of the 30 such touches in five steps' logs matched a Type event. After an
# unknown digitizer backboardd keeps two states for one sender and cancels
# both, in either order; the contact and any latent destination can be on
# either cancel, so a touch takes them from every cancel of its sender.
TOUCH_ATTACHED = re.compile(r"^digitizer attached \(sender ([0-9A-Fa-f]+)\)")
CONTACT_PRESENCE = re.compile(r"^contact \d+ presence: (touching|none)$")
CONTEXT_ID = re.compile(r"contextID: (0x[0-9A-Fa-f]+)")
# The touchscreen detaches when its gesture has played: a tap's goes after
# 0.2 s, a drag's or a long press's later.
DISAPPEARS_WITHIN_SECONDS = 30
TOUCH_LOG_LIMIT_SECONDS = 60
# Ends a no-rerun reason that names a failure the log could have explained.
UNREAD_TOUCH_LOG = "the simulator's log was not read for a cancelled touch: "
# XCTest's notes that a wait for the app to go idle gave up. In CI, the one
# query timeout that matched a hang (continuity, where another run of the same
# step failed with "process main thread busy") came right after such a note
# ended the app's last idle wait. None of ten stall timeouts did, although the
# note also appears in tests that recover, during stall episodes too. So only a
# note ending the app's latest idle wait counts. The composer phase's
# keyboard-animation stall prints the first note as well, so such a composer
# failure stays red.
APP_NOT_IDLE = ("App animations complete notification not received",
                "App event loop idle notification not received")
# About what xcodebuild spends around a part's tests: 36 s before the first and
# 64 s after the last until it reported the result, in CI run 40462251724's
# iPadOS 26 Messages part 2.
RERUN_OVERHEAD_SECONDS = 100
BOOT_LIMIT_SECONDS = 180
BOOT_POLL_SECONDS = 2
SIMULATOR_CRASH_PROCESS = "SimRenderServer"
TESTED_PROCESSES = ("Surround", "SurroundUITests-Runner")
TESTED_BUNDLES = ("com.honganhkhoa.Surround", "com.honganhkhoa.SurroundUITests.xctrunner")
CORE_SIMULATOR_RECOVERY = "com.apple.CoreSimulator.SimRenderingServices reported a critical error"
CONSOLE_MARKERS = {
    "runnerRestarts": "Restarting after unexpected exit, crash, or test timeout",
    "connectionInterruptions": "Connection interrupted",
    "executionTimeAllowanceFailures": "exceeded execution time allowance",
}
REPORT_DIRECTORIES = ("~/Library/Logs/DiagnosticReports", "/Library/Logs/DiagnosticReports")
CORE_SIMULATOR_LOG = "~/Library/Logs/CoreSimulator/CoreSimulator.log"
REPORT_NAME = re.compile(r"(.+?)-\d{4}-\d\d-\d\d-\d{6}(?:[-.]\d+)?\.ips")
DEADLINE_EXIT_CODE = 124
MAX_RERUN_TESTS = 3
# On iPadOS 18.6 the first eight launches of one step and the first four
# of two others timed out waiting for XCTest's process assertion. The
# simulator reported all the stale requests together after teardown.
MAX_LAUNCH_RERUN_TESTS = 8
LAUNCH_FAILURE = re.compile(
    r"Failed to get background assertion for target app with pid ([1-9]\d*): "
    r"Timed out while acquiring background assertion\.")
LAUNCH_LOG_PREDICATE = (
    'process == "testmanagerd" AND (eventMessage BEGINSWITH "Got request for process assertion for pid " '
    'OR eventMessage BEGINSWITH "Target app was terminated" '
    'OR eventMessage BEGINSWITH "Error acquiring assertion:" '
    'OR eventMessage BEGINSWITH "Got reply for process assertion request for pid ")')
LAUNCH_EVENTS = {
    "request": re.compile(r"Got request for process assertion for pid (\d+)\."),
    "terminated": re.compile(r"Target app was terminated; removing process assertion for target app with pid (\d+)\b"),
    "missing": re.compile(r"Error acquiring assertion: .*RBSAssertionErrorDomain Code=2 "
                          r'.*Specified target process (\d+) does not exist'),
    "reply": re.compile(r"Got reply for process assertion request for pid (\d+), success: (YES|NO)\b"),
}
REPORT_COPY_LIMIT = 32 * 1024 * 1024
REPORT_READ_LIMIT = 4 * 1024 * 1024
# CI's CoreSimulator.log grows about 0.6 MB a minute, almost all of it one
# repeated device-identity error. The whole appended range is searched. The
# excerpt drops that error and keeps every recovery line, the first 1 MB of
# other rendering-service and device-state lines, and the last 4 MB of the rest.
LOG_NOISE = "Failed to get a device identity"
LOG_KEEP = ("SimRenderingServices", "current state:")
LOG_EXCERPT_LIMIT = 4 * 1024 * 1024
LOG_KEEP_LIMIT = 1024 * 1024
SELECTOR_OPTIONS = ("-only-testing", "-skip-testing")


def utc_now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def annotate(level, title, message):
    """Print a GitHub Actions annotation; plain text elsewhere."""
    escaped = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print("::{} title={}::{}".format(level, title, escaped), flush=True)


def result_bundle_of(command):
    paths = [command[index + 1] for index, value in enumerate(command[:-1])
             if value == "-resultBundlePath"]
    if len(paths) != 1 or command[-1] == "-resultBundlePath":
        raise ValueError("The test command needs exactly one -resultBundlePath")
    if not paths[0].endswith(".xcresult"):
        raise ValueError("The result bundle path must end in .xcresult")
    return paths[0]


def rerun_bundle_of(bundle):
    return bundle[:-len(".xcresult")] + "-Rerun.xcresult"


def rerun_command(command, tests, bundle):
    """The same xcodebuild invocation, narrowed to `tests`, writing `bundle`."""
    rewritten = []
    skip_value = False
    for value in command:
        if skip_value:
            skip_value = False
        elif value == "-resultBundlePath" or value in SELECTOR_OPTIONS:
            skip_value = True
        elif not value.startswith(tuple(option + ":" for option in SELECTOR_OPTIONS)):
            rewritten.append(value)
    return (rewritten + ["-only-testing:" + test for test in tests]
            + ["-resultBundlePath", bundle])


def read_summary(bundle, timeout=20):
    completed = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    if completed.returncode:
        raise RuntimeError("xcresulttool exited {}: {}".format(
            completed.returncode, completed.stderr.decode("utf-8", "replace").strip()[:500]))
    return json.loads(completed.stdout)


def skip_reasons(console):
    """The reasons given by the tests that skipped themselves, as XCTest printed them."""
    printed = Path(console).read_text(encoding="utf-8", errors="replace")
    return "; ".join(dict.fromkeys(reason.strip().rstrip(".") for reason in SKIPPED_TEST.findall(printed)))


def summarize_failures(summary):
    return [{"test": failure.get("testIdentifierString"), "target": failure.get("targetName"),
             "failure": (failure.get("failureText") or "")[:500]}
            for failure in summary.get("testFailures") or []]


def selector_of(failure):
    """The failure's test as xcodebuild selects it, or None when the summary does not name it."""
    target = failure.get("targetName")
    identifier = failure.get("testIdentifierString")
    if not target or not identifier:
        return None
    return target + "/" + re.sub(r"\(\)$", "", identifier)


def tap_query_timeouts(lines):
    """Map a test to its tap timeout only when it failed finding the target before the touch."""
    matches = {}
    activities = deque(maxlen=5)
    current = evidence = None
    for line in lines:
        started = STARTED_TEST_CASE.search(line)
        if started:
            current = "/".join(started.group(1, 2, 3))
            matches.pop(current, None)
            activities.clear()
            evidence = None
        elif current and ENDED_TEST_CASE.search(line):
            failed = FAILED_TEST_CASE.search(line)
            if evidence and failed and "/".join(failed.group(1, 2, 3)) == current:
                matches[current] = evidence
            current = None
        elif current and ": error:" in line:
            error = TEST_ERROR.fullmatch(line.rstrip())
            if evidence is None and error and "/".join(error.group(1, 2, 3)) == current:
                timeout = TAP_QUERY_TIMEOUT.fullmatch(error[4])
                if timeout:
                    target = timeout[1]
                    find = "Find the " + target
                    if list(activities) == ["Tap " + target, APP_IDLE_WAIT, find,
                                            find + " (retry 1)", find + " (retry 2)"]:
                        evidence = error[4]
                        continue
            # Another error in this test makes the sequence ambiguous.
            evidence = False
        elif current:
            activity = ACTIVITY.match(line)
            if activity:
                activities.append(activity[1])
    return matches


def cause_of(failure, tap_timeouts=None):
    """A tap timeout needs the same failure in the result bundle and the console."""
    text = (failure.get("failureText") or "").strip()
    if CRASH_FAILURE.fullmatch(text):
        return "crash"
    if QUERY_TIMEOUT_FAILURE.fullmatch(text) or (tap_timeouts and tap_timeouts.get(selector_of(failure)) == text):
        return "queryTimeout"
    if LOST_CONNECTION_FAILURE.fullmatch(text):
        return "lostConnection"
    return None


def lost_connection_pids(summary):
    """{selector: {pid}} for the failures that lost their connection to the app under a UI query."""
    lost = {}
    for failure in summary.get("testFailures") or []:
        match = LOST_CONNECTION_FAILURE.fullmatch((failure.get("failureText") or "").strip())
        if match and selector_of(failure):
            lost.setdefault(selector_of(failure), set()).add(int(match.group(1)))
    return lost


def has_launch_failure(summary):
    return any((f.get("failureText") or "").startswith("Failed to get background assertion for target app")
               for f in summary.get("testFailures") or [])


def launch_pids(summary):
    """One positive PID per failed selector. The result bundle can list them out of launch order."""
    failures = summary.get("testFailures") or []
    if (summary.get("result") != "Failed" or not summary.get("passedTests")
            or not 1 <= len(failures) <= MAX_LAUNCH_RERUN_TESTS or summary.get("failedTests") != len(failures)):
        return None
    pids = {}
    for failure in failures:
        name = selector_of(failure)
        match = LAUNCH_FAILURE.fullmatch(failure.get("failureText") or "")
        if (not name or failure.get("targetName") != "SurroundUITests" or not match
                or name in pids or match[1] in pids.values()):
            return None
        pids[name] = match[1]
    return pids


def recovery_pid(lines, pids):
    """Verify the first actual launches, skipping tests that never open the app.

    Each failed launch ends at the assertion, before automation setup.
    XCTest prints the next successful launch's PID when it tears down.
    """
    launch = "Launch " + TESTED_BUNDLES[0]
    terminate = "Terminate " + TESTED_BUNDLES[0] + ":"
    pending = set(pids)
    current = None
    activities = []
    recovery = None
    completed = False
    for line in lines:
        if recovery:
            if ": error:" in line:
                return None
            if line.startswith("Test Suite 'Selected tests' failed at "):
                completed = True
            if completed and line.strip() == "** TEST EXECUTE FAILED **":
                return recovery
            continue
        started = STARTED_TEST_CASE.search(line)
        if started:
            if current:
                return None
            current = "/".join(started.group(1, 2, 3))
            activities = []
        elif ": error:" in line:
            error = TEST_ERROR.fullmatch(line.rstrip())
            if not error or current not in pending or "/".join(error.group(1, 2, 3)) != current:
                return None
            match = LAUNCH_FAILURE.fullmatch(error[4])
            if not match or match[1] != pids[current]:
                return None
            activities.append("timeout")
        elif ENDED_TEST_CASE.search(line):
            ended = TEST_CASE_RESULT.search(line)
            if not ended or "/".join(ended.group(1, 2, 3)) != current:
                return None
            if current in pending:
                if ended[4] != "failed" or activities != [launch, "timeout", "Tear Down", terminate + pids[current]]:
                    return None
                pending.remove(current)
            elif activities:
                if (pending or current in pids or ended[4] != "passed" or len(activities) != 4
                        or activities[:3] != [launch, "Setting up automation session", "Tear Down"]):
                    return None
                pid = activities[3].removeprefix(terminate)
                if not re.fullmatch(r"[1-9]\d*", pid) or pid in pids.values():
                    return None
                recovery = pid
            current = None
        else:
            activity = ACTIVITY.match(line)
            if activity and activity[1] == launch:
                if not current or activities:
                    return None
                activities.append(launch)
            elif activity and activities and (current in pending or activity[1].startswith(terminate)
                                             or activity[1] in ("Setting up automation session", "Tear Down")):
                activities.append(activity[1])
    return None


def launch_recovered(lines, pids, recovery):
    """Require delayed target-missing errors from the same daemon, then a successful Surround assertion."""
    events = {pid: [] for pid in (*pids.values(), recovery)}
    daemon = None
    count = 0
    finished = False
    for line in lines:
        if finished:
            return False
        if not line.startswith("{"):
            continue  # log's filter notice or simctl's getpwuid_r note
        entry = json.loads(line)
        if "finished" in entry:
            if entry != {"count": count, "finished": 1}:
                return False
            finished = True
            continue
        count += 1
        message = entry["eventMessage"]
        for kind, pattern in LAUNCH_EVENTS.items():
            match = pattern.match(message)
            if not match or match[1] not in events:
                continue
            process = entry.get("processID")
            if (not process or (daemon and daemon != process)
                    or not entry.get("processImagePath", "").endswith("/testmanagerd")
                    or (kind == "reply" and match[2] != "YES")):
                return False
            daemon = process
            events[match[1]].append((kind, log_timestamp(entry["timestamp"])))
    if not finished:
        return False
    latest_exit = latest_error = 0
    for pid in pids.values():
        records = events[pid]
        if [kind for kind, _ in records] != ["request", "terminated", "missing"]:
            return False
        start, gone, error = (when for _, when in records)
        if gone - start < 10 or error <= gone:
            return False
        latest_exit = max(latest_exit, gone)
        latest_error = max(latest_error, error)
    # The next request can already be waiting when the backlog clears.
    records = events[recovery]
    return ([kind for kind, _ in records] in (["request", "reply"], ["request", "reply", "terminated"])
            and latest_exit <= records[0][1] <= records[1][1] and records[1][1] >= latest_error)


def tests_needing_touch_evidence(summary, tap_timeouts=None):
    """The failed tests whose failure text alone does not identify a cause."""
    return sorted({selector_of(failure) for failure in summary.get("testFailures") or []
                   if selector_of(failure) and cause_of(failure, tap_timeouts) is None})


def rerun_candidates(summary, cancelled=(), unread=None, tap_timeouts=None, dismissals=None):
    """Return ({selector: causes}, None) when every failure is a signal crash,
    a UI query timeout, a connection to the app lost under a UI query, or in
    one of the `cancelled` tests, during which the simulator cancelled a
    touch. A late release can explain only a single matching assertion.
    Otherwise return (None, reason). `unread` says why the simulator's
    log was not read: a failure whose text names no cause then ends the reason
    with it, since the log could not say whether a touch was cancelled.
    Launch assertion timeouts qualify separately, only as a group. The
    decision also requires the console and testmanagerd evidence."""
    failures = summary.get("testFailures") or []
    if has_launch_failure(summary):
        pids = launch_pids(summary)
        if not pids:
            return None, "expected only distinct launch assertion timeouts for up to eight tests"
        return {test: {"launchAssertion"} for test in pids}, None
    if not failures:
        return None, "the result bundle records no test failure"
    if dismissals:
        test = sole_dismissal(summary)
        if test and dismissals.get(test, {}).get("lateRelease"):
            return {test: {"lateRelease"}}, None
    tests = {}
    for failure in failures:
        selector = selector_of(failure)
        identifier = failure.get("testIdentifierString")
        text = (failure.get("failureText") or "").strip()
        if not selector:
            return None, "a failure has no test identifier"
        cause = cause_of(failure, tap_timeouts)
        if cause is None:
            if selector not in cancelled:
                reason = "{} failed with: {}".format(identifier, text[:200])
                return None, reason + "; " + unread if unread else reason
            cause = "cancelledTouch"
        tests.setdefault(selector, set()).add(cause)
    if summary.get("failedTests") != len(tests):
        return None, "{} failed tests but {} can be rerun".format(summary.get("failedTests"), len(tests))
    if len(tests) > MAX_RERUN_TESTS:
        return None, "{} tests failed, more than the {} a rerun takes".format(len(tests), MAX_RERUN_TESTS)
    return tests, None


def rerun_seconds(tests, durations, min_rerun):
    """The time a rerun of `tests` ({selector: causes}) needs before the deadline.

    A rerun after a query timeout, a lost connection or a touch fault needs
    xcodebuild's overhead plus the time each test ran in the first attempt,
    until it failed. A long journey that failed early can take longer to pass;
    the deadline then stops the rerun, and the step fails as it would have
    without one. A crash rerun follows a reboot, and a crashed test's duration
    is cut short, so a rerun with a crash or an unknown duration needs at least
    `min_rerun`.
    """
    # Failing at launch measures none of the test body. The same four
    # tests took 351 s in a passing run. Reserve 100 s per test on average.
    if any("launchAssertion" in causes for causes in tests.values()):
        return max(min_rerun, RERUN_OVERHEAD_SECONDS + 100 * len(tests))
    timed_out = [test for test, causes in tests.items() if "crash" not in causes]
    needed = RERUN_OVERHEAD_SECONDS + sum(durations.get(test, 0) for test in timed_out) if timed_out else 0
    if len(timed_out) < len(tests) or any(test not in durations for test in timed_out):
        needed = max(needed, min_rerun)
    return needed


def report_snapshot(directories):
    found = {}
    for directory in directories:
        try:
            entries = list(os.scandir(directory))
        except OSError:
            continue
        for entry in entries:
            try:
                if entry.name.endswith(".ips") and entry.is_file():
                    found[entry.path] = entry.stat().st_mtime
            except OSError:
                pass  # Renamed or pruned while the directory was read.
    return found


def new_reports(directories, before, started_at):
    return sorted(path for path, modified in report_snapshot(directories).items()
                  if before.get(path) != modified and modified >= started_at - 1)


def raised_by_xctest(body):
    """Whether XCTest's own in-app code raised the exception that ended the process.

    True only for an abort after an uncaught exception whose backtrace starts
    with the one assertion of XCTest's that is known to end the app: the
    throw, Foundation's assertion handler, and XCTAutomationSupport's fetch of
    a snapshot's attribute, with no frame of the process's own bundle above
    XCTAutomationSupport's last one. An exception from the app's code that
    XCTest called, one that a system framework raised under XCTest's call,
    Foundation and CoreFoundation among them, and any other exception of
    XCTest's are not read as that fault.
    """
    try:
        exception = body.get("exception") or {}
        if exception.get("type") != "EXC_CRASH" or exception.get("signal") != "SIGABRT":
            return False
        images = body["usedImages"]
        frames = body["lastExceptionBacktrace"]
        indexes = [frame["imageIndex"] for frame in frames]
        if not indexes or not all(isinstance(index, int) and 0 <= index < len(images) for index in indexes):
            return False
        names = [images[index].get("name") for index in indexes]
        paths = [images[index].get("path") or "" for index in indexes]
        symbols = [frame.get("symbol") for frame in frames]
        offsets = [frame.get("symbolLocation") for frame in frames]
        bundle = os.path.dirname(body["procPath"]) + "/"
    except (AttributeError, KeyError, TypeError):
        return False
    if len(names) < 4 or tuple(zip(names[:2], symbols[:2])) != THROW_FRAMES:
        return False
    by_handler = names[2] == "Foundation" and (
        symbols[2] == ASSERTION_HANDLER or (symbols[2] == AFTER_ASSERTION_HANDLER and offsets[2] == 0))
    in_fetch = names[3] == XCTEST_IN_APP and isinstance(symbols[3], str) and XCTEST_FETCH.fullmatch(symbols[3])
    if not (by_handler and in_fetch):
        return False
    last = max(index for index, name in enumerate(names) if name == XCTEST_IN_APP)
    return len(bundle) > 1 and not any(path.startswith(bundle) for path in paths[:last])


def report_seconds(text):
    """Epoch seconds of a crash report's capture time, such as "2026-11-30 18:08:30.4542 +0000", or None."""
    try:
        return datetime.strptime(text, "%Y-%m-%d %H:%M:%S.%f %z").timestamp()
    except (TypeError, ValueError):
        return None


def describe_report(path):
    """Process, bundle and crash reason of an .ips report, with its pid, when it
    was captured and whether XCTest's own code raised its exception; never raises."""
    described = {"path": path, "process": None, "bundleID": None, "exception": None, "reason": None,
                 "pid": None, "capturedAt": None, "raisedByXCTest": False}
    try:
        with open(path, "rb") as stream:
            header = json.loads(stream.readline(65536))
            described["process"] = header.get("app_name") or header.get("name")
            described["bundleID"] = header.get("bundleID")
            body = json.loads(stream.read(REPORT_READ_LIMIT))
        exception = body.get("exception") or {}
        described["exception"] = " ".join(filter(None, (exception.get("type"), exception.get("signal")))) or None
        reasons = [text for values in (body.get("asi") or {}).values() for text in values]
        described["reason"] = "; ".join(reasons[:2])[:300] or None
        described["pid"] = body["pid"] if isinstance(body.get("pid"), int) else None
        described["capturedAt"] = body["captureTime"] if isinstance(body.get("captureTime"), str) else None
        described["raisedByXCTest"] = raised_by_xctest(body)
    except (OSError, ValueError, AttributeError, TypeError):
        pass
    if not described["process"]:
        match = REPORT_NAME.fullmatch(Path(path).name)
        described["process"] = match.group(1) if match else Path(path).name
    return described


def is_tested_process(report):
    return report["process"] in TESTED_PROCESSES or report["bundleID"] in TESTED_BUNDLES


def xctest_ended_app(report):
    """Whether the report is the app's and XCTest's own code raised its exception."""
    return bool(report.get("raisedByXCTest")) and (
        report["process"] == TESTED_PROCESSES[0] or report["bundleID"] == TESTED_BUNDLES[0])


def crash_report_reason(tests, summary, reports, attempt):
    """Why the crash reports of the app and its test runner forbid a rerun of `tests`, or None.

    Any such report forbids it, but the app's when XCTest's own code raised
    its exception under a failed UI query: the report's pid is the one a
    failure lost its connection to, or the report was captured while a test
    that failed on a UI query ran, or within ABORT_WITHIN_SECONDS of its end.
    A failure that lost its connection needs such a report for its pid.
    """
    tested = [report for report in reports if is_tested_process(report)]
    others = sorted({report["process"] for report in tested if not xctest_ended_app(report)})
    if others:
        return "a crash report names the tested process " + ", ".join(others)
    lost = lost_connection_pids(summary)
    ended = {report.get("pid") for report in tested}
    for test in sorted(lost):
        missing = sorted(lost[test] - ended)
        if missing:
            return ("{} lost its connection to the application (pid {}), and no crash report shows "
                    "XCTest's own code ending that process".format(test, missing[0]))
    starts, seconds = attempt.get("failedTestStarts") or {}, attempt.get("failedTestSeconds") or {}
    on_a_query = [test for test, causes in tests.items()
                  if causes & {"queryTimeout", "lostConnection"} and test in starts and test in seconds]
    explained = set().union(*lost.values()) if lost else set()
    for report in tested:
        captured = report_seconds(report.get("capturedAt"))
        if report.get("pid") not in explained and not (captured is not None and any(
                starts[test] - 1 <= captured <= starts[test] + seconds[test] + ABORT_WITHIN_SECONDS
                for test in on_a_query)):
            return ("a crash report names the tested process {}: XCTest's own code ended it, but not "
                    "during a test that failed on a UI query".format(report["process"]))
    return None


def log_position(path):
    try:
        status = os.stat(path)
        return status.st_ino, status.st_size
    except OSError:
        return None


def scan_core_simulator_log(path, start):
    """Search everything appended to the log since `start`, line by line.

    Returns (recovered, excerpt in log order, counts). After a rotation the new
    file is read from its start.
    """
    counts = {"noiseLinesOmitted": 0, "linesOverLimit": 0}
    now = log_position(path)
    if now is None:
        return False, "", counts
    offset = start[1] if start is not None and start[0] == now[0] and start[1] <= now[1] else 0
    recovered = False
    kept, kept_bytes = [], 0
    recent, recent_bytes = deque(), 0
    with open(path, "rb") as stream:
        stream.seek(offset)
        for number, raw in enumerate(stream):
            line = raw.decode("utf-8", errors="replace")
            if CORE_SIMULATOR_RECOVERY in line:
                recovered = True
                kept.append((number, line))
            elif any(marker in line for marker in LOG_KEEP):
                if kept_bytes + len(raw) <= LOG_KEEP_LIMIT:
                    kept.append((number, line))
                    kept_bytes += len(raw)
                else:
                    counts["linesOverLimit"] += 1
            elif LOG_NOISE in line:
                counts["noiseLinesOmitted"] += 1
            else:
                recent.append((number, line, len(raw)))
                recent_bytes += len(raw)
                while recent_bytes > LOG_EXCERPT_LIMIT:
                    recent_bytes -= recent.popleft()[2]
                    counts["linesOverLimit"] += 1
    lines = sorted(kept + [(number, line) for number, line, _ in recent])
    return recovered, "".join(line for _, line in lines), counts


def local_seconds(text):
    """Epoch seconds of a time XCTest printed in this host's time zone, or None."""
    try:
        return datetime.strptime(text, "%Y-%m-%d %H:%M:%S.%f").timestamp()
    except ValueError:
        return None


def cancelled_touches(lines):
    """Epoch seconds of each touch the simulator cancelled, from `log show --style ndjson` lines.

    A touch counts when backboardd called its touchscreen an unknown digitizer
    and that same touchscreen then disappeared with a contact still touching.
    The time is the first line's, when the touch went down.
    """
    unknown, cancelled = {}, []
    for line in lines:
        try:
            entry = json.loads(line)
            message = entry["eventMessage"]
            sender = SENDER_ID.search(message)
            when = datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp()
        except (ValueError, KeyError, TypeError):
            continue  # log's own notes, its closing count, or an entry without these fields
        if sender is None:
            continue
        sender = sender.group(1).lower()
        if message.startswith(UNKNOWN_DIGITIZER):
            unknown[sender] = when
        elif DIGITIZER_DISAPPEARED in message and STILL_TOUCHING in message:
            down = unknown.pop(sender, None)
            if down is not None and 0 <= when - down <= DISAPPEARS_WITHIN_SECONDS:
                cancelled.append(down)
    return cancelled


def tests_with_cancelled_touch(touches, starts, seconds):
    """{selector: [epoch seconds]} for the failed tests during which a touch was cancelled.

    `starts` and `seconds` are each failed test's start and how long it ran.
    """
    found = {}
    for test, start in starts.items():
        if test in seconds:
            inside = [when for when in touches if start - 1 <= when <= start + seconds[test] + 1]
            if inside:
                found[test] = inside
    return found


def touch_log_entries(lines):
    """(epoch seconds, message) of each entry in `log show --style ndjson` lines, in order."""
    entries = []
    for line in lines:
        try:
            entry = json.loads(line)
            entries.append((datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z").timestamp(),
                            entry["eventMessage"]))
        except (ValueError, KeyError, TypeError):
            continue  # log's own notes, its closing count, or an entry without these fields
    return entries


def touch_sessions(entries):
    """Each synthesized touch in `touch_log_entries`, in order: when its
    touchscreen attached, its contact went down and lifted, and it was
    cancelled; the drops that came meanwhile; the contexts its cancels kept
    as latent destinations; and whether one of them still listed a contact
    touching.

    A drop names no touchscreen, so it belongs to the latest touch not yet
    cancelled, as all 49 of each popover failure's drops did (from 1.57 s
    after the drag-off's touch-down to its lift). A touch ends at the first
    cancel of its sender, and a second one, which follows an unknown
    digitizer, adds its latent destinations and a contact still touching: in
    7 of 14 cancelled-touch faults in 25 CI steps' logs, the cancel without
    the contact came first.
    """
    sessions, attached, latest = [], {}, None
    for when, message in entries:
        match = TOUCH_ATTACHED.match(message)
        if match:
            latest = {"sender": "0x" + match.group(1).lower(), "attached": when, "down": None, "lifted": None,
                      "cancelled": None, "drops": [], "latentContexts": [], "stillTouching": False}
            attached[latest["sender"]] = latest
            sessions.append(latest)
            continue
        live = latest if latest is not None and latest["cancelled"] is None else None
        presence = CONTACT_PRESENCE.match(message)
        if presence:
            if live is not None and presence.group(1) == "touching":
                live["down"] = live["down"] or when
            elif live is not None:
                live["lifted"] = when
        elif DROPPED_EVENTS in message:
            if live is not None:
                live["drops"].append(when)
        elif DIGITIZER_DISAPPEARED in message:
            sender = SENDER_ID.search(message)
            session = attached.get(sender.group(1).lower()) if sender else None
            if session is not None:
                kept = message.split(LATENT_DESTINATIONS, 1)[1] if LATENT_DESTINATIONS in message else ""
                session.update(cancelled=when if session["cancelled"] is None else session["cancelled"],
                               latentContexts=sorted(set(session["latentContexts"]) | set(CONTEXT_ID.findall(kept))),
                               stillTouching=session["stillTouching"] or STILL_TOUCHING in message)
    return sessions


def session_record(session):
    """status.json's record of one touch from `touch_sessions`."""
    stamp = lambda when: None if when is None else utc_stamp(when)
    drops = session["drops"]
    return {"sender": session["sender"], "attachedAtUTC": stamp(session["attached"]),
            "downAtUTC": stamp(session["down"]), "liftedAtUTC": stamp(session["lifted"]),
            "cancelledAtUTC": stamp(session["cancelled"]), "droppedEvents": len(drops),
            "firstDropAtUTC": stamp(drops[0] if drops else None),
            "lastDropAtUTC": stamp(drops[-1] if drops else None),
            "latentContexts": session["latentContexts"], "stillTouching": session["stillTouching"]}


def dropped_touch_events(entries, starts, seconds):
    """{selector: record} for the failed tests during which backboardd dropped
    touch events or a cancel kept a latent system-gesture destination, with
    each touch that did either.

    The popover's fault is both in one touch: in the failures of December 4
    and 5, 2026, the drag-off's 49 drops and its cancel, which kept the app as
    a latent destination. Drops came in no other touch of those artifacts. A
    latent cancel alone is no fault: such cancels also ended passing touches
    that SpringBoard handled late, every preflight's held touch, and the touch
    after each drag-off.
    """
    drops = [when for when, message in entries if DROPPED_EVENTS in message]
    latent = [when for when, message in entries
              if DIGITIZER_DISAPPEARED in message and LATENT_DESTINATIONS in message
              and NO_LATENT_DESTINATION not in message]
    sessions = touch_sessions(entries)
    found = {}
    for test, start in starts.items():
        if test not in seconds:
            continue
        end = start + seconds[test]
        inside = lambda times: [when for when in times if start - 1 <= when <= end + 1]
        dropped, kept = inside(drops), inside(latent)
        if dropped or kept:
            touches = [session for session in sessions if start - 1 <= session["attached"] <= end + 1
                       and (session["drops"] or session["latentContexts"])]
            found[test] = {"droppedEvents": len(dropped), "latentCancels": len(kept),
                           "firstDropAtUTC": utc_stamp(dropped[0]) if dropped else None,
                           "popoverFault": any(session["drops"] and session["latentContexts"]
                                               for session in touches),
                           "touches": [session_record(session) for session in touches]}
    return found


def read_cancelled_touches(simulator, since, output, limit=TOUCH_LOG_LIMIT_SECONDS):
    """Ask the simulator's own log for the touches it cancelled since `since`; never raises.

    Returns (their epoch seconds, a record for status.json); `output` keeps the
    lines the log gave. A log that cannot be read gives no touch, so no rerun.
    """
    record = bounded_tool(["xcrun", "simctl", "spawn", simulator, "log", "show",
                           "--start", "@{}".format(int(since)), "--style", "ndjson",
                           "--predicate", TOUCH_LOG_PREDICATE], output, limit)
    touches, record["entries"] = [], []
    if record.get("exitCode") == 0:
        try:
            with open(output, errors="replace") as stream:
                lines = stream.readlines()
            touches = cancelled_touches(lines)
            record["entries"] = touch_log_entries(lines)
        except OSError as error:
            record["error"] = str(error)
    return touches, record


def touch_log_failure(record, limit):
    """Why `read_cancelled_touches` got no answer from the log, or None when it did."""
    if "error" in record:
        if "timed out" in record["error"]:
            return "it did not answer within {:.0f} s".format(limit)
        return record["error"][:200]
    if record.get("exitCode") != 0:
        return "simctl spawn exited {}".format(record.get("exitCode"))
    return None


def vm_uptime_seconds():
    try:
        boot = subprocess.run(["sysctl", "-n", "kern.boottime"], stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=5).stdout.decode()
        return round(time.time() - int(re.search(r"sec = (\d+)", boot).group(1)))
    except (OSError, subprocess.SubprocessError, AttributeError, ValueError):
        return None


def rerun_decision(attempt, summary, summary_error, reports, recovered, remaining, min_rerun, cancelled=(),
                   unread=None, dismissals=None):
    """Return (tests, None) to rerun, or (None, reason).

    An assertion needs a cancelled touch during that test or a late release
    on the exact outside tap. `unread` says why the cancellation log was not read.
    """
    if attempt["externalSignal"]:
        return None, "the step was interrupted"
    if attempt["stoppedAtDeadline"]:
        return None, "the step reached its deadline"
    if summary is None:
        return None, "the result bundle could not be read: " + (summary_error or "unknown error")
    tests, reason = rerun_candidates(summary, cancelled, unread, attempt.get("tapQueryTimeouts"), dismissals)
    if reason:
        return None, reason
    if attempt["consoleMarkers"].get("executionTimeAllowanceFailures"):
        return None, "a test exceeded its execution time allowance"
    reason = crash_report_reason(tests, summary, reports, attempt)
    if reason:
        return None, reason
    if any("launchAssertion" in causes for causes in tests.values()):
        evidence = attempt.get("launchAssertions") or {}
        if not evidence.get("confirmed") or evidence.get("pids") != launch_pids(summary):
            return None, evidence.get("reason") or "no confirmed launch assertion recovery"
    if (any("crash" in causes for causes in tests.values()) and not recovered
            and not any(report["process"] == SIMULATOR_CRASH_PROCESS for report in reports)):
        return None, "no SimRenderServer crash report or rendering-service recovery appeared"
    not_idle = attempt.get("appNotIdle") or {}
    for test in sorted(tests.keys() & not_idle.keys()):
        for cause, label in (("queryTimeout", "query timeout"), ("lostConnection", "lost connection"),
                             ("lateRelease", "popover dismissal failure")):
            if cause in tests[test]:
                return None, "the app did not go idle before {} failed (\"{}\"), so its {} may be a hang".format(
                    test, not_idle[test], label)
    needed = rerun_seconds(tests, attempt.get("failedTestSeconds") or {}, min_rerun)
    if remaining < needed:
        return None, "only {:.0f} s remain before the deadline, and the rerun needs {:.0f} s".format(
            max(0, remaining), needed)
    return sorted(tests), None


# The diagnostic watches run beside passing steps too, so that a failure's
# numbers can be read against a baseline. Only the separate dismissal log
# read below can supply evidence for a late release rerun.
#
# The host: `top` and `vm_stat` every HOST_SAMPLE_SECONDS for the whole step.
# vm_stat prints its header again every 21 rows, and the row after each header
# counts since boot, not over its interval. In the first hosted run of these
# diagnostics (December 6, 2026) totals that counted those rows as intervals
# were too high in every step, most ten times or more and one 1,358 times, and
# 18 swap-out totals were not 0 where nothing had happened. Leaving such a row
# out loses the interval that ends at it, one in 21: 4% of all counts (1.9 to
# 5.8% by counter, up to 24% of one total), and in 12 of the run's 228 totals
# the largest interval; parse_vm_stat recovers it. top gave some short-lived
# processes rows of more processor time than the host has, such as
# xpcproxy_sim at 770 million percent; a row over 100% for each of the host's
# logical processors is left out and counted.
HOST_SAMPLE_SECONDS = 5
HOST_TOP_PROCESSES = 12
VM_STAT_COUNTERS = ("pageins", "pageout", "swapins", "swapouts", "comprs", "dcomprs")
# XCTest prints each activity as it starts, so a console that stays quiet
# after one means the activity is still running. The main-thread hang of
# December 5, 2026 (Zen's continuity test) was a wait for the app to go idle
# that nothing explained. In the preflight's failures that day and on
# December 1, backboardd held a tap's first touch for 11.4 to 15.5 s, while
# XCTest confirmed the event itself at 5 s and moved on. So the app is sampled
# when its idle wait stays quiet for 20 s, and backboardd, SpringBoard and
# testmanagerd when a synthesized event does for 4 s. xcodebuild's own notes
# do not end an activity.
ACTIVITY = re.compile(r"^\s*t\s*=\s*[0-9.]+s\s+(.+?)\s*$")
APP_IDLE_WAIT = "Wait for {} to idle".format(TESTED_BUNDLES[0])
SYNTHESIZE_EVENT = "Synthesize event"
PLAYER_SEARCH_FIELD = '"messages.playerSearchField"'
KEYBOARD_SNAPSHOT = "com.honganhkhoa.Surround.debug.keyboard.snapshot"
KEYBOARD_NOTICE_SECONDS = 15
# In the iPad journey a later poll or Find can stall after a fast first
# check. Keep the current checkpoint for every query until the phase ends.
OWN_GAME_TEST = "SurroundUITests/SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive"
OWN_GAME_CHECKPOINT = re.compile(
    r"^\[OwnGameFreezeRegression\] cycle=(?P<cycle>\d+/\d+) phase=(?P<phase>\S+) "
    r"orientation=(?P<orientation>\d+) state=(?P<state>\w+)\b")
QUERY_RETRY = re.compile(r" \(retry \d+\)$")
ORIENTATION_START = "Setting device orientation to "
ORIENTATION_NOTES = ("Device orientation changed to ", "Interface orientation changed to ")
INTERRUPTION_CHECK = "Check for interrupting elements affecting "
QUIET_SECONDS = {"appIdleWait": 20, "touchConfirmation": 4, "ownGameQuery": 10, "springBoardFocus": 30}
APP_STALLS = ("appIdleWait", "ownGameQuery")
# In the popover's failures (December 4 and 5, 2026) SpringBoard went silent
# for 2.5 to 3.7 s at a drag's first move, its event queue overflowed, and
# backboardd dropped 49 touch events. No confirmation was late, so the quiet
# triggers miss it; the stall had 1.9 to 3.2 s left after the first drop. In
# that whole step backboardd's category Common held nothing but the 49 drops,
# so a live stream of it stays quiet until they come. Each stream ends by
# itself after a minute and the next one starts, so none outlives the step
# by more than that: a stream in the simulator can outlive the host `simctl`
# that started it. The watch is blind between streams, for at least 43 of 404
# s and 148 of 989 s in the first hosted run's two watched steps, so each
# stream's times are kept. The watch stops before the step's log is read.
# Only the steps that ask for it run one.
DROPPED_EVENTS = "Digitizer event dropped"
DROP_WATCH_PREDICATE = 'process == "backboardd" AND subsystem == "com.apple.BackBoard" AND category == "Common"'
DROP_WATCH_STREAM_SECONDS = 60
# Drops this close together are one burst, and ask for one capture.
DROP_BURST_SECONDS = 10
DROP_WATCH_FAILURE_LIMIT = 5
STACK_CAPTURE_LIMITS = {"appIdleWait": 3, "touchConfirmation": 6, "droppedEvents": 3, "ownGameQuery": 3,
                        "keyboardIdleWait": 1, "springBoardFocus": 2}
# In run 429 three earlier queries could have used the whole budget before
# Game Detail stalled. Leave room for either it or the second game's button.
PRIORITY_QUERY_IDS = ('"game.detail.26268398"', '"game.activeGames.entry.26268399"')
OTHER_QUERY_LIMIT = 2
# A quiet synthesized event samples testmanagerd too, which hands XCTest's
# events on to backboardd: in the preflight's failure of PR run 47371086726
# (December 5, 2026) it logged the event 7.3 s after XCTest began it.
CAPTURE_ROLES = {"appIdleWait": ("app",), "touchConfirmation": ("backboardd", "SpringBoard", "testmanagerd"),
                 "droppedEvents": ("SpringBoard", "app"), "ownGameQuery": ("app",),
                 "springBoardFocus": ("SpringBoard",)}
# Each round samples for SAMPLE_SECONDS, and the rounds start
# SAMPLE_PERIOD_SECONDS apart, each on its own time: a round never waits for
# the one before it to read its symbols. They count from the first, which
# starts once the simulator's job list is read (it may take
# LAUNCHCTL_LIMIT_SECONDS), so a slow list delays them all and never starts
# them together. A quiet synthesized event is so sampled at 4, 9 and 14 s,
# plus the list's time, whether or not XCTest has moved on: it confirms
# an event itself after 5 s, while backboardd held the preflight's touches
# 11.4 to 15.5 s and SpringBoard stayed busy up to 48 s. In one of them a
# sample at 4 s came before the touch had even attached, and in another
# testmanagerd had not yet logged it. A quiet idle wait samples the app for
# 2 s three times, 3 s apart, until the wait ends; each round, the first too,
# starts only while the wait is still the console's latest activity. In the
# first hosted run both iOS 26.5 idle-wait captures that sampled began their
# first round 3.3 to 4.2 s after their wait had ended, after job lists of 4.4
# and 9.6 s.
CAPTURE_ROUNDS = {"appIdleWait": 3, "touchConfirmation": 3, "droppedEvents": 1, "ownGameQuery": 1,
                  "springBoardFocus": 1}
SAMPLE_PERIOD_SECONDS = 5
SAMPLE_SECONDS = 2
# `sample` suspends the process at each of its samples, 10 ms apart, takes
# every thread's stack and resumes it. So it samples at normal priority: at
# background priority (`taskpolicy -b`) one held a process up to 0.5 s at a
# time on a loaded Mac, against 24 ms at normal priority. Then it reads the
# symbols for what it took, and writes nothing until it has: the first
# sample of a simulator's process on a Mac read that runtime's symbols for
# 73 s (iOS 26.5, December 6, 2026), against 1 to 3 s for every later sample.
# So once it says it has sampled, it is moved to background priority for
# that (`taskpolicy -b -p`), a sample may take SAMPLE_LIMIT_SECONDS, and one
# cut at its limit or at the step's end keeps no stacks. -mayDie is not
# passed: with it `sample` reads every symbol before it takes a stack. A
# sample still running after its SIGKILL, as one on a loaded iOS 26.5 runner
# was, keeps its pid in its record and is killed again at the step's end.
SAMPLE_LIMIT_SECONDS = 150
SAMPLED = b"Sampling completed"
# A call graph with a thread in it: a sample at background priority on a
# loaded Mac took no stack at all and still wrote the heading.
CALL_GRAPH = re.compile(r"^Call graph:\n +\d+ Thread_", re.MULTILINE)
# The simulator's job list took 2.0 to 15.1 s on hosted runners (median 5.7,
# December 6, 2026). One that was cut at its limit had printed every job, so
# what a list printed is read whether or not it was cut.
LAUNCHCTL_LIMIT_SECONDS = 15
UUID_PATTERN = r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"
# A capture still running when the step ends may take this long to finish.
CAPTURE_FINISH_SECONDS = 15
APP_JOB = re.compile(r"UIKitApplication:" + re.escape(TESTED_BUNDLES[0]) + r"(?:\[[^\]\s]+\])+")
# Labels as the iOS 18.6 and 26.5 runtimes name them; testmanagerd runs only
# while XCTest is connected.
SIMULATOR_JOBS = {"backboardd": "com.apple.backboardd", "SpringBoard": "com.apple.SpringBoard",
                  "testmanagerd": "com.apple.testmanagerd"}
# `sample` reads other processes' stacks through an entitlement of its own,
# without root. The first supervised step of each CI job samples backboardd
# for a second as it starts, normally before the first test touches the
# screen (its job list may take PROBE_LAUNCHCTL_LIMIT_SECONDS), to learn what
# reading a runtime's symbols costs there. In the first hosted run every iOS
# 18.6 probe wrote a call graph, its symbols read in 2.9 to 25.5 s (244 s on a
# host at load 546 to 690), while three of four iPadOS 26.5 probes were cut at
# 300 s and the fourth took 285 s. They read their symbols at background
# priority, which also throttles reading the disk. So the probe now reads them
# at normal priority, beside the tests, for up to PROBE_SAMPLE_LIMIT_SECONDS,
# and one whole cold read shows whether that was the cause. Once it has a
# call graph, a second probe samples as a capture does, to show whether a
# later read is fast: right away, so usually during the tests, otherwise
# during the step's end reads, and it is stopped if it still runs
# CAPTURE_FINISH_SECONDS after them. Until a probe of the job has written a
# call graph, the job skips ordinary idle waits and own-game queries. On iOS 26.5 each
# idle wait sampled held the only capture worker for 150 s and kept nothing. The
# marker in RUNNER_TEMP holds the probe's record for the job's later steps. A
# later step probes again when the probe before it found no backboardd, was
# stopped with its step, failed, or left no outcome, but a job probes at most
# PROBE_ATTEMPTS times, so that a job of short steps does not repeat the read
# beside the tests of each. A probe cut at its own limit is not repeated.
PROBE_ROLE = "backboardd"
STACK_PROBE_MARKER = "surround-stack-probe.json"
PROBE_LAUNCHCTL_LIMIT_SECONDS = 45
PROBE_SAMPLE_LIMIT_SECONDS = 900
PROBE_ATTEMPTS = 2
# The outcomes after which the job's next step probes again. None is a probe
# that recorded none, as when its step was killed.
PROBE_AGAIN = (None, "noProcess", "stopped", "error")
# The app's pace: its main-thread stalls, as UIKit and Core Animation log
# them. UIKit logs each update sequence it counts as a stall to
# UpdateCycle.Stalls, and Core Animation each commit it counts as a stall to
# Transaction.Stalls: one signpost event, logged when the work ends, whose
# message carries its start in mach ticks ("begin_time"). In the 12 CI steps
# read in December 2026 these categories lasted the whole step in the
# simulator's log, on iOS 26.5 and 18.6 alike; the plain UpdateCycle and
# Transaction ones lasted only its last minute. 87-98% of commit stalls lie
# inside an update-sequence stall, so the two kinds are summed up apart, and
# each launch's first commit on its own: it was the longest commit of each
# of the 103 launches that started in a test, 2.2-10.4 s on iOS 26.5 and
# 1.2-5.3 s on 18.6. In the first hosted run's 28 steps whose log was read
# whole (all ten cut reads were iPadOS 18.6), launch commits took up to 13.2 s
# on iPadOS 26.5 (18.0 s in a skipped test), and in 4 of their 347 passing
# tests an ordinary commit outlasted the launch's. RenderBox's errors are
# counted beside them. None of it decides anything: a passing test had a 51-s
# update, a test's p90 varied up to threefold between passing runs, and
# RenderBox's bursts of "no surface" came in passing tests too. `log show`
# prints signposts only with --signpost.
PACE_SIGNPOSTS = {
    ("com.apple.UIKit", "UpdateCycle.Stalls", "UpdateSequence"): "updateSequence",
    ("com.apple.coreanimation", "Transaction.Stalls", "Commit"): "commit",
}
PACE_PREDICATE = "({}) OR ({})".format(
    'process == "Surround" AND type == signpostEvent AND signpostType == event AND ('
    '(subsystem == "com.apple.UIKit" AND category == "UpdateCycle.Stalls" AND signpostName == "UpdateSequence") OR '
    '(subsystem == "com.apple.coreanimation" AND category == "Transaction.Stalls" AND signpostName == "Commit"))',
    'process == "Surround" AND subsystem == "com.apple.renderbox" AND category == "error"')
RENDERBOX_KINDS = (("noSurface", "RBDrawable: no surface, dropping frame"),
                   ("fullImageQueue", "RBLayer: full image queue"),
                   ("staleImageQueue", "RBLayer: stale image queue"),
                   ("pipelineBuild", "building pipeline "))
# The host's log renders the message as
# "__##__signpost.description#____#begin_time#_##_#67268822771##__##"; the
# pattern also takes a message that starts with the bare number.
BEGIN_TIME = re.compile(r"(?:begin_time\D{0,16}?|^\s*)(\d{1,20})")
FALLBACK_TICKS_PER_SECOND = 24000000
# A stall that ends this close outside a test belongs to the nearer test:
# stalls began at least 1.85 s after a test's start and ended at least 1.08 s
# before its end in the 12 steps read, and XCTest's clock ran 0.24 s off the log's.
WINDOW_MARGIN_SECONDS = 1.0
# The reports read the simulator's log once a step's outcome is final, and
# end by REPORT_MARGIN_SECONDS past the deadline: a step keeps four minutes
# after its deadline, and one stopped at it may spend 1:45 of those on signal
# grace before the reads begin. A read of a whole step took under half a
# second on a local Mac, but 9.1 to 45 s on hosted runners (December 6, 2026):
# iOS 18.6's log took 0.037 to 0.101 s for each second of the step, and iOS
# 26.5's 0.0085 to 0.021 s in 18 of 19 reads (0.11 s in an iPhone job's first
# step, on a saturated host). The 45 s that each read had then cut 10 of the 16
# iPadOS 18.6 steps' reads short, each with over 23 minutes of margin left.
# So a read may take REPORT_SECONDS_PER_LOG_SECOND for each second of log it
# asks for, and at least REPORT_QUERY_LIMIT_SECONDS, within the margin.
REPORT_MARGIN_SECONDS = 120
REPORT_QUERY_LIMIT_SECONDS = 45
REPORT_SECONDS_PER_LOG_SECOND = 0.15
REPORT_MINIMUM_SECONDS = 10
# SpringBoard's status-bar timer fires about 33 ms before each minute and
# logs this on iOS 26 (category StatusBarish, Default). It runs late when
# SpringBoard is busy across a minute: 21.5 and 24.2 s in the preflight's
# failures of December 5, 2026, and up to 10.5 s in passing Composer steps,
# so a late tick is reported, never used to decide or label anything. A
# stall that crosses no minute leaves no late tick, as both popover
# drag-offs did not. iOS 18.6 logs no such line; there "time is unchanged,
# still enabled" came within 0.05 s of each minute (one log read). iOS 26.5
# logs that line only when SpringBoard starts, so it counts only in a read
# with no callback at all. A tick's lateness is its time past the minute
# before it, and one in a minute's last second is early. The timer is set
# again for the next minute when it fires, so a tick held across a whole
# minute stands for both: one that comes 60 + L s after its minute reads as
# L s late, on time when L is under a second, and the minute it skipped
# shows the rest. A SpringBoard that is down across a minute skips it too
# (CONT1, December 1, 2026: 120.6 s between ticks), while one that restarted
# within a minute in the next step, CONT2, left no missed minute and no late
# tick. The ticks are read without the process that logged them, so a
# restart shows, if at all, as a missed minute like a held tick, and the
# restarted SpringBoard's first tick is read like any other: 1.04 s late in
# CONT1.
MINUTE_CALLBACK = "Handle mach timer callback"
MINUTE_TICK_WITHOUT_CALLBACK = "time is unchanged, still enabled"
MINUTE_TICK_PREDICATE = ('process == "SpringBoard" AND subsystem == "com.apple.SpringBoard" '
                         'AND category == "StatusBarish" AND (eventMessage == "{}" OR eventMessage == "{}")'
                         ).format(MINUTE_CALLBACK, MINUTE_TICK_WITHOUT_CALLBACK)
LATE_MINUTE_SECONDS = 1.0
# The app's lines about XCTest's count of running animations
# (XCTestAnimationCount; TESTING.md): the launches that found XCTest's counter,
# the starts that came twice or after their end, which could have left XCTest
# waiting at every action, and the ends that came before their animation's
# start. An end that only finds the count at zero has no line. The lines
# decide nothing.
ANIMATION_COUNT_PREDICATE = 'process == "Surround" AND category == "XCTestAnimationCount"'
ANIMATION_COUNT_LINES = (("launches", "Correcting XCTest's count of running animations"),
                         ("startsTwice", "An animation's start came twice: "),
                         ("startsAfterEnd", "An animation's start came after its end: "),
                         ("endsWithoutStart", "An animation's end came without a start: "))
# The step's log is read once at its end, pass or fail: the app's pace,
# SpringBoard's minute ticks, every touch and the corrections of XCTest's
# animation count, so that a failure's numbers have a baseline. A step with no
# failure keeps no lines. A read cut at its limit records how much it had
# written and the time of its last whole entry, which shows what limit would
# have been enough.
STEP_LOG_PREDICATE = "({}) OR ({}) OR ({}) OR ({})".format(
    PACE_PREDICATE, MINUTE_TICK_PREDICATE, TOUCH_LOG_PREDICATE, ANIMATION_COUNT_PREDICATE)
# A player search can stay in "Searching…" while every XCTest query
# completes promptly. Include these events without requiring an idle wait.
MESSAGES_SEARCH_PREDICATE = (
    'process == "Surround" AND ('
    '(subsystem == "com.honganhkhoa.Surround" AND category == "KeyboardInvestigation") OR '
    '(subsystem == "com.apple.SwiftUI" AND eventMessage CONTAINS "SearchIdentity"))')
TOUCHES_LISTED = 20
# SpringBoard's own lines, read once a step has failed, for each failed test
# in which a touch went down, to find SpringBoard's longest silence inside
# each touch (any thread): at most 0.49 s in 334 passing touches of three
# Composer steps and 1.04 s in a passing window-resize drag, against 1.40 s
# in each popover failure's drag-off. So the figure is reported, never used
# to label a failure. Typing touches reached 0.9 s and are left out. Two
# minutes of these lines are 2.1 to 3.3 MB; a longer test keeps only its last
# SPRINGBOARD_LOG_SECONDS, and the lines stay on disk only beside a silence of
# SPRINGBOARD_SILENCE_KEPT_SECONDS or more. When the read of the step's log
# was cut at its limit, each failed test's touches are read first, from its
# own window.
SPRINGBOARD_LOG_PREDICATE = 'process == "SpringBoard"'
SPRINGBOARD_LOG_SECONDS = 600
SPRINGBOARD_SILENCE_KEPT_SECONDS = 1.0
SPRINGBOARD_READS = 5
TOUCH_SILENCES_LISTED = 5
# In runs 455, 493, 506 and 514 a link over a demo or game menu left a
# playable game. On dismissal the app's window got the release before the
# virtual touchscreen detached, but SpringBoard dispatched it afterwards.
DEMO_LINKS = {"SurroundUITests/DemoGameUITests/testGameTakesTouchesAfterLinkOver" + route
              for route in ("HomeAllThemesDemo", "HomeAppearanceDemo", "LockedThemeDemo")}
DISMISSAL_LINKS = DEMO_LINKS | {"SurroundUITests/GameControlUITests/testALinkClosesWhateverCoversTheWindow"}
DISMISSAL_FAILURE = "XCTAssertTrue failed - A tap outside closes the popover"
TIMED_ACTIVITY = re.compile(r"^\s*t\s*=\s*(\d+(?:\.\d+)?)s\s+(.+?)\s*$")
DISMISSAL_TARGET = '"PopoverDismissRegion" Other'
DISMISSAL_TAP = ("Tap " + DISMISSAL_TARGET, APP_IDLE_WAIT, "Find the " + DISMISSAL_TARGET,
                 "Check for interrupting elements affecting " + DISMISSAL_TARGET, SYNTHESIZE_EVENT, APP_IDLE_WAIT)
DISMISSAL_LOG_PREDICATE = (
    '(' + TOUCH_LOG_PREDICATE + ') OR '
    '(process == "backboardd" AND category == "TouchEvents" AND eventMessage BEGINSWITH "digitizer detached") OR '
    '(category == "EventDispatch" AND ('
    '(process == "SpringBoard" AND eventMessage CONTAINS "to window: <_UISystemGestureWindow:") OR '
    '(process == "Surround" AND (eventMessage CONTAINS "to window: <UIWindow:" '
    'OR eventMessage CONTAINS "systemGestureStateChange: 1"))))')
WINDOW_DISPATCH = re.compile(r"^Sending UIEvent type: 0; subtype: 0; to window: <(_UISystemGestureWindow|UIWindow): "
                             r"[^>]+>; contextId: (0x[0-9A-Fa-f]+)")
TOUCH_DETACHED = re.compile(r"^digitizer detached \(sender ([0-9A-Fa-f]+)\)")
# XCTest's own lines in the app over each idle wait that stayed quiet, read
# at the step's end, pass or fail. In a hosted continuity hang (November 28,
# 2026) XCTest asked the app about once a minute to say when its animations
# were idle and got no answer, while the app answered all 14 requests to say
# when its main run loop was idle, nine within a tenth of a second and the
# slowest after 4.3 s, and XCTest logged stops of animations it never saw
# start (XCTestAnimationCount now keeps those from XCTest's counter). In the
# first hosted run's iOS 18.6 idle waits, 60 s each that ended with "App
# animations complete notification not received", the app's main thread sat in
# its run loop in every sample. So the requests and replies of each kind are
# counted over the wait, with the first request for animations that got no
# reply. They are Default and Error lines. Only the
# IDLE_WAIT_READS longest waits are read, reserving one read per keyboard
# attempt with a prolonged wait when that watch is on.
XCTEST_IDLE_PREDICATE = ('process == "Surround" AND subsystem == "com.apple.dt.xctest" AND '
                         '(eventMessage CONTAINS "idle" OR eventMessage CONTAINS "animationDidStop without")')
KEYBOARD_PREDICATE = ('(' + XCTEST_IDLE_PREDICATE + ') OR (' + ANIMATION_COUNT_PREDICATE + ') OR '
                      '(process == "Surround" AND category == "KeyboardInvestigation")')
XCTEST_IDLE_LINES = (
    ("animationsIdleRequests", "Received request to notify when animations are idle"),
    ("animationsIdleReplies", "Sending animations idle reply"),
    ("runLoopIdleRequests", "Received request to notify when the main run loop is idle"),
    ("runLoopIdleReplies", "Sending main run loop idle reply"),
    ("unmatchedAnimationStops", "Unexpectedly received animationDidStop without a matching animationDidStart"),
)
IDLE_WAIT_READS = 5


def percentile(values, fraction):
    """The nearest-rank value at `fraction` of `values`, or None when there are none."""
    ordered = sorted(values)
    if not ordered:
        return None
    return ordered[min(len(ordered) - 1, max(0, math.ceil(fraction * len(ordered)) - 1))]


def utc_stamp(seconds=None):
    """A UTC time to the millisecond, such as 2026-12-06T08:57:44.123Z."""
    when = datetime.now(timezone.utc) if seconds is None else datetime.fromtimestamp(seconds, timezone.utc)
    return when.strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def megabytes(text):
    """Megabytes in a size `top` printed, such as 190M, 31G or 2816K, or None."""
    match = re.fullmatch(r"([\d.]+)([BKMGT]?)[+-]?", text.strip())
    if not match:
        return None
    scale = {"": 2 ** -20, "B": 2 ** -20, "K": 2 ** -10, "M": 1, "G": 2 ** 10, "T": 2 ** 20}[match.group(2)]
    return float(match.group(1)) * scale


def parse_top(lines):
    """The samples `top -l` printed: each one's time, 1-minute load average,
    idle CPU, unused memory, swaps since the sample before, and its busiest
    processes as (command, %CPU)."""
    samples, sample, columns = [], None, None
    for line in lines:
        line = line.rstrip("\n")
        if line.startswith("Processes:"):
            sample, columns = {"processes": []}, None
            samples.append(sample)
        elif sample is None:
            continue
        elif "at" not in sample and re.fullmatch(r"\d{4}/\d\d/\d\d \d\d:\d\d:\d\d", line.strip()):
            sample["at"] = datetime.strptime(line.strip(), "%Y/%m/%d %H:%M:%S").timestamp()
        elif line.startswith("Load Avg:"):
            match = re.match(r"Load Avg: ([\d.]+)", line)
            if match:
                sample["load"] = float(match.group(1))
        elif line.startswith("CPU usage:"):
            match = re.search(r"([\d.]+)% idle", line)
            if match:
                sample["idle"] = float(match.group(1))
        elif line.startswith("PhysMem:"):
            match = re.search(r"(\S+) unused", line)
            if match:
                sample["unusedMB"] = megabytes(match.group(1))
        elif line.startswith("VM:"):
            for name in ("swapins", "swapouts"):
                match = re.search(r"\((\d+)\) " + name, line)
                if match:
                    sample[name] = int(match.group(1))
        elif line.startswith("PID"):
            # Columns are as wide as the header says; a command can hold spaces.
            columns = [match.start() for match in re.finditer(r"\S+", line)]
        elif columns and len(columns) >= 4 and line.strip():
            try:
                sample["processes"].append((line[columns[1]:columns[2]].strip(),
                                            float(line[columns[2]:columns[3]])))
            except ValueError:
                pass
    return samples


def summarize_top(samples, start=None, end=None, busiest=6, most=None):
    """Idle CPU, load, unused memory, swaps and the busiest processes over
    the samples taken from `start` to `end`. top's first sample has no
    interval to measure CPU over, so it is left out. A process row over
    `most` %CPU, by default 100 for each of the host's logical processors, is
    left out and counted. The rows of one command are summed in each sample,
    and a command's mean and maximum both come from those sums."""
    most = 100 * (os.cpu_count() or 1) if most is None else most
    chosen = [sample for sample in samples[1:]
              if "at" in sample and (start is None or start <= sample["at"] <= end)]
    if not chosen:
        return {"samples": 0}
    idle = [sample["idle"] for sample in chosen if "idle" in sample]
    load = [sample["load"] for sample in chosen if "load" in sample]
    unused = [sample["unusedMB"] for sample in chosen if sample.get("unusedMB") is not None]
    shares, impossible = {}, 0
    for sample in chosen:
        sums = {}
        for command, cpu in sample["processes"]:
            if cpu > most:
                impossible += 1
            else:
                sums[command] = sums.get(command, 0) + cpu
        for command, cpu in sums.items():
            shares.setdefault(command, []).append(cpu)
    summary = {
        "samples": len(chosen),
        "idleCPUPercent": {"min": min(idle), "p10": percentile(idle, 0.1),
                           "median": percentile(idle, 0.5)} if idle else None,
        "loadAverage1Minute": {"median": percentile(load, 0.5), "max": max(load)} if load else None,
        "unusedMemoryMB": {"min": round(min(unused)), "median": round(percentile(unused, 0.5))} if unused else None,
        "swapins": sum(sample.get("swapins", 0) for sample in chosen),
        "swapouts": sum(sample.get("swapouts", 0) for sample in chosen),
        "rowsOverHostCPU": impossible,
    }
    if busiest:
        summary["busiest"] = [
            {"command": command, "meanCPUPercent": round(sum(values) / len(chosen), 1),
             "maxCPUPercent": round(max(values), 1)}
            for command, values in sorted(shares.items(), key=lambda item: -sum(item[1]))[:busiest]]
    return summary


def vm_count(text):
    match = re.fullmatch(r"(\d+)([KMG]?)", text)
    if not match:
        raise ValueError(text)
    return int(match.group(1)) * {"": 1, "K": 10 ** 3, "M": 10 ** 6, "G": 10 ** 9}[match.group(2)]


def parse_vm_stat(lines):
    """(page size, rows, left out) from the vm_stat lines the host sampler
    stamped. Rows are (epoch seconds, {column: value}), one for each interval:
    its counts over the interval, and the page counts as they stood. vm_stat
    prints its banner and header again every 21 rows, and the row after each
    header counts since boot. Its interval, the one that ended at it, is its
    counts of VM_STAT_COUNTERS less those of the last such row and of the
    rows between, when each of these rows could be read and showed those
    counts in full (vm_stat shortens a wide one to K, M or G), nothing but
    the banner and header came between them, and no count went back. The
    row given for such an interval holds only VM_STAT_COUNTERS. Otherwise
    the epoch seconds of that interval are left out. The first such row only
    starts the count. A line of another width where a since-boot row belongs
    may have been that row or a stray line before it: the row after it is
    taken for that row and starts no count, and if the line was that row,
    its own interval is neither given nor left out."""
    page, columns, rows, left_out = 16384, None, [], []
    # base: the last since-boot row's counts plus the rows' since, while all are known in full. doubt: a
    # line of another width came where the since-boot row belongs. It may have been that row, or a stray
    # line (vm_stat's errors share the pipe) before it, so the next row is taken for it and starts no count.
    since_boot, started, base, doubt = False, False, None, False
    for line in lines:
        stamp, _, text = line.rstrip("\n").partition(" ")
        size = re.search(r"page size of (\d+) bytes", text)
        fields = text.split()
        if size:
            page = int(size.group(1))
        elif fields and fields[0] == "free":
            columns, since_boot = fields, True
        elif columns and fields:
            if len(fields) != len(columns):  # No row: the counts since the last since-boot row are not known.
                base, doubt = None, doubt or since_boot
                continue
            when = None
            try:
                when = datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc).timestamp()
                values = dict(zip(columns, (vm_count(field) for field in fields)))
            except ValueError:
                if since_boot:  # The row after a header is the since-boot row, read or not.
                    if started and when is not None:
                        left_out.append(when)
                    since_boot, started, doubt = False, True, False
                base = None
                continue
            full = {column: values[column] for column, field in zip(columns, fields)
                    if column in VM_STAT_COUNTERS and field.isdigit()}
            if len(full) < len(VM_STAT_COUNTERS):
                full = None
            if not since_boot:
                rows.append((when, values))
                base = None if base is None or full is None else {name: base[name] + full[name] for name in base}
                continue
            since_boot = False
            counts = None if base is None or full is None else {name: full[name] - base[name] for name in base}
            if counts is not None and min(counts.values()) >= 0:
                rows.append((when, counts))
            elif started:
                left_out.append(when)
            started, base, doubt = True, None if doubt else full, False
    return page, rows, left_out


def summarize_vm_stat(page, rows, start=None, end=None, left_out=()):
    """Free memory, paging, swapping and compression over the intervals that
    ended from `start` to `end`, and how many of them were `left_out`."""
    inside = lambda when: start is None or start <= when <= end
    chosen = [values for when, values in rows if inside(when)]
    summary = {"intervals": len(chosen)}
    missing = sum(1 for when in left_out if inside(when))
    if missing:
        summary["intervalsLeftOut"] = missing
    if not chosen:
        return summary
    scale = page / 2 ** 20
    free = [values["free"] * scale for values in chosen if "free" in values]
    summary["freeMB"] = {"min": round(min(free)), "median": round(percentile(free, 0.5))} if free else None
    for name in VM_STAT_COUNTERS:
        counts = [values[name] for values in chosen if name in values]
        if counts:
            summary[name] = {"total": sum(counts), "maxInInterval": max(counts)}
    compressor = [values["cmprssor"] * scale for values in chosen if "cmprssor" in values]
    if compressor:
        summary["compressorMB"] = {"max": round(max(compressor))}
    return summary


def stop_owned(child, grace=1):
    """End a diagnostic tool started in its own session, and whatever it started there."""
    for signum, wait in ((signal.SIGTERM, grace), (signal.SIGKILL, 2)):
        if child.poll() is not None:
            return
        try:
            os.killpg(child.pid, signum)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            child.wait(timeout=wait)
        except subprocess.TimeoutExpired:
            pass


def said(path, marker):
    """Whether the start of a tool's output at `path` holds `marker`; never raises."""
    try:
        with open(path, "rb") as stream:
            return marker in stream.read(4096)
    except OSError:
        return False


def to_background(pid):
    """Move a running process to background priority; the record of the attempt, never raises."""
    try:
        done = subprocess.run(["taskpolicy", "-b", "-p", str(pid)], stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, timeout=5)
        return {"exitCode": done.returncode} if done.returncode else {}
    except (OSError, subprocess.SubprocessError) as error:
        return {"error": str(error)}


def collect(command, output, limit, stopped, demote=None, keep_priority=False, survivors=None):
    """Run one diagnostic tool into `output` for at most `limit` seconds, or until `stopped()`; never raises.

    The tool moves to background priority once its output holds `demote`, and
    never before: a tool that never says it stays at its own priority. With
    `keep_priority` it stays there, and only the time it said so is kept. A
    tool still running after its SIGKILL keeps its pid in the record and joins
    `survivors`, as (process, record), to be killed again later."""
    started = time.monotonic()
    record = {"command": command}
    try:
        with open(output, "wb") as stream:
            child = subprocess.Popen(command, stdout=stream, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                     start_new_session=True)
    except OSError as error:
        record["error"] = str(error)
        return record
    while child.poll() is None:
        if stopped():
            record["error"] = "stopped with the step"
        elif time.monotonic() - started >= limit:
            record["error"] = "timed out after {:.0f} s".format(limit)
        else:
            if demote and said(output, demote):
                demote, seconds = None, round(time.monotonic() - started, 1)
                if keep_priority:
                    record["saidAfterSeconds"] = seconds
                else:
                    record["backgroundAfterSeconds"] = seconds
                    moved = to_background(child.pid)
                    if moved:
                        record["background"] = moved
            time.sleep(0.1)
            continue
        break
    stop_owned(child)
    record["exitCode"] = child.returncode
    record["seconds"] = round(time.monotonic() - started, 1)
    if child.returncode is None:
        record.update(pid=child.pid, stillRunningAfterKill=True)
        if survivors is not None:
            survivors.append((child, record))
    return record


def stamp_lines(source, path):
    """Copy a tool's output to `path` line by line, each after the UTC time it arrived."""
    try:
        with open(path, "w") as stream:
            for raw in iter(source.readline, b""):
                stream.write(utc_stamp() + " " + raw.decode("utf-8", "replace"))
                stream.flush()
    except (OSError, ValueError):
        pass  # The tool was stopped and its pipe closed.


class HostSampler:
    """`top` and `vm_stat` every HOST_SAMPLE_SECONDS while a step runs.

    Each tool also stops by itself after the step's longest possible run, in
    case the supervisor is killed before it can stop them.
    """

    def __init__(self, output, seconds):
        self.output = output
        self.count = int(seconds // HOST_SAMPLE_SECONDS) + 2
        self.children, self.threads, self.record = {}, [], {}

    def start(self):
        top = ["top", "-l", str(self.count), "-s", str(HOST_SAMPLE_SECONDS), "-n", str(HOST_TOP_PROCESSES),
               "-o", "cpu", "-stats", "pid,command,cpu,time,state,mem"]
        vm_stat = ["vm_stat", "-c", str(self.count), str(HOST_SAMPLE_SECONDS)]
        try:
            with open(self.output / "host-top.txt", "wb") as stream:
                self.children["top"] = subprocess.Popen(top, stdout=stream, stderr=subprocess.STDOUT,
                                                        stdin=subprocess.DEVNULL, start_new_session=True)
        except OSError as error:
            self.record["top"] = {"command": top, "error": str(error)}
        try:
            child = subprocess.Popen(vm_stat, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     stdin=subprocess.DEVNULL, start_new_session=True)
        except OSError as error:
            self.record["vm_stat"] = {"command": vm_stat, "error": str(error)}
        else:
            self.children["vm_stat"] = child
            thread = threading.Thread(target=stamp_lines, args=(child.stdout, self.output / "host-vm_stat.txt"),
                                      daemon=True)
            thread.start()
            self.threads.append(thread)

    def stop(self):
        for name, child in self.children.items():
            stop_owned(child)
            self.record[name] = {"command": child.args, "exitCode": child.returncode}
        for thread in self.threads:
            thread.join(timeout=2)
        for child in self.children.values():
            if child.stdout:
                child.stdout.close()

    def summary(self, windows):
        """status.json's record of the host over the whole step and over each of
        `windows`, a list of (label, start, end) in epoch seconds."""
        summary = {"intervalSeconds": HOST_SAMPLE_SECONDS, "tools": self.record}
        try:
            with open(self.output / "host-top.txt", errors="replace") as stream:
                samples = parse_top(stream)
            summary["top"] = summarize_top(samples)
        except OSError as error:
            samples, summary["top"] = [], {"error": str(error)}
        try:
            with open(self.output / "host-vm_stat.txt", errors="replace") as stream:
                page, rows, left_out = parse_vm_stat(stream)
            summary["vm_stat"] = summarize_vm_stat(page, rows, left_out=left_out)
        except OSError as error:
            page, rows, left_out, summary["vm_stat"] = 16384, [], [], {"error": str(error)}
        summary["failedTests"] = [
            {"test": label, "top": summarize_top(samples, start, end, busiest=3),
             "vm_stat": summarize_vm_stat(page, rows, start, end, left_out)}
            for label, start, end in windows]
        return summary


def simulator_jobs(text):
    """{role: pid} for the app and SIMULATOR_JOBS in what a simulator's
    `launchctl list` printed. Simulator processes are host processes, so the
    pids are the host's. More than one job of the app names none."""
    found, apps = {}, []
    for line in text.splitlines():
        fields = line.split(None, 2)
        if len(fields) != 3 or not fields[0].isdigit() or int(fields[0]) <= 0:
            continue
        pid, label = int(fields[0]), fields[2].strip()
        if APP_JOB.fullmatch(label):
            apps.append(pid)
        for role, job in SIMULATOR_JOBS.items():
            if label == job:
                found[role] = pid
    if len(apps) == 1:
        found["app"] = apps[0]
    return found


def missing_jobs(listed, roles):
    """Why the simulator's `launchctl list`, whose record is `listed`, gave a capture none of `roles`."""
    named = "named no single job of the app" if tuple(roles) == ("app",) else "named none of " + ", ".join(roles)
    error = listed.get("error")
    if error and error.startswith("timed out"):
        return "the simulator's launchctl list {}, and what it had printed {}".format(error, named)
    if error:
        return "the simulator's launchctl list was not read: " + error
    if listed.get("exitCode") != 0:
        return "the simulator's launchctl list exited {}".format(listed.get("exitCode"))
    return "the simulator's launchctl list " + named


def sample_outcome(record):
    """callGraph, timedOut, stopped or noCallGraph: what one `sample` left."""
    if record.get("callGraph"):
        return "callGraph"
    error = record.get("error") or ""
    if error.startswith("timed out"):
        return "timedOut"
    if error.startswith("stopped"):
        return "stopped"
    return "noCallGraph"


def process_times(pid):
    """What host `ps` says of a process: its CPU time, recent CPU share, state and resident memory; never raises."""
    try:
        completed = subprocess.run(["ps", "-o", "pid=,time=,%cpu=,stat=,rss=", "-p", str(pid)],
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                   timeout=5)
        return completed.stdout.decode("utf-8", "replace").strip()[:200] or "ps exited {}".format(
            completed.returncode)
    except (OSError, subprocess.SubprocessError) as error:
        return str(error)


def is_priority_query(activity):
    return any(key in activity for key in PRIORITY_QUERY_IDS)


def simulator_app_process(simulator, pid=None):
    app = re.compile(r"/.*/CoreSimulator/Devices/" + re.escape(simulator.upper())
                     + r"/data/Containers/Bundle/Application/" + UUID_PATTERN + r"/Surround\.app/Surround")
    return process_identity(app, pid)


def springboard_process(pid):
    # Only look up a PID named by this simulator's launchctl. All booted
    # devices on a given runtime use the same SpringBoard binary.
    return process_identity(re.compile(r"/.*/System/Library/CoreServices/SpringBoard\.app/SpringBoard"), pid)


def process_identity(executable, pid):
    """Return the private process identity, a public outcome and elapsed seconds.

    Simulator apps are host processes. Read executable names, never arguments,
    and keep the listing out of the diagnostics. With LC_ALL=C, lstart is
    five fields (Tue Dec 22 10:57:41 2026). A path can contain spaces.
    """
    started = time.monotonic()

    def result(outcome, identity=None):
        return identity, outcome, round(time.monotonic() - started, 3)

    selection = ["-axww"] if pid is None else ["-ww", "-p", str(pid)]
    try:
        listing = subprocess.run(["ps", *selection, "-o", "pid=,lstart=,comm="], env=dict(os.environ, LC_ALL="C"),
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                 text=True, errors="replace", check=True, timeout=2)
    except subprocess.TimeoutExpired:
        return result("timeout")
    except (OSError, subprocess.SubprocessError):
        return result("error")
    found = None
    for line in listing.stdout.splitlines():
        fields = line.split(None, 6)
        if len(fields) != 7 or not fields[0].isdigit() or not executable.fullmatch(fields[-1]):
            continue
        if pid is not None and int(fields[0]) != pid:
            continue
        if found is not None or int(fields[0]) <= 0:
            return result("ambiguous")
        found = (int(fields[0]), " ".join(fields[1:6]), fields[-1])
    return result("found", found) if found else result("missing")


class StackCaptures:
    """Samples the processes a stalled activity waits on, off the console
    thread. Only the first keyboard capture can overlap a regular capture."""

    def __init__(self, simulator, output, stop, period=SAMPLE_PERIOD_SECONDS, watch_springboard_focus=False):
        self.simulator, self.output, self.stop, self.period = simulator, output, stop, period
        self.watch_springboard_focus = watch_springboard_focus
        self.springboard = None
        # One ordinary capture, the first keyboard capture and its notice.
        # The notice and process discovery must never wait for each other.
        self.pool = concurrent.futures.ThreadPoolExecutor(max_workers=3)
        self.future = self.keyboard_future = None
        self.records, self.skipped = [], {}
        self.counts = dict.fromkeys(STACK_CAPTURE_LIMITS, 0)
        self.other_queries = 0
        # The probe runs on its own thread: on a fresh Mac it reads symbols
        # for a minute or more, and a capture must not wait behind it.
        self.probe_pool = concurrent.futures.ThreadPoolExecutor(max_workers=1)
        self.probe_future = None
        self.probe_record = None
        # In CI an ordinary app stall is passed over, and counted in
        # before_probe, until this is set, once a probe of the job has written
        # a call graph (stack_probe); a wait passed over is not sampled later,
        # even if it outlasts the probe. Outside CI nothing probes and nothing
        # is passed over.
        self.probe_read = None
        self.before_probe = 0
        self.survivors = []  # (process, record) of each tool still running after its SIGKILL.
        self.lock = threading.Lock()  # The dropped-event watch asks from a thread of its own.

    def busy(self):
        return self.future is not None and not self.future.done()

    def prepare_query_app(self):
        # Never hold up the console or occupy an ordinary capture slot.
        return self.pool.submit(simulator_app_process, self.simulator)

    def request(self, kind, test, activity, quiet, still, checkpoint=None, query_app=None):
        """Sample for `kind` within its limit and available worker slots.

        `still()` says whether the activity is still the console's latest.
        """
        with self.lock:
            self.request_locked(kind, test, activity, quiet, still, checkpoint, query_app)

    def request_locked(self, kind, test, activity, quiet, still, checkpoint, query_app):
        if self.stop.is_set():
            return
        if kind in APP_STALLS and self.probe_read is not None and not self.probe_read.is_set():
            self.before_probe += 1
            return
        other_query = kind == "ownGameQuery" and not is_priority_query(activity)
        keyboard = kind == "keyboardIdleWait"
        if (self.counts[kind] >= STACK_CAPTURE_LIMITS[kind] or (self.busy() and not keyboard)
                or (other_query and self.other_queries >= OTHER_QUERY_LIMIT)):
            self.skipped[kind] = self.skipped.get(kind, 0) + 1
            return
        self.counts[kind] += 1
        if other_query:
            self.other_queries += 1
        if keyboard:
            kind = "appIdleWait"  # Keep the ordinary idle-stack record for the incident summary.
        name = "{:02d}-{}-{}".format(len(self.records) + 1, kind, (test or "between-tests").rsplit("/", 1)[-1])
        requested = time.monotonic()
        record = {"kind": kind, "test": test, "activity": activity,
                  "quietSeconds": None if quiet is None else round(quiet, 1),
                  "atUTC": utc_stamp(), "directory": "stacks/" + name}
        if checkpoint is not None:
            record["checkpoint"] = checkpoint
        self.records.append(record)
        what = ("{} stayed quiet for {:.0f} s".format(activity, quiet) if quiet is not None
                else "backboardd dropped touch events")
        print("[SurroundCI] {} in {}; sampling stacks into {}.".format(
            what, test or "no test", self.output / "stacks" / name), file=sys.stderr, flush=True)
        future = self.pool.submit(self.capture, kind, self.output / "stacks" / name, record, still,
                                  requested, keyboard, query_app)
        if keyboard:
            self.keyboard_future = future
        else:
            self.future = future

    def jobs(self, directory, record, limit=LAUNCHCTL_LIMIT_SECONDS):
        """{role: pid} from the simulator's `launchctl list`, read as far as it
        got when it was cut at its limit, or {}."""
        path = directory / "launchctl.txt"
        listed = record["launchctl"] = collect(["xcrun", "simctl", "spawn", self.simulator, "launchctl", "list"],
                                               path, limit, self.stop.is_set, survivors=self.survivors)
        timed_out = (listed.get("error") or "").startswith("timed out")
        if not timed_out and (listed.get("exitCode") != 0 or "error" in listed):
            return {}
        try:
            with open(path, errors="replace") as stream:
                text = stream.read()
        except OSError:
            return {}
        if timed_out:
            text = text[:text.rfind("\n") + 1]  # Its last line may have been cut short.
        return simulator_jobs(text)

    def sample(self, pid, path, seconds=SAMPLE_SECONDS, limit=SAMPLE_LIMIT_SECONDS, background=True):
        record = collect(["sample", str(pid), str(seconds), "10", "-file", str(path)], path.with_suffix(".log"),
                         limit, self.stop.is_set, SAMPLED, keep_priority=not background, survivors=self.survivors)
        try:
            record["callGraph"] = bool(CALL_GRAPH.search(path.read_text(errors="replace")))
        except OSError:
            record["callGraph"] = False
        return record

    def query_jobs(self, directory, record, query_app, still):
        # Nine of ten lookups in runs 461–472 timed out in launchctl.
        # Never wait on the early read or trust a cached PID on its own.
        info = record["queryProcess"] = {"source": None, "verification": "not attempted"}
        candidate = None
        if not query_app.done():
            info["prefetch"] = "pending"
        elif query_app.cancelled() or query_app.exception():
            info["prefetch"] = "unavailable"
        else:
            candidate, info["prefetch"], info["prefetchSeconds"] = query_app.result()
        if candidate and still():
            current, outcome, info["verificationSeconds"] = simulator_app_process(self.simulator, candidate[0])
            if current == candidate:
                info.update(source="ps", verification="matched")
                return {"app": candidate[0]}
            info["verification"] = "mismatch" if current else outcome
        if not still():
            info["reason"] = "query ended before fallback"
            return {}
        info.update(source="launchctl", reason="unverified" if candidate else "no candidate")
        return self.jobs(directory, record)

    def focus_jobs(self, directory, record, still):
        # On these loaded simulators a new launchctl can take the rest of
        # the wait. Recheck the probe's PID, start time and executable first.
        candidate = self.springboard
        if candidate and still():
            current, outcome, seconds = springboard_process(candidate[0])
            record["verificationSeconds"] = seconds
            record["verification"] = "matched" if current == candidate else "mismatch" if current else outcome
            if current == candidate:
                return {"SpringBoard": candidate[0]}
        return self.jobs(directory, record) if still() else {}

    def release_query_slot(self, record):
        # Keep the discovery record, but no sample used these slots.
        with self.lock:
            self.counts[record["kind"]] -= 1
            if record["kind"] == "ownGameQuery" and not is_priority_query(record["activity"]):
                self.other_queries -= 1

    def capture(self, kind, directory, record, still, requested, keyboard=False, query_app=None):
        notice = None
        try:
            directory.mkdir(parents=True)
            if keyboard:
                command = ["xcrun", "simctl", "spawn", self.simulator, "notifyutil", "-p", KEYBOARD_SNAPSHOT]
                notice = self.pool.submit(collect, command, directory / "notify.log", KEYBOARD_NOTICE_SECONDS,
                                          self.stop.is_set, survivors=self.survivors)
            if kind == "ownGameQuery" and query_app is not None:
                record["discoveryDelaySeconds"] = round(time.monotonic() - requested, 3)
                pids = self.query_jobs(directory, record, query_app, still)
            elif kind == "springBoardFocus":
                pids = self.focus_jobs(directory, record, still)
            else:
                pids = self.jobs(directory, record)
            record["pids"] = pids
            roles = [role for role in CAPTURE_ROLES[kind] if role in pids]
            if not roles:
                if "launchctl" in record:
                    record["error"] = missing_jobs(record["launchctl"], CAPTURE_ROLES[kind])
                if kind in ("ownGameQuery", "springBoardFocus"):
                    record["rounds"] = []
                    if not still():
                        record["activityEndedBeforeRound"] = 1
                return
            # The rounds count from the first, which starts once the job list is
            # read: a slow list delays them all and never bunches them.
            # Run 460 timed out reading symbols for all six background samples.
            # Take just one normal-priority sample on the first keyboard wait,
            # independently of the background worker and its probe.
            rounds = 1 if keyboard else CAPTURE_ROUNDS[kind]
            record["rounds"], started = [], time.monotonic()
            with concurrent.futures.ThreadPoolExecutor(max_workers=len(roles) * rounds) as pool:
                submitted = []
                for number in range(1, rounds + 1):
                    if number > 1 and self.stop.wait(max(0, started + (number - 1) * self.period - time.monotonic())):
                        break
                    # A wait or query can end during process discovery. Check even the first round.
                    if (kind in APP_STALLS or kind == "springBoardFocus") and not still():
                        record["activityEndedBeforeRound"] = number
                        break
                    taken = {"atUTC": utc_stamp()}
                    if kind == "appIdleWait" and not keyboard:
                        taken["ps"] = process_times(pids["app"])
                    elif kind == "touchConfirmation":
                        taken["activityStillLatest"] = still()
                    record["rounds"].append(taken)
                    # Background symbol reads timed out in all three affected
                    # jobs. Take one second on SpringBoard alone. The daemon's
                    # log already records its request and the eventual reply.
                    options = ({"seconds": 1, "background": False} if kind == "springBoardFocus"
                               else {"background": not keyboard})
                    submitted.append((taken, {role: pool.submit(self.sample, pids[role], directory / "{}-{}.txt".format(
                        role, number), **options) for role in roles}))
                for taken, futures in submitted:
                    samples = {role: future.result() for role, future in futures.items()}
                    if kind in APP_STALLS:
                        taken["sample"] = samples["app"]
                    else:
                        taken["samples"] = samples
        except Exception as error:  # A capture never ends the step.
            record["error"] = "{}: {}".format(type(error).__name__, error)
        finally:
            if kind in ("ownGameQuery", "springBoardFocus") and not record.get("rounds"):
                self.release_query_slot(record)
            if notice is not None:
                record["keyboardSnapshot"] = notice.result()

    def probe(self, marker, earlier=None):
        """Sample backboardd for a second at normal priority, to learn what a
        cold read of the runtime's symbols costs on this runner; `earlier` is
        the record of the job's probe before it, if any."""
        self.probe_record = record = {"atUTC": utc_stamp(), "directory": "stacks/probe",
                                      "attempt": probe_attempt(earlier) + 1}
        if earlier is not None:
            record["earlierInThisJob"] = earlier
        try:
            marker.write_text(json.dumps({"startedAtUTC": record["atUTC"], "attempt": record["attempt"]}) + "\n")
        except OSError as error:
            record["markerError"] = str(error)
        self.probe_future = self.probe_pool.submit(self.run_probe, marker, record)
        return record

    def run_probe(self, marker, record):
        try:
            directory = self.output / "stacks" / "probe"
            directory.mkdir(parents=True)
            pids = record["pids"] = self.jobs(directory, record, PROBE_LAUNCHCTL_LIMIT_SECONDS)
            if self.watch_springboard_focus and "SpringBoard" in pids:
                self.springboard, record["springBoardIdentity"], _ = springboard_process(pids["SpringBoard"])
            if PROBE_ROLE not in pids:
                stopped = (record["launchctl"].get("error") or "").startswith("stopped")
                record.update(outcome="stopped" if stopped else "noProcess",
                              error=missing_jobs(record["launchctl"], (PROBE_ROLE,)))
                return
            sampled = self.sample(pids[PROBE_ROLE], directory / (PROBE_ROLE + ".txt"), 1,
                                  PROBE_SAMPLE_LIMIT_SECONDS, background=False)
            record["samples"] = {PROBE_ROLE: sampled}
            record["outcome"] = sample_outcome(sampled)
            if record["outcome"] != "callGraph":
                return
            if self.probe_read is not None:
                self.probe_read.set()
            # A second probe, sampled as a capture samples, shows whether a later read is fast.
            later = record["later"] = {"atUTC": utc_stamp()}
            later["sample"] = self.sample(pids[PROBE_ROLE], directory / (PROBE_ROLE + "-later.txt"), 1)
            later["outcome"] = sample_outcome(later["sample"])
        except Exception as error:  # A probe never ends the step.
            record.update(outcome="error", error="{}: {}".format(type(error).__name__, error))
        finally:
            try:
                marker.write_text(json.dumps({key: value for key, value in record.items()
                                              if key != "earlierInThisJob"}, indent=2) + "\n")
            except OSError as error:
                record["markerError"] = str(error)

    def finish(self, grace, stopped=lambda: False):
        """Give a capture still running up to `grace` seconds, or until
        `stopped()`, stop it, and return status.json's record of the captures."""
        until = time.monotonic() + grace
        for future in (self.future, self.keyboard_future, self.probe_future):
            while future is not None and not future.done() and not stopped():
                left = until - time.monotonic()
                if left <= 0:
                    break  # The stop below ends it.
                try:
                    future.result(timeout=min(0.2, left))
                except concurrent.futures.TimeoutError:
                    continue
                except Exception:
                    break
        with self.lock:
            self.stop.set()
        self.pool.shutdown(wait=True)
        self.probe_pool.shutdown(wait=True)
        for child, record in self.survivors:
            # Killed once more: whether it outlived the step is part of what it cost.
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
            record["stillRunningAtEnd"] = child.poll() is None
        return {"captures": self.records, "skipped": self.skipped, "skippedUntilProbeCallGraph": self.before_probe}


def wall_time(moment):
    """Epoch seconds of `moment`, a time.monotonic() reading."""
    return time.time() - (time.monotonic() - moment)


class StallWatch:
    """Follows XCTest's activity lines and asks for stacks when one stays quiet
    too long. Each app idle wait that does joins `idle_waits`, as {"test",
    "start", "end" (epoch seconds), "endedWith" (the line that ended it)}."""

    def __init__(self, request, scale=1, idle_waits=None, watch_own_game_queries=False, watch_keyboard_idle=None,
                 prepare_query_app=None, watch_springboard_focus=False):
        self.request = request
        self.watch_springboard_focus = watch_springboard_focus
        self.watch_own_game_queries = watch_own_game_queries
        self.prepare_query_app = prepare_query_app
        self.watch_keyboard_idle = watch_keyboard_idle
        self.keyboard_requested = False  # One dedicated capture per step, including a rerun.
        self.quiet = {kind: seconds * scale for kind, seconds in QUIET_SECONDS.items()}
        self.idle_waits = [] if idle_waits is None else idle_waits
        self.reset()

    def reset(self):
        self.test = self.test_started = self.activity = self.checkpoint = None
        self.query_app = None
        self.keyboard_armed = False

    def close(self, now, line=None):
        """End the current activity and any recorded idle wait, even when an attempt exits mid-test."""
        wait = (self.activity or {}).get("wait")
        self.activity = None
        if wait is not None and wait["end"] is None:
            wait.update(end=wall_time(now), endedWith=line)

    def feed(self, text, now):
        started = STARTED_TEST_CASE.search(text)
        activity = ACTIVITY.match(text)
        if started or ENDED_TEST_CASE.search(text):
            self.close(now, text.strip()[:200])
            self.reset()
            if started:
                self.test = "/".join(started.group(1, 2, 3))
                self.test_started = wall_time(now)
        elif activity:
            description = activity.group(1)
            # Changing orientation reports progress even while XCTest is
            # still asking SpringBoard which apps have focus (run 514).
            if (self.activity and self.activity["kind"] == "springBoardFocus"
                    and self.activity["description"].startswith(ORIENTATION_START)
                    and description.startswith(ORIENTATION_NOTES)):
                return
            # XCTest can retry while the app is still evaluating the first request.
            # Keep the original timer and pending capture only for that exact query.
            if (self.activity and self.activity["kind"] == "ownGameQuery"
                    and QUERY_RETRY.search(description)
                    and QUERY_RETRY.sub("", description) == self.activity["description"]):
                return
            self.close(now, description[:200])
            kind = {APP_IDLE_WAIT: "appIdleWait", SYNTHESIZE_EVENT: "touchConfirmation"}.get(description)
            if self.watch_springboard_focus and description.startswith((ORIENTATION_START, INTERRUPTION_CHECK)):
                kind = "springBoardFocus"
            self.activity = {"description": description, "since": now, "kind": kind, "asked": False}
            # A slow launch can use up the snapshot before Messages opens.
            if self.test and self.test == self.watch_keyboard_idle and PLAYER_SEARCH_FIELD in description:
                self.keyboard_armed = True
            if self.watch_own_game_queries and self.test == OWN_GAME_TEST:
                if description.startswith(("Launch " + TESTED_BUNDLES[0], "Terminate " + TESTED_BUNDLES[0])):
                    self.query_app = None
                elif (description.startswith(("Checking existence of ", "Find the "))
                      and not QUERY_RETRY.search(description)):
                    # At test start the previous test's app may still be alive.
                    if self.prepare_query_app and self.query_app is None:
                        self.query_app = self.prepare_query_app()
                    self.activity.update(kind="ownGameQuery", checkpoint=self.checkpoint)
        elif (self.activity or {}).get("kind") == "springBoardFocus" and ": error: -[" in text:
            self.close(now, text)
        elif self.watch_own_game_queries and self.test == OWN_GAME_TEST:
            checkpoint = OWN_GAME_CHECKPOINT.match(text)
            if (checkpoint or ": error: -[" in text) and (self.activity or {}).get("kind") == "ownGameQuery":
                self.close(now, text)
            if checkpoint:
                self.checkpoint = checkpoint.groupdict()

    def check(self, now):
        activity = self.activity
        if self.test is None or activity is None or activity["asked"]:
            return
        kind = activity["kind"]
        if kind and now - activity["since"] >= self.quiet[kind]:
            activity["asked"] = True
            if kind == "appIdleWait":
                activity["wait"] = {"test": self.test, "start": wall_time(activity["since"]), "end": None,
                                    "endedWith": None}
                if self.test == self.watch_keyboard_idle:
                    activity["wait"]["keyboardStart"] = self.test_started
                    if self.keyboard_armed and not self.keyboard_requested:
                        self.keyboard_requested = True
                        kind = "keyboardIdleWait"
                self.idle_waits.append(activity["wait"])
            # Use identity so even an identical query in a rerun cannot revive a pending sample.
            self.request(kind, self.test, activity["description"], now - activity["since"],
                         lambda: self.activity is activity, activity.get("checkpoint"),
                         self.query_app if kind == "ownGameQuery" else None)


class DropWatch:
    """Streams backboardd's category Common from the simulator and asks for
    stacks at the first drop of each burst; decides nothing."""

    def __init__(self, simulator, output, request, current_test):
        self.simulator, self.output, self.request, self.current_test = simulator, output, request, current_test
        self.stop, self.child, self.thread = threading.Event(), None, None
        self.lock = threading.Lock()  # finish() never misses a stream that starts as it stops the watch.
        # Each stream's start, first line and end: the watch is blind between them.
        self.record = {"predicate": DROP_WATCH_PREDICATE, "streams": 0, "droppedEventLines": 0, "bursts": 0,
                       "failedStreams": [], "streamTimes": []}

    def start(self):
        self.thread = threading.Thread(target=self.watch, daemon=True)
        self.thread.start()

    def lines(self, child):
        """The stream's lines as they come, until it ends or the watch stops,
        so a pipe that stays open never holds the watch past finish()."""
        source, pending = child.stdout.fileno(), b""
        with selectors.DefaultSelector() as selector:
            selector.register(source, selectors.EVENT_READ)
            while not self.stop.is_set():
                if not selector.select(0.2):
                    continue
                chunk = os.read(source, 65536)
                if not chunk:
                    break
                *complete, pending = (pending + chunk).split(b"\n")
                for line in complete:
                    yield line + b"\n"
        if pending:
            yield pending

    def watch(self):
        last_drop, failures = None, 0
        try:
            # Unbuffered, so the lines are on disk however the step ends.
            with open(self.output / "dropped-events-stream.ndjson", "ab", buffering=0) as log:
                while failures < DROP_WATCH_FAILURE_LIMIT:
                    with self.lock:
                        if self.stop.is_set():
                            break
                        started, times = time.monotonic(), {"startedAtUTC": utc_stamp()}
                        self.child = child = subprocess.Popen(
                            ["xcrun", "simctl", "spawn", self.simulator, "log", "stream", "--style", "ndjson",
                             "--timeout", str(DROP_WATCH_STREAM_SECONDS), "--predicate", DROP_WATCH_PREDICATE],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                            start_new_session=True)
                    self.record["streams"] += 1
                    self.record["streamTimes"].append(times)
                    try:
                        for raw in self.lines(child):
                            if "firstLineAtUTC" not in times:
                                times["firstLineAtUTC"] = utc_stamp()
                            log.write(raw)
                            if DROPPED_EVENTS.encode() not in raw:
                                continue
                            self.record["droppedEventLines"] += 1
                            now = time.monotonic()
                            if last_drop is None or now - last_drop > DROP_BURST_SECONDS:
                                self.record["bursts"] += 1
                                self.request("droppedEvents", self.current_test(), DROPPED_EVENTS, None,
                                             lambda: True)
                            last_drop = now
                    finally:  # A stream that fails ends too, and when the watch went blind is recorded.
                        times["endedAtUTC"] = utc_stamp()
                        stop_owned(child)
                        child.stdout.close()
                    if (child.returncode or time.monotonic() - started < 5) and not self.stop.is_set():
                        # A stream that fails, or ends at once, is tried again a little later, a few times.
                        failures += 1
                        self.record["failedStreams"].append({"exitCode": child.returncode,
                                                             "seconds": round(time.monotonic() - started, 1)})
                        self.stop.wait(min(30, 5 * failures))
        except Exception as error:  # The watch never ends the step.
            self.record["error"] = "{}: {}".format(type(error).__name__, error)

    def finish(self):
        """Stop the stream, and return status.json's record of the watch."""
        with self.lock:
            self.stop.set()
            child = self.child
        if child is not None:
            stop_owned(child)
        if self.thread is not None:
            self.thread.join(timeout=5)
            if self.thread.is_alive():
                self.record["stillRunningAtFinish"] = True
        return self.record



def host_ticks_per_second():
    """The host's mach timebase in ticks per second, which its simulators share, or None."""
    try:
        value = int(subprocess.run(["sysctl", "-n", "hw.tbfrequency"], stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL, timeout=5).stdout.decode().strip())
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    return value if value > 0 else None


def log_timestamp(text):
    """Epoch seconds of a `log --style ndjson` timestamp, such as 2026-12-05 07:39:32.483194+0000."""
    return datetime.strptime(text, "%Y-%m-%d %H:%M:%S.%f%z").timestamp()


def pace_entries(lines):
    """(stall signposts, RenderBox errors, counts) from `log show --signpost --style ndjson` lines.

    A stall is {"kind", "pid", "end" (epoch seconds), "ticks"}: its length in
    mach ticks, from its begin_time to its machTimestamp. log's own notes,
    such as "Filtering the log data using ..." and its closing count, are
    counted as notes; an entry that does not parse, as a line cut short, as
    unparsed; and a stall without a usable begin_time as noBeginTime.
    """
    stalls, renderbox = [], []
    counts = {"lines": 0, "notes": 0, "unparsed": 0, "noBeginTime": 0}
    for line in lines:
        counts["lines"] += 1
        if not line.strip():
            continue
        if not line.lstrip().startswith("{"):
            counts["notes"] += 1
            continue
        try:
            entry = json.loads(line)
            if not isinstance(entry, dict) or "eventType" not in entry:
                counts["notes"] += 1
                continue
            end = log_timestamp(entry["timestamp"])
        except (ValueError, KeyError, TypeError):
            counts["unparsed"] += 1
            continue
        pid = entry.get("processID")
        if entry["eventType"] == "signpostEvent":
            kind = PACE_SIGNPOSTS.get((entry.get("subsystem"), entry.get("category"), entry.get("signpostName")))
            if kind is None or entry.get("signpostType") != "event":
                continue
            begin = BEGIN_TIME.search(entry.get("eventMessage") or "")
            ticks = entry.get("machTimestamp")
            if begin is None or not isinstance(ticks, int) or int(begin.group(1)) > ticks:
                counts["noBeginTime"] += 1
                continue
            stalls.append({"kind": kind, "pid": pid, "end": end, "ticks": ticks - int(begin.group(1))})
        elif entry.get("subsystem") == "com.apple.renderbox":
            message = entry.get("eventMessage") or ""
            kind = next((name for name, prefix in RENDERBOX_KINDS if message.startswith(prefix)), "other")
            renderbox.append({"kind": kind, "pid": pid, "end": end})
    return stalls, renderbox, counts


def report_windows(attempts):
    """[{"test", "outcome", "start", "end"}], in epoch seconds and in order, for
    every test the attempts ran; a rerun's tests are labelled so. A test with
    no end line, as after a crash, runs to the next test's start or to the end
    of its attempt."""
    windows = []
    for number, attempt in enumerate(attempts):
        tests = [test for test in attempt.get("tests") or [] if test.get("startedAt") is not None]
        for index, test in enumerate(tests):
            if test.get("seconds") is not None:
                end = test["startedAt"] + test["seconds"]
            elif index + 1 < len(tests):
                end = tests[index + 1]["startedAt"]
            else:
                end = max(test["startedAt"], attempt.get("endedAt") or test["startedAt"])
            windows.append({"test": ("rerun " if number else "") + test["test"], "outcome": test.get("outcome"),
                            "start": test["startedAt"], "end": end})
    return sorted(windows, key=lambda window: window["start"])


def assign_to_windows(events, windows, margin=WINDOW_MARGIN_SECONDS):
    """({window index: [events]}, [events in no window]), each event placed by
    its end: in the window that holds it, else in the nearer window within
    `margin` seconds, else in none."""
    starts = [window["start"] for window in windows]
    found, outside = {}, []
    for event in events:
        moment = event["end"]
        index = bisect.bisect_right(starts, moment) - 1
        if index >= 0 and moment <= windows[index]["end"]:
            found.setdefault(index, []).append(event)
            continue
        near = []
        if index >= 0 and moment - windows[index]["end"] <= margin:
            near.append((moment - windows[index]["end"], index))
        if index + 1 < len(windows) and starts[index + 1] - moment <= margin:
            near.append((starts[index + 1] - moment, index + 1))
        if near:
            found.setdefault(min(near)[1], []).append(event)
        else:
            outside.append(event)
    return found, outside


def stall_summary(seconds):
    rounded = lambda value: None if value is None else round(value, 3)
    return {"n": len(seconds), "p50": rounded(percentile(seconds, 0.5)), "p90": rounded(percentile(seconds, 0.9)),
            "max": rounded(max(seconds)) if seconds else None,
            "atLeast250ms": sum(value >= 0.25 for value in seconds), "totalSeconds": round(sum(seconds), 3)}


def pace_report(stalls, renderbox, windows, ticks_per_second):
    """status.json's pace: for each test and for the step, the n, p50, p90 and
    max of its update-sequence stalls, of its commit stalls and of its
    launches' first commits, and its RenderBox errors."""
    first_commits = {}
    for stall in stalls:
        stall["seconds"] = stall["ticks"] / ticks_per_second
        if stall["kind"] == "commit" and (stall["pid"] not in first_commits
                                          or stall["end"] < first_commits[stall["pid"]]["end"]):
            first_commits[stall["pid"]] = stall
    for stall in first_commits.values():
        stall["kind"] = "launchCommit"
    by_test, outside = assign_to_windows(stalls, windows)
    errors_by_test, _ = assign_to_windows(renderbox, windows)
    tests = []
    for index, window in enumerate(windows):
        mine = by_test.get(index, [])
        record = {"test": window["test"], "outcome": window["outcome"]}
        for kind in ("updateSequence", "commit"):
            record[kind] = stall_summary([stall["seconds"] for stall in mine if stall["kind"] == kind])
        record["launchCommits"] = [round(stall["seconds"], 3) for stall in sorted(mine, key=lambda s: s["end"])
                                   if stall["kind"] == "launchCommit"]
        if mine:
            longest = max(mine, key=lambda stall: stall["seconds"])
            record["longest"] = {"kind": longest["kind"], "seconds": round(longest["seconds"], 3),
                                 "endUTC": utc_stamp(longest["end"])}
            # At most 15.4 s in tests whose signposts were intact, 92 s in a
            # passing test inside a 232-s loss of every process's signposts,
            # and 154 s in the Zen test's hang. In the 347 passing tests whose
            # step log the first hosted run read whole, it reached 35.0 s.
            record["lastStallBeforeEndSeconds"] = round(window["end"] - max(stall["end"] for stall in mine), 3)
        elif window["outcome"] != "skipped":
            # Lost signposts or no app running, never a smooth test: each test
            # whose window the log covered had at least 15 stalls.
            record["noStallSignposts"] = True
        errors = {}
        for line in errors_by_test.get(index, []):
            errors[line["kind"]] = errors.get(line["kind"], 0) + 1
        if errors:
            record["renderboxErrors"] = errors
        tests.append(record)
    inside = [stall for found in by_test.values() for stall in found]
    outside_by_pid = {}
    for stall in outside:
        outside_by_pid.setdefault(str(stall["pid"]), []).append(stall["end"])
    return {"ticksPerSecond": ticks_per_second, "stallSignposts": len(stalls), "renderboxErrors": len(renderbox),
            "outsideTests": {pid: {"stalls": len(ends), "firstUTC": utc_stamp(min(ends)), "lastUTC": utc_stamp(max(ends))}
                             for pid, ends in sorted(outside_by_pid.items())},
            "step": {kind: stall_summary([stall["seconds"] for stall in inside if stall["kind"] == kind])
                     for kind in ("updateSequence", "commit", "launchCommit")},
            "tests": tests}


def holding_windows(events, windows):
    """{id(event): the window that holds its "end"} for those of `events` that fall in one."""
    by_index, _ = assign_to_windows(events, windows, margin=0)
    return {id(event): windows[index] for index, found in by_index.items() for event in found}


def tick_minute(when):
    """The minute a tick at `when` stands for, in minutes since the epoch:
    the one before it, or the next when it comes in a minute's last second."""
    return math.floor((when + 1) / 60)


def tick_lateness(when):
    """Seconds past the minute; a moment in a minute's last second is early, and negative."""
    return when - 60 * tick_minute(when)


def minute_ticks(entries, windows):
    """status.json's record of SpringBoard's minute ticks in `entries`: which
    line, how many, the latest one, each one over LATE_MINUTE_SECONDS late,
    and each run of minutes no tick stood for, with the test whose window
    holds the late tick or the first minute missed."""
    line = MINUTE_CALLBACK
    ticks = [when for when, message in entries if message == MINUTE_CALLBACK]
    if not ticks:
        line = MINUTE_TICK_WITHOUT_CALLBACK
        ticks = [when for when, message in entries if message == MINUTE_TICK_WITHOUT_CALLBACK]
    if not ticks:
        return {"line": None, "ticks": 0}
    late = [{"end": when} for when in ticks if tick_lateness(when) > LATE_MINUTE_SECONDS]
    missed = [{"end": 60 * (tick_minute(earlier) + 1), "after": earlier, "next": later,
               "minutes": tick_minute(later) - tick_minute(earlier) - 1}
              for earlier, later in zip(ticks, ticks[1:]) if tick_minute(later) - tick_minute(earlier) > 1]
    holders = holding_windows(late + missed, windows)
    held = lambda event, key: holders.get(id(event), {}).get(key)
    return {"line": line, "ticks": len(ticks), "firstAtUTC": utc_stamp(ticks[0]), "lastAtUTC": utc_stamp(ticks[-1]),
            "maxLateSeconds": round(max(tick_lateness(when) for when in ticks), 3),
            "late": [{"atUTC": utc_stamp(tick["end"]), "lateSeconds": round(tick_lateness(tick["end"]), 3),
                      "test": held(tick, "test"), "outcome": held(tick, "outcome")} for tick in late],
            "longestGapSeconds": round(max(later - earlier for earlier, later in zip(ticks, ticks[1:])), 3)
                                 if len(ticks) > 1 else None,
            "missedMinutes": [{"firstMissedUTC": utc_stamp(run["end"]), "minutes": run["minutes"],
                               "tickBeforeUTC": utc_stamp(run["after"]), "tickAfterUTC": utc_stamp(run["next"]),
                               "test": held(run, "test"), "outcome": held(run, "outcome")} for run in missed]}


def step_touches(sessions, windows):
    """status.json's record of every touch in the step: how many attached,
    went down, dropped events or kept a latent destination, and each touch
    that did either, or was cancelled still touching, with the test it
    attached in. Drops alone are no fault: in the first hosted run a slow drag
    of a passing test dropped 12 events and kept no latent destination."""
    notable = [session for session in sessions
               if session["drops"] or session["latentContexts"] or session["stillTouching"]]
    events = [{"end": session["attached"]} for session in notable[:TOUCHES_LISTED]]
    holders = holding_windows(events, windows)
    listed = [dict(session_record(session), test=holders.get(id(event), {}).get("test"),
                   outcome=holders.get(id(event), {}).get("outcome"))
              for session, event in zip(notable, events)]
    return {"touches": len(sessions), "wentDown": sum(session["down"] is not None for session in sessions),
            "withDrops": sum(bool(session["drops"]) for session in sessions),
            "withLatentDestination": sum(bool(session["latentContexts"]) for session in sessions),
            "dropsAndLatentInOneTouch": sum(bool(session["drops"] and session["latentContexts"])
                                            for session in sessions),
            "listed": listed, "notListed": max(0, len(notable) - TOUCHES_LISTED)}


def touch_silences(times, sessions, begin, end):
    """SpringBoard's longest silence inside each touch that attached between
    `begin` and `end` and went down: the longest gap among its attach, the
    SpringBoard lines (sorted epoch `times`) until its cancel, and the cancel.
    Longest first."""
    found = []
    for session in sessions:
        if session["down"] is None or session["cancelled"] is None or not begin <= session["attached"] <= end:
            continue
        low = bisect.bisect_left(times, session["attached"])
        high = bisect.bisect_right(times, session["cancelled"])
        points = [session["attached"]] + times[low:high] + [session["cancelled"]]
        found.append({"attachedAtUTC": utc_stamp(session["attached"]),
                      "touchSeconds": round(session["cancelled"] - session["attached"], 3),
                      "springBoardLines": high - low,
                      "longestSilenceSeconds": round(max(b - a for a, b in zip(points, points[1:])), 3),
                      "droppedEvents": len(session["drops"]), "latentContexts": session["latentContexts"]})
    found.sort(key=lambda touch: -touch["longestSilenceSeconds"])
    return found


def report_limit(seconds, left):
    """How long a read of `seconds` of log may take, inside the `left` seconds of the step's margin."""
    return min(left, max(REPORT_QUERY_LIMIT_SECONDS, REPORT_SECONDS_PER_LOG_SECOND * seconds))


def discard(path):
    try:
        path.unlink()
    except OSError:
        pass


def last_entry_time(path, tail=1024 * 1024):
    """Epoch seconds of the last whole entry in a `log --style ndjson` file, or None; never raises."""
    try:
        with open(path, "rb") as stream:
            size = stream.seek(0, os.SEEK_END)
            stream.seek(max(0, size - tail))
            lines = stream.read().split(b"\n")
    except OSError:
        return None
    for raw in reversed(lines[1:] if size > tail else lines):  # A tail's first line may start mid-entry.
        try:
            return log_timestamp(json.loads(raw)["timestamp"])
        except (ValueError, KeyError, TypeError):
            continue  # A line cut short, log's closing count or one of its notes.
    return None


def read_window(simulator, begin, until, predicate, path, left, stopped, *, require_complete=False):
    """One bounded read of the simulator's log from `begin` to `until`, epoch
    seconds, into `path`: (its entries, the query's record, and why it gave
    none, or None); never raises."""
    query = collect(["xcrun", "simctl", "spawn", simulator, "log", "show", "--start", "@{}".format(int(begin)),
                     "--end", "@{}".format(int(until) + 1), "--style", "ndjson", "--predicate", predicate],
                    path, report_limit(until - begin, left), stopped)
    if query.get("exitCode") != 0 or "error" in query:
        return [], query, query.get("error") or "simctl spawn exited {}".format(query.get("exitCode"))
    try:
        query["bytes"] = path.stat().st_size
        with open(path, errors="replace") as stream:
            if require_complete:
                # A missing line could hide a dropped event or a gesture update.
                lines = stream.readlines()
                entries = touch_log_entries(lines)
                if not lines or json.loads(lines[-1]) != {"count": len(entries), "finished": 1}:
                    return [], query, "incomplete simulator log"
                return entries, query, None
            return touch_log_entries(stream), query, None
    except (OSError, ValueError) as error:
        return [], query, str(error)


def springboard_silences(simulator, windows, sessions, output, budget, stopped):
    """{test: record} of SpringBoard's longest silences inside the touches of
    each failed test in which a touch went down, from one bounded read of
    SpringBoard's own lines per test; never raises. `sessions` are the step's
    touches, or None when the read of the step's log was cut at its limit:
    each failed test's touches are then read first, from its own window, and
    their lines kept (`touchLog`).
    `budget()` gives the seconds left for reads. SpringBoard's lines stay on
    disk only beside a silence of SPRINGBOARD_SILENCE_KEPT_SECONDS or more."""
    found, reads, touch_reads = {}, 0, 0

    def unread(done, limit_reason):
        """Why a read cannot be made, or None."""
        left = budget()
        if stopped():
            return "stopped with the step"
        if done >= SPRINGBOARD_READS:
            return limit_reason
        if left < REPORT_MINIMUM_SECONDS:
            return "only {:.0f} s remained of the step's margin".format(max(0, left))
        return None

    for number, window in enumerate(windows, 1):
        if window["outcome"] not in ("failed", None):
            continue
        begin, until = max(window["start"] - 2, window["end"] - SPRINGBOARD_LOG_SECONDS), window["end"] + 2
        mine, record = sessions, {}
        if mine is None:
            reason = unread(touch_reads, "only the first {} failed tests' touches are read".format(SPRINGBOARD_READS))
            if reason:
                found[window["test"]] = {"notRead": reason}
                continue
            touch_reads += 1
            path = output / "touch-log-{}.ndjson".format(number)
            entries, record["touchQuery"], failure = read_window(simulator, begin, until, TOUCH_LOG_PREDICATE, path,
                                                                budget(), stopped)
            if failure:
                discard(path)
                found[window["test"]] = dict(record, notRead="its touches were not read: " + failure)
                continue
            record["touchLog"] = path.name
            mine = touch_sessions(entries)
        if not touch_silences([], mine, begin, until):
            if record:
                found[window["test"]] = dict(record, touches=0)
            continue  # No touch went down in the test, so there is no silence to measure.
        reason = unread(reads, "only the first {} such tests are read".format(SPRINGBOARD_READS))
        if reason:
            found[window["test"]] = dict(record, notRead=reason)
            continue
        reads += 1
        path = output / "springboard-log-{}.ndjson".format(number)
        entries, record["query"], failure = read_window(simulator, begin, until, SPRINGBOARD_LOG_PREDICATE, path,
                                                        budget(), stopped)
        found[window["test"]] = record
        if failure:
            record["notRead"] = failure
            discard(path)
            continue
        times = sorted(when for when, _ in entries)
        touches = touch_silences(times, mine, begin, until)
        record.update(lines=len(times), touches=len(touches), longest=touches[:TOUCH_SILENCES_LISTED])
        if touches and touches[0]["longestSilenceSeconds"] >= SPRINGBOARD_SILENCE_KEPT_SECONDS:
            record["log"] = path.name
        else:
            discard(path)
    return found


def idle_replies(entries):
    """XCTest's idle requests and replies of each kind in `touch_log_entries`,
    counted, and the first request for animations idle that no reply followed."""
    counts = dict.fromkeys((name for name, _ in XCTEST_IDLE_LINES), 0)
    unanswered = None
    for when, message in entries:
        name = next((name for name, prefix in XCTEST_IDLE_LINES if message.startswith(prefix)), None)
        if name is None:
            continue
        counts[name] += 1
        if name == "animationsIdleRequests" and unanswered is None:
            unanswered = when
        elif name == "animationsIdleReplies":
            unanswered = None
    return {"lines": len(entries), "counts": counts,
            "animationsUnansweredSinceUTC": None if unanswered is None else utc_stamp(unanswered)}


def idle_wait_logs(simulator, waits, output, budget, stopped, keep):
    """status.json's record of XCTest's own idle requests and replies in the
    app over each idle wait that stayed quiet. Read each keyboard attempt
    once, then the longest remaining waits, up to IDLE_WAIT_READS reads.
    The lines stay on disk when keep is true or for the keyboard trace."""
    # Only waits with known ends. One keyboard attempt may stall several times.
    keyboard, ordinary = {}, []
    for wait in waits:
        if wait["end"] is None:
            continue
        if "keyboardStart" in wait:
            keyboard.setdefault(wait["keyboardStart"], []).append(wait)
        else:
            ordinary.append(wait)
    groups = list(keyboard.values())[:IDLE_WAIT_READS]
    longest = sorted(ordinary, key=lambda w: w["start"] - w["end"])[:IDLE_WAIT_READS - len(groups)]
    groups.extend([wait] for wait in sorted(longest, key=lambda w: w["start"]))
    records = []
    for number, group in enumerate(groups, 1):
        first = group[0]
        trace = first.get("keyboardStart")
        query = None
        left = budget()
        if stopped():
            failure = "stopped with the step"
        elif left < REPORT_MINIMUM_SECONDS:
            failure = "only {:.0f} s remained of the step's margin".format(max(0, left))
        else:
            path = output / "xctest-idle-log-{}.ndjson".format(number)
            begin, until, predicate = first["start"] - 1, group[-1]["end"] + 1, XCTEST_IDLE_PREDICATE
            if trace is not None:
                # Keep the whole lead-up and allow for late delivery of the notice.
                begin, until, predicate = trace - 1, until + KEYBOARD_NOTICE_SECONDS, KEYBOARD_PREDICATE
            entries, query, failure = read_window(simulator, begin, until, predicate, path, left, stopped)
            if failure or not (keep or trace is not None):
                discard(path)
        for wait in group:
            record = {"test": wait["test"], "startUTC": utc_stamp(wait["start"]), "endUTC": utc_stamp(wait["end"]),
                      "seconds": round(wait["end"] - wait["start"], 1), "endedWith": wait["endedWith"]}
            if trace is not None:
                record["keyboardTraceStartUTC"] = utc_stamp(trace)
            if wait is first and query is not None:
                record["query"] = query
            if failure:
                record["notRead"] = failure
            else:
                # Match each wait separately, allowing for console lag.
                window = entries if trace is None else [
                    (t, msg) for t, msg in entries if wait["start"] - 1 <= t <= wait["end"]]
                record.update(idle_replies(window))
                if keep or trace is not None:
                    record["log"] = path.name
            records.append(record)
    return {"waits": len(waits), "longest": records}


def read_step_log(simulator, since, windows, output, limit, stopped):
    """(status.json's stepLog, the step's touches): the simulator's log since
    `since`, read once: the app's pace, SpringBoard's minute ticks, every touch
    and the corrections of XCTest's animation count; never raises. A read cut
    at its limit records its size and its last whole entry, which shows how far
    it got."""
    seconds, begun = time.time() - since, utc_stamp()
    predicate = STEP_LOG_PREDICATE
    if any("/MessagesNavigationUITests/" in window["test"] and window["outcome"] == "failed"
           for window in windows):
        predicate += " OR (" + MESSAGES_SEARCH_PREDICATE + ")"
    command = ["xcrun", "simctl", "spawn", simulator, "log", "show", "--start", "@{}".format(int(since)),
               "--signpost", "--style", "ndjson", "--predicate", predicate]
    query = collect(command, output, limit, stopped)
    query.update(startedAtUTC=begun, limitSeconds=round(limit, 1), logSeconds=round(seconds, 1))
    record = {"query": query}
    if query.get("exitCode") != 0 or "error" in query:
        record["notRead"] = query.get("error") or "simctl spawn exited {}".format(query.get("exitCode"))
        if (query.get("error") or "").startswith("timed out"):
            try:
                query["bytes"] = output.stat().st_size
            except OSError:
                pass
            last = last_entry_time(output)
            if last is not None:
                record.update(lastEntryUTC=utc_stamp(last), readThroughSeconds=round(last - since, 1))
        return record, []
    try:
        query["bytes"] = output.stat().st_size
        with open(output, errors="replace") as stream:
            lines = stream.readlines()
    except OSError as error:
        record["notRead"] = str(error)
        return record, []
    stalls, renderbox, record["counts"] = pace_entries(lines)
    entries = touch_log_entries(lines)
    sessions = touch_sessions(entries)
    record["pace"] = pace_report(stalls, renderbox, windows, host_ticks_per_second() or FALLBACK_TICKS_PER_SECOND)
    record["springBoardMinuteTicks"] = minute_ticks(entries, windows)
    record["touches"] = step_touches(sessions, windows)
    record["animationCount"] = {name: sum(message.startswith(line) for _, message in entries)
                                for name, line in ANIMATION_COUNT_LINES}
    return record, sessions


def sole_dismissal(summary):
    """The only test a late release could explain, before reading the console and log."""
    failures = summary.get("testFailures") or []
    if summary.get("failedTests") == 1 and len(failures) == 1:
        test = selector_of(failures[0])
        if test in DISMISSAL_LINKS and failures[0].get("failureText") == DISMISSAL_FAILURE:
            return test
    return None


def dismissal_window(lines, test):
    """Read the final outside tap's times from XCTest, independent of console buffering."""
    current = start = window = None
    activities = []
    for line in lines:
        started = STARTED_TEST_CASE.search(line)
        if started:
            current = "/".join(started.group(1, 2, 3))
            start = window = None
            activities.clear()
        elif current != test:
            continue
        elif ENDED_TEST_CASE.search(line):
            failed = FAILED_TEST_CASE.search(line)
            if (failed and "/".join(failed.group(1, 2, 3)) == test
                    and window and window[-1] <= start + float(failed[4])):
                return window
            return None
        elif ": error:" in line:
            error = TEST_ERROR.fullmatch(line.rstrip())
            if (window or not error or "/".join(error.group(1, 2, 3)) != test
                    or error[4] != DISMISSAL_FAILURE or start is None):
                return None
            # A second opening supersedes the first. Only polls may follow the tap.
            n = len(DISMISSAL_TAP)
            if (len(activities) <= n or tuple(name for _, name in activities[:n]) != DISMISSAL_TAP
                    or any(name != "Checking existence of `Popover (First Match)`" for _, name in activities[n:])):
                return None
            begin, idle, end = (start + activities[i][0] for i in (n - 2, n - 1, -1))
            if not begin < idle <= end:
                return None
            window = begin, idle, end
        elif not window:
            clock = START_TEST_AT.search(line)
            if clock:
                start = local_seconds(clock[1])
            activity = TIMED_ACTIVITY.match(line)
            if activity:
                if activity[2] == DISMISSAL_TAP[0]:
                    activities.clear()
                activities.append((float(activity[1]), activity[2]))
    return None


def dismissal_dispatch(entries, begin, idle, end):
    """Identify a lifted tap whose app window remained a gesture destination at detach."""
    # read_window rounds out to whole seconds. Exclude gestures beyond the tap and polls.
    events = [(when, message) for when, message in entries if begin <= when <= end]
    # One attach, two contact changes, one detach, one cancellation and two
    # dispatches per window. Reject extra input, drops and gesture state changes.
    if len(events) != 9:
        return None
    sessions = touch_sessions(events)
    contacts = {message.split()[1] for _, message in events if CONTACT_PRESENCE.match(message)}
    if len(sessions) != 1 or len(contacts) != 1:
        return None
    touch = sessions[0]
    down, lift, cancel = touch["down"], touch["lifted"], touch["cancelled"]
    if None in (down, lift, cancel) or touch["stillTouching"] or touch["drops"]:
        return None
    app, springboard = [], []
    detach = None
    for when, message in events:
        detached = TOUCH_DETACHED.match(message)
        if detached and "0x" + detached[1].lower() == touch["sender"]:
            detach = when
        dispatch = WINDOW_DISPATCH.match(message)
        if dispatch:
            sends = app if dispatch[1] == "UIWindow" else springboard
            sends.append((when, dispatch[2]))
    if detach is None or len(app) != 2 or len(springboard) != 2:
        return None
    (app_down, context), (app_up, released) = app
    (sb_down, system), (sb_up, system_released) = springboard
    if context != released or touch["latentContexts"] != [context] or system != system_released:
        return None
    # In 455 even SpringBoard's first dispatch came after detach.
    if not (touch["attached"] <= down <= app_down < lift <= app_up < detach <= cancel <= idle
            and down <= sb_down < sb_up and detach < sb_up):
        return None
    return dict(session_record(touch), detachedAtUTC=utc_stamp(detach),
                appDownAtUTC=utc_stamp(app_down), appUpAtUTC=utc_stamp(app_up),
                springBoardDownAtUTC=utc_stamp(sb_down), springBoardUpAtUTC=utc_stamp(sb_up),
                springBoardUpAfterLiftMS=round((sb_up - lift) * 1000))


def demo_dismissal_logs(simulator, attempts, output, budget, stopped, previous=None):
    """Read each failed link's outside tap once, preserving earlier evidence on a rerun."""
    found = dict(previous or {})
    for attempt, prefix in zip(attempts, ("", "rerun-")):
        failures = {}
        for failure in attempt.get("failures", []):
            test = (failure.get("target") or "") + "/" + (failure.get("test") or "").removesuffix("()")
            if test in DISMISSAL_LINKS:
                failures.setdefault(test, []).append(failure.get("failure"))
        for test, messages in failures.items():
            if messages != [DISMISSAL_FAILURE]:
                continue
            name = ("rerun " if prefix else "") + test
            if name in found:
                continue
            try:
                with (output / (prefix + "console.log")).open(errors="replace") as lines:
                    window = dismissal_window(lines, test)
            except OSError as error:
                found[name] = {"notRead": str(error)}
                continue
            if not window:
                continue
            begin, idle, end = window
            record = {"synthesisAtUTC": utc_stamp(begin), "idleWaitAtUTC": utc_stamp(idle),
                      "lastPollAtUTC": utc_stamp(end)}
            found[name] = record
            left = budget()
            if stopped() or left < REPORT_MINIMUM_SECONDS:
                record["notRead"] = "stopped or too little time left in the step's margin"
                continue
            path = output / "demo-dismissal-{}.ndjson".format(len(found))
            entries, record["query"], error = read_window(
                simulator, begin, end, DISMISSAL_LOG_PREDICATE, path, left, stopped, require_complete=True)
            if error:
                record["notRead"] = error
                discard(path)
                continue
            record["log"] = path.name
            late = dismissal_dispatch(entries, *window)
            if late:
                record["lateRelease"] = late
                annotate("warning", "Late popover release",
                         "In {} SpringBoard dispatched the release {} ms after lift. The virtual touchscreen had "
                         "already detached with Surround still a gesture destination. See {}.".format(
                             name, late["springBoardUpAfterLiftMS"], path.name))
    return found


def step_reports(supervisor, args, status, output, failed, idle_waits=()):
    """Read what the simulator's log says of the step once its outcome is
    final: the app's pace, SpringBoard's minute ticks, the step's touches and
    the corrections of XCTest's animation count, XCTest's idle requests and
    replies over its long idle waits, and, when the step failed, SpringBoard's
    silences and any dismissal dispatches not already read for a rerun. It
    decides nothing. Each read may take report_limit(), and all end by
    REPORT_MARGIN_SECONDS past the deadline and stop at a signal; the simulator
    is not booted for them. A failed step keeps its lines. A keyboard attempt
    with prolonged waits keeps its trace even on success."""
    attempts = status["attempts"]
    step = status.setdefault("stepLog", {})
    stopped = lambda: bool(supervisor.external_signals)
    budget = lambda: supervisor.remaining() + REPORT_MARGIN_SECONDS
    left = budget()
    if not attempts or attempts[0].get("startedAt") is None:
        step["notRead"] = "no attempt ran"
    elif left < REPORT_MINIMUM_SECONDS:
        step["notRead"] = "only {:.0f} s remained of the step's margin".format(max(0, left))
    else:
        since = attempts[0]["startedAt"] - 2
        windows = report_windows(attempts)
        path = output / "simulator-step-log.ndjson"
        report, sessions = read_step_log(args.simulator, since, windows, path,
                                         report_limit(time.time() - since, left), stopped)
        step.update(report)
        # A read cut at its limit leaves the failed tests' touches to reads of their own windows; a
        # simulator that is not booted or a signal leaves nothing to read.
        timed_out = (step.get("notRead") or "").startswith("timed out")
        if failed and ("notRead" not in step or timed_out):
            step["springBoardSilences"] = springboard_silences(
                args.simulator, windows, None if timed_out else sessions, output, budget, stopped)
        if not failed:
            discard(path)
    status["idleWaits"] = idle_wait_logs(args.simulator, idle_waits, output, budget, stopped, keep=failed)
    if failed:
        dismissals = demo_dismissal_logs(args.simulator, attempts, output, budget, stopped, step.get("demoDismissals"))
        if dismissals:
            step["demoDismissals"] = dismissals



def unfinished_test(test, start):
    """An attempt's record of a test that printed no end line."""
    return {"test": test, "outcome": None, "seconds": None, "startedAt": None if start is None else round(start, 3)}


class Supervisor:
    def __init__(self, args):
        self.args = args
        self.started = time.monotonic()
        self.deadline = self.started + args.deadline_seconds
        self.external_signals = []
        self.watch = None  # A StallWatch, which only asks for stacks.
        self.watch_error = None

    def watch_console(self, method, *arguments):
        """Pass the console's news to the stall watch; a failure there only
        ends the watch, and an idle wait under way ends with it."""
        if self.watch is None:
            return
        try:
            getattr(self.watch, method)(*arguments)
        except Exception as error:
            watch, self.watch, self.watch_error = self.watch, None, "{}: {}".format(type(error).__name__, error)
            try:
                watch.close(time.monotonic(), "the stall watch failed")
            except Exception:
                pass

    def remaining(self):
        return self.deadline - time.monotonic()

    def on_signal(self, signum, _frame):
        # The run loop turns each one into the next stop stage.
        self.external_signals.append(signum)

    def screenshot(self, path):
        def capture():
            try:
                subprocess.run(["xcrun", "simctl", "io", self.args.simulator, "screenshot", str(path)],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)
            except (OSError, subprocess.SubprocessError):
                pass
        thread = threading.Thread(target=capture, daemon=True)
        thread.start()
        return thread

    def run(self, command, console_path, screenshot_path):
        """Run one xcodebuild, mirroring its output; stop it at the shared deadline."""
        result = {"command": command, "exitCode": None, "stoppedAtDeadline": False,
                  "signalsSent": [], "externalSignal": None,
                  "consoleMarkers": dict.fromkeys(CONSOLE_MARKERS, 0), "failedTestSeconds": {},
                  "failedTestStarts": {}, "appNotIdle": {}, "tests": [], "startedAt": round(time.time(), 3)}
        started = time.monotonic()
        if self.external_signals:
            result["externalSignal"] = self.external_signals[0]
            return result
        self.watch_console("reset")
        pending = b""
        stage, stage_started, exited_at = 0, None, None
        handled_signals = 0
        stdout_held = False
        capture = None
        current_test = idle_wait = test_start = None
        mirror = True
        with open(console_path, "wb", buffering=0) as console:
            child = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     bufsize=0, start_new_session=True)
            try:
                with selectors.DefaultSelector() as selector:
                    selector.register(child.stdout, selectors.EVENT_READ)
                    while selector.get_map() or child.poll() is None:
                        now = time.monotonic()
                        if child.poll() is not None:
                            if exited_at is None:
                                exited_at = now
                            elif now - exited_at >= 2:
                                stdout_held = True  # A descendant outlived xcodebuild.
                                break
                        elif len(self.external_signals) > handled_signals and stage < 3:
                            handled_signals += 1
                            stage, stage_started = self.stop(child, stage + 1, result), now
                        elif stage == 0 and now >= self.deadline:
                            result["stoppedAtDeadline"] = True
                            print("\n[SurroundCI] The {:.0f}-minute deadline passed; interrupting xcodebuild so it "
                                  "can write its result bundle.".format(self.args.deadline_seconds / 60),
                                  file=sys.stderr, flush=True)
                            capture = self.screenshot(screenshot_path)
                            stage, stage_started = self.stop(child, 1, result), now
                        elif stage == 1 and now - stage_started >= self.args.interrupt_grace_seconds:
                            stage, stage_started = self.stop(child, 2, result), now
                        elif stage == 2 and now - stage_started >= self.args.terminate_grace_seconds:
                            stage, stage_started = self.stop(child, 3, result), now
                        for key, _ in selector.select(0.1):
                            data = os.read(key.fd, 65536)
                            if not data:
                                selector.unregister(key.fileobj)
                                continue
                            console.write(data)
                            if mirror:
                                try:
                                    sys.stdout.buffer.write(data)
                                    sys.stdout.buffer.flush()
                                except BrokenPipeError:
                                    mirror = False
                            pending += data
                            while b"\n" in pending:
                                line, pending = pending.split(b"\n", 1)
                                text = line.decode("utf-8", errors="replace")
                                self.watch_console("feed", text, time.monotonic())
                                for name, marker in CONSOLE_MARKERS.items():
                                    if marker in text:
                                        result["consoleMarkers"][name] += 1
                                test_started = STARTED_TEST_CASE.search(text)
                                if test_started:
                                    if current_test is not None:
                                        # The test before it printed no end line, as after a crash.
                                        result["tests"].append(unfinished_test(current_test, test_start))
                                    current_test, idle_wait = "/".join(test_started.group(1, 2, 3)), None
                                    # Until XCTest prints its own time, which a pipe does not delay.
                                    test_start = time.time()
                                start_printed = START_TEST_AT.search(text)
                                if start_printed and current_test:
                                    test_start = local_seconds(start_printed.group(1)) or test_start
                                wait = WAIT_FOR_IDLE.search(text)
                                if wait:
                                    idle_wait = wait.group(1)
                                    if idle_wait == TESTED_BUNDLES[0] and current_test:
                                        result["appNotIdle"].pop(current_test, None)
                                marker = next((marker for marker in APP_NOT_IDLE if marker in text), None)
                                if marker and current_test and idle_wait == TESTED_BUNDLES[0]:
                                    result["appNotIdle"][current_test] = marker
                                failed = FAILED_TEST_CASE.search(text)
                                if failed:
                                    name = "/".join(failed.group(1, 2, 3))
                                    result["failedTestSeconds"][name] = float(failed.group(4))
                                    if name == current_test and test_start is not None:
                                        result["failedTestStarts"][name] = round(test_start, 3)
                                ended = TEST_CASE_RESULT.search(text)
                                if ended:
                                    name = "/".join(ended.group(1, 2, 3))
                                    result["tests"].append({
                                        "test": name, "outcome": ended.group(4), "seconds": float(ended.group(5)),
                                        "startedAt": round(test_start, 3)
                                        if name == current_test and test_start is not None else None})
                                if ENDED_TEST_CASE.search(text):
                                    current_test = test_start = None
                            pending = pending[-1024 * 1024:]
                        self.watch_console("check", time.monotonic())
            finally:
                if child.poll() is None:  # Only an exception can leave the loop early.
                    self.stop(child, 3, result)
                    child.wait()
                if stage or stdout_held:
                    # Nothing in xcodebuild's group outlives a stop or a held stdout.
                    self.kill_group(child.pid)
                child.stdout.close()
        self.watch_console("close", time.monotonic())  # An idle wait under way ends with the attempt.
        if capture is not None:
            capture.join(timeout=20)
        if current_test is not None:
            result["tests"].append(unfinished_test(current_test, test_start))
        result["endedAt"] = round(time.time(), 3)
        code = child.returncode
        result["exitCode"] = 128 - code if code is not None and code < 0 else code
        if self.external_signals:
            result["externalSignal"] = self.external_signals[0]
        result["elapsedSeconds"] = round(time.monotonic() - started, 1)
        return result

    def stop(self, child, stage, result):
        """Escalate SIGINT, SIGTERM, then SIGKILL to xcodebuild's process group.

        Signal the group as Ctrl-C would. Interrupted alone mid-test, xcodebuild
        waited on its app-launch workers and never wrote Info.plist; with its
        group interrupted it saved a readable bundle within a minute.
        """
        signum = {1: signal.SIGINT, 2: signal.SIGTERM, 3: signal.SIGKILL}[stage]
        try:
            os.killpg(child.pid, signum)
            result["signalsSent"].append(signal.Signals(signum).name)
        except (ProcessLookupError, PermissionError):
            pass  # The group is gone, or holds only an exited xcodebuild.
        return stage

    @staticmethod
    def kill_group(pgid):
        try:
            os.killpg(pgid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass


def bounded_tool(command, output, timeout):
    started = time.monotonic()
    try:
        with open(output, "wb") as stream:
            completed = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
        record = {"command": command, "exitCode": completed.returncode}
    except (OSError, subprocess.SubprocessError) as error:
        record = {"command": command, "error": str(error)}
    record["seconds"] = round(time.monotonic() - started, 1)
    return record


def listed_device(listing, simulator):
    """Runtime identifier and device record from the simulator inventory."""
    try:
        for runtime, devices in (json.loads(listing).get("devices") or {}).items():
            for device in devices:
                if str(device.get("udid", "")).upper() == simulator.upper():
                    return runtime, device
    except (ValueError, AttributeError, TypeError):
        pass
    return "", {}


def listed_state(listing, simulator):
    return listed_device(listing, simulator)[1].get("state")


def simulator_state(simulator):
    """simctl's state for the device, such as Booted or Shutdown, or None when unknown."""
    try:
        completed = subprocess.run(["xcrun", "simctl", "list", "devices", "--json"],
                                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15)
    except (OSError, subprocess.SubprocessError):
        return None
    return listed_state(completed.stdout, simulator)


def run_until(command, log, limit, stopped):
    """Run `command` into `log` for at most `limit` seconds, or until `stopped()`; never raises."""
    started = time.monotonic()
    log.flush()
    try:
        child = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
    except OSError as error:
        return {"command": command, "error": str(error)}
    while child.poll() is None:
        if stopped():
            reason = "interrupted"
        elif time.monotonic() - started >= limit:
            reason = "timed out after {:.0f} s".format(limit)
        else:
            time.sleep(0.2)
            continue
        child.kill()
        child.wait()
        return {"command": command, "error": reason}
    return {"command": command, "exitCode": child.returncode}


def boot_simulator(simulator, limit, log_path, stopped=lambda: False):
    """Wait up to `limit` seconds for the device to finish booting, booting it once if Shutdown.

    xcodebuild leaves a simulator that crashed Shutting Down, then Shutdown, so
    simctl's state settles first. Reading Booted is not enough: after a
    SimRenderServer crash on iPadOS 26.5, a rerun started as soon as the state
    read Booted had its test runner refused about 18 s later ("Busy",
    "Application failed preflight checks"). So `simctl bootstatus` then waits
    for the boot to finish. On CI (36aa3e5, October 2026) bootstatus stayed at
    "Waiting on System App" past a fixed 180 s; such a rerun is still refused,
    but within the time it can spare. `stopped` ends the wait early, for an
    outside signal.
    """
    started = time.monotonic()
    result = {"booted": False, "finished": False, "states": [], "boot": None, "bootStatus": None,
              "limitSeconds": round(limit, 1)}
    with open(log_path, "a") as log:  # simctl appends its own output.
        while True:
            state = simulator_state(simulator)
            elapsed = time.monotonic() - started
            log.write("{:.1f} s: {}\n".format(elapsed, state or "unknown"))
            log.flush()
            if not result["states"] or result["states"][-1] != state:
                result["states"].append(state)
            if state == "Booted":
                result["booted"] = True
                break
            if stopped():
                break
            if state == "Shutdown" and result["boot"] is None:
                result["boot"] = run_until(["xcrun", "simctl", "boot", simulator], log,
                                           max(1, limit - elapsed), stopped)
                continue
            if elapsed >= limit or (state == "Shutdown" and result["boot"].get("exitCode") != 0):
                break
            time.sleep(min(BOOT_POLL_SECONDS, limit - elapsed))
        if result["booted"] and not stopped():
            result["bootStatus"] = run_until(["xcrun", "simctl", "bootstatus", simulator], log,
                                             max(1, limit - (time.monotonic() - started)), stopped)
            result["finished"] = result["bootStatus"].get("exitCode") == 0
    result["elapsedSeconds"] = round(time.monotonic() - started, 1)
    return result


def boot_failure(boot):
    """Why the boot gate did not let a rerun start, naming its time limit when that ran out."""
    limit = "{:.0f} s".format(max(0, boot["limitSeconds"]))
    if boot["limitSeconds"] < BOOT_LIMIT_SECONDS:
        limit += ", all the time the rerun could spare"

    def failed(result, tool, timed_out):
        if "exitCode" in result:
            return "simctl {} exited {}".format(tool, result["exitCode"])
        if result["error"].startswith("timed out"):
            return timed_out + " within " + limit
        return "simctl {} failed: {}".format(tool, result["error"])

    if boot["booted"]:
        return "the simulator read Booted, but " + failed(
            boot["bootStatus"] or {"error": "not checked"}, "bootstatus",
            "simctl bootstatus did not report the boot finished")
    if boot["boot"] and boot["boot"].get("exitCode") != 0 and boot["states"][-1] == "Shutdown":
        detail = failed(boot["boot"], "boot", "simctl boot did not finish")
    else:
        detail = "it was still {} after {}".format(boot["states"][-1] or "in an unknown state", limit)
    return "the simulator did not boot again: " + detail


def copy_reports(paths, destination):
    """Describe every new report; copy them until REPORT_COPY_LIMIT is reached."""
    reports, total = [], 0
    for path in paths:
        report = describe_report(path)
        try:
            size = os.path.getsize(path)
            report["copied"] = total + size <= REPORT_COPY_LIMIT
            if report["copied"]:
                destination.mkdir(exist_ok=True)
                shutil.copy2(path, destination / Path(path).name)
                total += size
        except OSError as error:
            report["copied"] = False
            report["error"] = str(error)
        reports.append(report)
    return reports


def crash_summary(reports):
    for report in reports:
        if report["process"] == SIMULATOR_CRASH_PROCESS:
            details = ", ".join(filter(None, (report["exception"], report["reason"])))
            return "SimRenderServer crashed" + (" ({})".format(details) if details else "")
    return "CoreSimulator recovered its rendering service"


def cause_summary(causes, reports):
    if "launchAssertion" in causes:
        return "XCTest timed out acquiring the app's launch assertion"
    ended = "lostConnection" in causes or any(xctest_ended_app(report) for report in reports)
    parts = ([crash_summary(reports)] if "crash" in causes else []) + (
        ["a UI query timed out"] if "queryTimeout" in causes else []) + (
        ["XCTest's own code ended the app"] if ended else []) + (
        ["the simulator cancelled a touch"] if "cancelledTouch" in causes else []) + (
        ["SpringBoard dispatched the popover release after touchscreen detach"] if "lateRelease" in causes else [])
    summary = " and ".join(parts)
    return summary[:1].upper() + summary[1:]


def cause_title(causes):
    """The annotation's title: the cause that asks most of a rerun comes first."""
    if "lateRelease" in causes:
        return "Late popover release"
    if "crash" in causes:
        return "Simulator crash"
    if "queryTimeout" in causes:
        return "UI query timeout"
    if "launchAssertion" in causes:
        return "Launch assertion timeout"
    return "App ended by XCTest" if "lostConnection" in causes else "Cancelled touch"


def cause_phrase(causes):
    if "lateRelease" in causes:
        return "a late popover release"
    if "crash" in causes:
        return "a simulator crash"
    if "queryTimeout" in causes:
        return "a UI query timeout"
    if "launchAssertion" in causes:
        return "a launch assertion timeout"
    return "XCTest's own code ended the app" if "lostConnection" in causes else "a touch the simulator cancelled"


def touch_evidence(supervisor, args, summary, attempt, output, status, rerun_with):
    """The failed tests during which the simulator cancelled a touch, and why
    its log was not read (None when it was read, or when no failure needed it).

    The log is read only when a failure needs it, and `simctl spawn` needs a
    booted simulator. After a simulator crash xcodebuild boots the simulator
    again by itself and shuts it down as it ends, so the log was refused
    ("device is not booted", exit 149: the second attempt of CI run
    46155950355, November 2026). The log keeps what it wrote before a
    shutdown, so the simulator is booted first, as it would be for the rerun,
    but only when a rerun could follow: `rerun_with(tests)` gives the decision
    and the seconds left if the log named a touch in each of `tests`.
    """
    status["cancelledTouches"] = None
    if summary is None or attempt["externalSignal"] or attempt["stoppedAtDeadline"]:
        return {}, None
    if has_launch_failure(summary):
        return {}, None  # A touch cannot explain a failure before automation setup.
    tap_timeouts = attempt.get("tapQueryTimeouts")
    starts = {test: attempt["failedTestStarts"][test] for test in tests_needing_touch_evidence(summary, tap_timeouts)
              if test in attempt["failedTestStarts"]}
    if not starts:
        return {}, None
    try:
        state = listed_state((output / "simctl-devices.json").read_bytes(), args.simulator)
    except OSError:
        state = None
    record, touches, failure = {"simulatorState": state}, [], None
    if state != "Booted":
        tests, reason, remaining = rerun_with(set(starts))
        if tests:
            candidates = rerun_candidates(summary, set(starts), tap_timeouts=tap_timeouts)[0]
            needed = rerun_seconds(candidates, attempt["failedTestSeconds"], args.min_rerun_seconds)
            record["boot"] = boot_simulator(args.simulator, min(BOOT_LIMIT_SECONDS, remaining - needed),
                                            output / "boot.log", lambda: bool(supervisor.external_signals))
            if not record["boot"]["finished"]:
                failure = boot_failure(record["boot"])
        else:
            failure = "the simulator was {}, and no rerun could follow ({})".format(
                state or "in an unknown state", reason)
    if failure is None:
        since = min(starts.values()) - 2
        touches, read = read_cancelled_touches(args.simulator, since,
                                               output / "simulator-touch-log.ndjson", args.touch_log_seconds)
        entries = read.pop("entries")
        record.update(read)
        failure = touch_log_failure(read, args.touch_log_seconds)
        if failure is None:
            # Every synthesized event ends with a cancel, so the first line
            # shows that the log reached back at least that far: to the
            # first touch after the query's start, which can come a minute
            # or more after it.
            record["queryStartUTC"] = utc_stamp(int(since))  # `--start` takes whole seconds.
            record["firstLineUTC"] = utc_stamp(entries[0][0]) if entries else None
            record["lastLineUTC"] = utc_stamp(entries[-1][0]) if entries else None
            record["lines"] = len(entries)
            record["droppedEvents"] = dropped_touch_events(entries, starts, attempt["failedTestSeconds"])
    cancelled = tests_with_cancelled_touch(touches, starts, attempt["failedTestSeconds"])
    record["cancelledAtUTC"] = {
        test: [datetime.fromtimestamp(when, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ") for when in times]
        for test, times in cancelled.items()}
    if failure:
        record["notRead"] = failure
    status["cancelledTouches"] = record
    return cancelled, UNREAD_TOUCH_LOG + failure if failure else None


def launch_evidence(supervisor, args, attempt, pids, output, status):
    """Only query the simulator when a complete initial burst could be retried."""
    record = {"pids": pids, "confirmed": False}
    attempt["launchAssertions"] = record
    if (attempt["exitCode"] != 65 or attempt["externalSignal"] or attempt["stoppedAtDeadline"]
            or any(attempt["consoleMarkers"].values()) or any(t["outcome"] is None for t in attempt["tests"])
            or sorted(t["test"] for t in attempt["tests"] if t["outcome"] == "failed") != sorted(pids)
            or set(attempt["failedTestStarts"]) != set(pids) or set(attempt["failedTestSeconds"]) != set(pids)
            or set(pids).intersection(attempt["appNotIdle"])
            or any(is_tested_process(r) for r in status["crashReports"])):
        record["reason"] = "the failed launches do not account for a complete, crash-free attempt"
        return
    try:
        runtime, device = listed_device((output / "simctl-devices.json").read_bytes(), args.simulator)
        if (status["simulatorDevices"].get("exitCode") != 0 or device.get("state") != "Booted"
                or not runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-18-")
                or not device.get("deviceTypeIdentifier", "").startswith("com.apple.CoreSimulator.SimDeviceType.iPad-")):
            record["reason"] = "launch recovery requires a booted iPadOS 18 simulator"
            return
        with (output / "console.log").open(errors="replace") as lines:
            recovery = recovery_pid(lines, pids)
        if not recovery:
            record["reason"] = "the console does not confirm initial launch failures followed by a passing launch"
            return
        record["recoveryPID"] = recovery
        needed = rerun_seconds({test: {"launchAssertion"} for test in pids}, {}, args.min_rerun_seconds)
        limit = min(60, supervisor.remaining() - needed)
        if limit <= 0 or supervisor.external_signals:
            record["reason"] = "no time left to verify the launch assertions and rerun the tests"
            return
        path = output / "simulator-launch-log.ndjson"
        since = int(min(attempt["failedTestStarts"].values())) - 2
        read = bounded_tool(["xcrun", "simctl", "spawn", args.simulator, "log", "show",
                             "--start", "@{}".format(since), "--style", "ndjson",
                             "--predicate", LAUNCH_LOG_PREDICATE], path, limit)
        record.update(read)
        if read.get("exitCode") != 0:
            record["reason"] = "could not read testmanagerd's launch assertions"
            return
        with path.open() as lines:
            record["confirmed"] = launch_recovered(lines, pids, recovery)
        if not record["confirmed"]:
            record["reason"] = "testmanagerd did not confirm the delayed assertions and recovery"
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        record["reason"] = "could not verify the launch assertions: " + str(error)


def collect_crash_evidence(args, report_dirs, since, output, prefix, status):
    """Copy the reports and CoreSimulator.log lines written since `since`.

    `since` is (report snapshot, wall-clock start, log position); returns the
    reports and whether CoreSimulator recovered its rendering service.
    """
    reports_before, started_at, log_start = since
    reports = copy_reports(new_reports(report_dirs, reports_before, started_at),
                           output / (prefix + "DiagnosticReports"))
    recovered, counts = False, None
    try:
        recovered, excerpt, counts = scan_core_simulator_log(args.core_simulator_log, log_start)
        (output / (prefix + "CoreSimulator.log")).write_text(excerpt)
    except OSError as error:
        status["errors"].append(prefix + "CoreSimulator.log: " + str(error))
    return reports, recovered, counts


def evidence_start(report_dirs, core_simulator_log):
    return report_snapshot(report_dirs), time.time(), log_position(core_simulator_log)


def collect_failure(supervisor, args, bundle, attempt, report_dirs, since, status):
    """Keep the failed first attempt's evidence.

    Returns ({test to rerun: its causes}, all their causes, the seconds the
    rerun needs), or three Nones.
    """
    output = Path(args.diagnostics)
    summary, summary_error = None, None
    if Path(bundle).exists():
        try:
            summary = read_summary(bundle)
            attempt["failures"] = summarize_failures(summary)
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            summary_error = str(error)
    else:
        summary_error = "no result bundle at " + bundle
    if summary and any(TAP_QUERY_TIMEOUT.fullmatch((f.get("failureText") or "").strip())
                       for f in summary.get("testFailures") or []):
        try:
            with (output / "console.log").open(errors="replace") as lines:
                attempt["tapQueryTimeouts"] = tap_query_timeouts(lines)
        except OSError as error:
            status["errors"].append("console.log: " + str(error))
    reports, recovered, status["coreSimulatorLog"] = collect_crash_evidence(
        args, report_dirs, since, output, "", status)
    status["simulatorDevices"] = bounded_tool(
        ["xcrun", "simctl", "list", "devices", "--json"], output / "simctl-devices.json", 15)
    status["crashReports"] = reports
    status["coreSimulatorRecovery"] = recovered
    if summary and (pids := launch_pids(summary)):
        launch_evidence(supervisor, args, attempt, pids, output, status)

    def rerun_with(cancelled, unread=None, dismissals=None):
        """The decision when the log names a touch in each `cancelled` test, and the seconds left."""
        remaining = supervisor.remaining()
        tests, reason = rerun_decision(attempt, summary, summary_error, reports, recovered,
                                       remaining, args.min_rerun_seconds, cancelled, unread, dismissals)
        return tests, reason, remaining

    cancelled, unread = touch_evidence(supervisor, args, summary, attempt, output, status, rerun_with)
    # Keep the ordinary cancellation path separate. Only an exact, sole
    # assertion can use this narrower read, within the original deadline.
    # Reserve the rerun time and check the clock again after the read.
    dismissals = None
    test = sole_dismissal(summary) if args.rerun_late_popover_release and summary else None
    if (test and not cancelled and not unread and not attempt["externalSignal"] and not attempt["stoppedAtDeadline"]
            and set(attempt["failedTestSeconds"]) == {test}
            and [t["test"] for t in attempt["tests"] if t["outcome"] == "failed"] == [test]):
        needed = rerun_seconds({test: {"lateRelease"}}, attempt["failedTestSeconds"], args.min_rerun_seconds)
        budget = lambda: supervisor.remaining() - needed
        if budget() >= REPORT_MINIMUM_SECONDS and not supervisor.external_signals:
            dismissals = demo_dismissal_logs(args.simulator, [attempt], output, budget,
                                             lambda: bool(supervisor.external_signals))
            if dismissals:
                status["stepLog"] = {"demoDismissals": dismissals}
    tests, reason, remaining = rerun_with(cancelled, unread, dismissals)
    if supervisor.external_signals:
        # An outside signal also ends the wait for a simulator booted for its log.
        tests, reason = None, "the step was interrupted"
    status["rerun"] = {"tests": tests, "reasonNotRerun": reason,
                       "remainingSecondsAtDecision": round(remaining)}
    status["crashSummary"] = status["causeSummary"] = None
    if not tests:
        return None, None, None
    candidates = rerun_candidates(summary, cancelled, tap_timeouts=attempt.get("tapQueryTimeouts"),
                                  dismissals=dismissals)[0]
    causes = sorted(set().union(*candidates.values()))
    needed = rerun_seconds(candidates, attempt["failedTestSeconds"], args.min_rerun_seconds)
    status["rerun"].update(causes=causes, neededSeconds=round(needed))
    if "crash" in causes:
        status["crashSummary"] = crash_summary(reports)
    status["causeSummary"] = cause_summary(causes, reports)
    return {test: candidates[test] for test in tests}, causes, needed


def label_dropped_touch_events(status):
    """Name, in a warning, each failed test with the popover's fault; this decides no rerun."""
    found = ((status.get("cancelledTouches") or {}).get("droppedEvents") or {})
    for test in sorted(test for test, counts in found.items() if counts["popoverFault"]):
        annotate("warning", "Dropped touch events",
                 "backboardd dropped {} touch events during {}, and the cancel of a touch that dropped them kept a "
                 "system gesture open with a latent destination: the popover's fault of December 4 and 5, 2026 "
                 "(TESTING.md). This fault decides no rerun.".format(found[test]["droppedEvents"], test))


def failed_test_windows(attempts):
    """(label, start, end) in epoch seconds for each failed test of each attempt; a rerun's say so."""
    windows = []
    for number, attempt in enumerate(attempts):
        starts, seconds = attempt.get("failedTestStarts") or {}, attempt.get("failedTestSeconds") or {}
        for test in sorted(set(starts) & set(seconds)):
            windows.append(("rerun " + test if number else test, starts[test], starts[test] + seconds[test]))
    return windows


def probe_attempt(record):
    """Which of its job's probes left `record` in the marker: 0 for none."""
    if record is None:
        return 0
    attempt = record.get("attempt", 1)
    return attempt if isinstance(attempt, int) else 1


def stack_probe(captures):
    """status.json's record of the CI job's stack probe: started by its first
    supervised step, and again by a later one when the probe before it found
    no backboardd, was stopped with its step, failed, or left no outcome, up
    to PROBE_ATTEMPTS probes in the job; otherwise copied from the marker. A
    probe cut at its own limit is not repeated. Until a probe of the job has
    written a call graph, `captures` skips ordinary idle waits and own-game
    queries. The dedicated keyboard sample runs independently. None outside
    CI, where nothing probes or is passed over."""
    if os.environ.get("GITHUB_ACTIONS") != "true" or not os.environ.get("RUNNER_TEMP"):
        return None
    marker = Path(os.environ["RUNNER_TEMP"]) / STACK_PROBE_MARKER
    captures.probe_read = threading.Event()
    earlier = None
    if marker.exists():
        try:
            earlier = json.loads(marker.read_text())
        except (OSError, ValueError) as error:
            earlier = {"error": str(error)}
        if not isinstance(earlier, dict):
            earlier = {"error": "the marker holds no record"}
        if earlier.get("outcome") not in PROBE_AGAIN or probe_attempt(earlier) >= PROBE_ATTEMPTS:
            if earlier.get("outcome") == "callGraph":
                captures.probe_read.set()
            return {"earlierInThisJob": earlier}
    return captures.probe(marker, earlier)


def run(args):
    command = args.command
    bundle = result_bundle_of(command)
    rerun_bundle = rerun_bundle_of(bundle)
    output = Path(args.diagnostics)
    report_dirs = [os.path.expanduser(directory) for directory in args.report_directory]
    args.core_simulator_log = os.path.expanduser(args.core_simulator_log)
    supervisor = Supervisor(args)
    status = {"simulator": args.simulator, "resultBundle": bundle, "startedAtUTC": utc_now(),
              "deadlineSeconds": args.deadline_seconds, "vmUptimeAtStartSeconds": vm_uptime_seconds(),
              "attempts": [], "errors": []}
    output.mkdir()
    since = evidence_start(report_dirs, args.core_simulator_log)
    handlers = {signum: signal.signal(signum, supervisor.on_signal)
                for signum in (signal.SIGINT, signal.SIGTERM)}
    # Host samples and stacks run beside the tests and decide nothing; each
    # host tool also stops by itself after the step's longest possible run.
    host = HostSampler(output, args.deadline_seconds + args.interrupt_grace_seconds
                       + args.terminate_grace_seconds + 600)
    captures = StackCaptures(args.simulator, output, threading.Event(), SAMPLE_PERIOD_SECONDS * args.stall_scale,
                             watch_springboard_focus=args.watch_springboard_focus)
    drops = DropWatch(args.simulator, output, captures.request,
                      lambda: getattr(supervisor.watch, "test", None)) if args.watch_dropped_events else None
    idle_waits = []  # The stall watch's, kept should the watch fail.
    try:
        host.start()
        supervisor.watch = StallWatch(captures.request, args.stall_scale, idle_waits, args.watch_own_game_queries,
                                      args.watch_keyboard_idle, captures.prepare_query_app,
                                      watch_springboard_focus=args.watch_springboard_focus)
        status["stackProbe"] = stack_probe(captures)
        if drops is not None:
            drops.start()
    except Exception as error:
        status["errors"].append("diagnostics: {}: {}".format(type(error).__name__, error))

    def interrupted():
        # An outside signal wins over every other outcome, as Ctrl-C would.
        if supervisor.external_signals:
            status["exitCode"] = 128 + supervisor.external_signals[0]
            if status.get("rerun") and status["rerun"].get("reasonNotRerun") is None:
                status["rerun"]["reasonNotRerun"] = "the step was interrupted"
            return True
        return False

    def attempts():
        attempt = supervisor.run(command, output / "console.log", output / "deadline.png")
        status["attempts"].append(attempt)
        if attempt["exitCode"] == 0 and not attempt["stoppedAtDeadline"] and not supervisor.external_signals:
            status["exitCode"] = 0
            return 0
        tests, causes, needed = collect_failure(supervisor, args, bundle, attempt, report_dirs, since, status)
        label_dropped_touch_events(status)
        if interrupted():
            return status["exitCode"]
        if attempt["stoppedAtDeadline"]:
            annotate("error", "UI-test deadline",
                     "xcodebuild was interrupted after {:.0f} minutes; see {}.".format(
                         args.deadline_seconds / 60, output))
            status["exitCode"] = DEADLINE_EXIT_CODE
            return DEADLINE_EXIT_CODE
        if not tests:
            print("[SurroundCI] No rerun: {}.".format(status["rerun"]["reasonNotRerun"]),
                  file=sys.stderr, flush=True)
            status["exitCode"] = attempt["exitCode"] or 1
            return status["exitCode"]
        names = ", ".join(tests)
        title = cause_title(causes)
        print("[SurroundCI] {} during {}; rerunning only {} into {}.".format(
            status["causeSummary"], names, "it" if len(tests) == 1 else "them", rerun_bundle),
            file=sys.stderr, flush=True)
        boot = boot_simulator(args.simulator, min(BOOT_LIMIT_SECONDS, supervisor.remaining() - needed),
                              output / "boot.log", lambda: bool(supervisor.external_signals))
        status["rerun"]["boot"] = boot
        if interrupted():
            return status["exitCode"]
        refusal = None
        if not boot["finished"]:
            refusal = boot_failure(boot)
        elif supervisor.remaining() < needed:
            refusal = "only {:.0f} s remained after the simulator booted, and the rerun needs {:.0f} s".format(
                max(0, supervisor.remaining()), needed)
        if refusal:
            status["rerun"]["reasonNotRerun"] = refusal
            annotate("error", title, "No rerun of {}: {}.".format(names, refusal))
            status["exitCode"] = attempt["exitCode"] or 1
            return status["exitCode"]
        rerun_since = evidence_start(report_dirs, args.core_simulator_log)
        rerun = supervisor.run(rerun_command(command, tests, rerun_bundle), output / "rerun-console.log",
                               output / "rerun-deadline.png")
        status["attempts"].append(rerun)
        rerun_summary = None
        try:
            rerun_summary = read_summary(rerun_bundle)
            rerun["failures"] = summarize_failures(rerun_summary)
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            status["errors"].append("rerun result bundle: " + str(error))
        # xcodebuild exits 0 when a selector matches nothing; require the tests ran.
        # A test for another device or layout often finds that out only once the
        # app is up, so a simulator that crashes during its launch fails it first,
        # and its rerun can only skip. A skip therefore counts for a test that a
        # crash alone failed, when the console names that test as skipped: the
        # crash explains the failure. After any other cause the app may be at
        # fault, and a test that skipped has not checked it. For a late
        # release require the console to name the same test as passing.
        ended = {entry["test"]: entry["outcome"] for entry in rerun["tests"]}
        skipped = [test for test in tests if tests[test] == {"crash"} and ended.get(test) == "skipped"]
        passed = (rerun_summary or {}).get("passedTests") or 0
        # An unrelated passing test must not stand in for a missing launch selector.
        launches_passed = ("launchAssertion" not in causes or
                           (passed == len(tests) and all(ended.get(test) == "passed" for test in tests)))
        if (rerun["exitCode"] == 0 and not rerun["stoppedAtDeadline"] and not supervisor.external_signals
                and launches_passed
                and rerun_summary is not None and rerun_summary.get("failedTests") == 0
                and all(ended.get(test) == "passed" for test in tests if "lateRelease" in tests[test])
                and passed + len(skipped) >= len(tests)):
            outcome = ("it passed" if not skipped else "it skipped" if not passed
                       else "{} passed and {} skipped".format(passed, len(skipped)))
            reasons = skip_reasons(output / "rerun-console.log") if skipped else ""
            annotate("warning", title + " recovered",
                     "{} during {}; {} on a rerun{}. The first result bundle keeps the failure; "
                     "evidence is in {}.".format(status["causeSummary"], names, outcome,
                                                 " (" + reasons + ")" if reasons else "", output))
            status["exitCode"] = 0
            return 0
        rerun_reports, rerun_recovered, rerun_log = collect_crash_evidence(
            args, report_dirs, rerun_since, output, "rerun-", status)
        status["rerun"].update(crashReports=rerun_reports, coreSimulatorRecovery=rerun_recovered,
                               coreSimulatorLog=rerun_log)
        if interrupted():
            return status["exitCode"]
        if rerun["stoppedAtDeadline"]:
            annotate("error", "UI-test deadline", "The deadline stopped the rerun of {}; see {}.".format(
                names, rerun_bundle))
            status["exitCode"] = DEADLINE_EXIT_CODE
        else:
            # xcodebuild calls a run of skipped tests a success, so name one that did not count.
            refused = [test for test in tests if rerun["exitCode"] == 0 and ended.get(test) == "skipped"
                       and test not in skipped]
            annotate("error", title, "The rerun of {} after {} did not pass{}; see {}.".format(
                names, cause_phrase(causes),
                " ({} skipped itself, which counts only for a test that a simulator crash alone failed)".format(
                    "it" if len(tests) == 1 else ", ".join(refused)) if refused else "", rerun_bundle))
            status["exitCode"] = rerun["exitCode"] or attempt["exitCode"] or 1
        return status["exitCode"]

    def finish_drops():
        if "droppedEventWatch" in status:
            return
        try:
            status["droppedEventWatch"] = drops.finish() if drops is not None else None
        except Exception as error:
            status["droppedEventWatch"] = None
            status["errors"].append("dropped-event watch: {}: {}".format(type(error).__name__, error))

    code = None
    try:
        code = attempts()
        # The watch's stream would compete with the reads of the same log.
        finish_drops()
        if not supervisor.external_signals:
            try:
                step_reports(supervisor, args, status, output, failed=code != 0, idle_waits=idle_waits)
            except Exception as error:
                status["errors"].append("reports: {}: {}".format(type(error).__name__, error))
    finally:
        # The supervisor's handlers stay until status.json is written: a
        # signal while the diagnostics wind down only cuts the captures' grace
        # short, and the step ends as the signal would have ended the tests.
        try:
            finish_drops()
            try:
                # A capture still running may finish, unless a signal asked the step
                # to end or the deadline passed: the step's margin is for its evidence.
                status["stacks"] = captures.finish(
                    0 if supervisor.external_signals or supervisor.remaining() < 0 else CAPTURE_FINISH_SECONDS,
                    lambda: bool(supervisor.external_signals))
                status["stacks"]["watchError"] = supervisor.watch_error
            except Exception as error:
                status["errors"].append("stacks: {}: {}".format(type(error).__name__, error))
            try:
                host.stop()
                status["host"] = host.summary(failed_test_windows(status["attempts"]))
            except Exception as error:
                status["errors"].append("host: {}: {}".format(type(error).__name__, error))
            status["vmUptimeAtEndSeconds"] = vm_uptime_seconds()
            status["finishedAtUTC"] = utc_now()
            # Read last, so that only the write itself can miss a signal.
            if code is not None and supervisor.external_signals:
                status["exitCode"] = code = 128 + supervisor.external_signals[0]
            (output / "status.json").write_text(json.dumps(status, indent=2) + "\n")
        finally:
            for signum, handler in handlers.items():
                signal.signal(signum, handler)
    return code


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--deadline-seconds", type=float, required=True)
    parser.add_argument("--diagnostics", required=True,
                        help="Fresh directory for status.json, the console and the evidence of every step")
    parser.add_argument("--min-rerun-seconds", type=float, default=300,
                        help="Seconds a crash rerun, or one without measured test durations, needs at least")
    parser.add_argument("--touch-log-seconds", type=float, default=TOUCH_LOG_LIMIT_SECONDS,
                        help="Seconds the simulator's log may take to say which touches it cancelled")
    parser.add_argument("--stall-scale", type=float, default=1,
                        help="Scales the quiet times after which stacks are sampled (20 s for the app's idle "
                             "wait, 4 s for a synthesized event, 10 s for an own-game query, "
                             "30 s for orientation or interruption checks) and the time "
                             "between their rounds")
    parser.add_argument("--watch-springboard-focus", action="store_true",
                        help="Sample SpringBoard during slow orientation changes and interruption checks")
    parser.add_argument("--watch-own-game-queries", action="store_true",
                        help="Sample the app during slow existence checks and Find queries in the iPad own-game test")
    parser.add_argument("--watch-keyboard-idle", metavar="TARGET/CLASS/METHOD",
                        help="Trace app idle waits and take one snapshot after the player search field appears")
    parser.add_argument("--watch-dropped-events", action="store_true",
                        help="Stream backboardd's category Common and sample SpringBoard and the app when it "
                             "drops touch events")
    parser.add_argument("--rerun-late-popover-release", action="store_true",
                        help="Rerun a single failed game link test if SpringBoard dispatched the outside tap's "
                             "release after the virtual touchscreen detached")
    parser.add_argument("--interrupt-grace-seconds", type=float, default=90)
    parser.add_argument("--terminate-grace-seconds", type=float, default=15)
    parser.add_argument("--report-directory", action="append", default=None)
    parser.add_argument("--core-simulator-log", default=CORE_SIMULATOR_LOG)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.watch_keyboard_idle is not None and not re.fullmatch(r"\w+/\w+/\w+", args.watch_keyboard_idle):
        parser.error("--watch-keyboard-idle requires TARGET/CLASS/METHOD")
    if not re.fullmatch(UUID_PATTERN, args.simulator):
        parser.error("--simulator must be an exact UUID, never 'booted'")
    if args.command and args.command[0] == "--":
        args.command.pop(0)
    if not args.command:
        parser.error("Supply the xcodebuild command after --")
    if not (0 < args.deadline_seconds <= 6 * 3600 and 0 <= args.min_rerun_seconds <= 3600
            and 0 < args.touch_log_seconds <= 600 and 0 < args.stall_scale <= 10
            and 0 < args.interrupt_grace_seconds <= 600 and 0 < args.terminate_grace_seconds <= 120):
        parser.error("Time limits out of bounds")
    args.report_directory = args.report_directory or list(REPORT_DIRECTORIES)
    try:
        result_bundle_of(args.command)
    except ValueError as error:
        parser.error(str(error))
    if os.path.lexists(args.diagnostics):
        parser.error("--diagnostics already exists; choose a fresh directory")
    if not Path(args.diagnostics).parent.is_dir():
        parser.error("The parent of --diagnostics must exist")
    return run(args)


if __name__ == "__main__":
    sys.exit(main())
