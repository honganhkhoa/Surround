#!/usr/bin/env python3
"""Run one CI UI-test step under a deadline and rerun only the simulator's and XCTest's own victims.

Usage: supervise-ipad-ui-test-part.py --simulator UUID --deadline-seconds 2760 \
    --diagnostics DIR -- xcodebuild test-without-building ... -resultBundlePath NAME.xcresult

At the deadline xcodebuild's process group receives SIGINT, then SIGTERM and
SIGKILL, so xcodebuild can still finish its result bundle inside the CI step
limit. When the first run fails, DIR keeps its console, the crash reports and
CoreSimulator.log lines written during it, and status.json with the rerun
decision; a failed rerun adds its own under a rerun- prefix. Tests are rerun
once, into NAME-Rerun.xcresult, only when every failure is a test crashed by
SIGTERM or SIGKILL, XCTest timing out while it evaluated a UI query, XCTest
losing its connection to the app under a UI query, or a failure of a test
during which the simulator cancelled a synthesized touch; neither the app nor
its test runner left a crash report, but the app's when XCTest's own in-app
code raised its exception under a failed UI query; and, for a crash, a
SimRenderServer crash report or CoreSimulator's rendering-service recovery
appeared during the run; for a query timeout or a lost connection, XCTest
never reported the app failing to go idle during that test; for a lost
connection, such a crash report names the process it lost; for a cancelled
touch, the simulator's own log shows it between that test's start and its
end. Before the rerun, the simulator must read Booted and `simctl bootstatus`
must report its boot finished; a simulator that xcodebuild left shut down is
booted the same way before its log is read, when a rerun could still follow.
Python 3.9+; macOS xcrun.
"""

import argparse
from collections import deque
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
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
TOUCH_LOG_PREDICATE = ('process == "backboardd" AND subsystem == "com.apple.BackBoard" '
                       'AND category == "TouchEvents" AND (eventMessage CONTAINS "unknown digitizer" '
                       'OR (eventMessage CONTAINS "digitizer did disappear" '
                       'AND eventMessage CONTAINS "touching;"))')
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


def cause_of(text):
    """The rerun cause a failure's own text names: "crash", "queryTimeout", "lostConnection" or None."""
    if CRASH_FAILURE.fullmatch(text):
        return "crash"
    if QUERY_TIMEOUT_FAILURE.fullmatch(text):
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


def tests_needing_touch_evidence(summary):
    """The failed tests with a failure whose text names no cause: only a
    touch the simulator cancelled during the test can still have one rerun."""
    return sorted({selector_of(failure) for failure in summary.get("testFailures") or []
                   if selector_of(failure) and cause_of((failure.get("failureText") or "").strip()) is None})


def rerun_candidates(summary, cancelled=(), unread=None):
    """Return ({selector: causes}, None) when every failure is a signal crash,
    a UI query timeout, a connection to the app lost under a UI query, or in
    one of the `cancelled` tests, during which the simulator cancelled a
    touch; else (None, reason). A cause is "crash", "queryTimeout",
    "lostConnection" or "cancelledTouch". `unread` says why the simulator's
    log was not read: a failure whose text names no cause then ends the reason
    with it, since the log could not say whether a touch was cancelled."""
    failures = summary.get("testFailures") or []
    if not failures:
        return None, "the result bundle records no test failure"
    tests = {}
    for failure in failures:
        selector = selector_of(failure)
        identifier = failure.get("testIdentifierString")
        text = (failure.get("failureText") or "").strip()
        if not selector:
            return None, "a failure has no test identifier"
        cause = cause_of(text)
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

    A rerun after a query timeout, a lost connection or a cancelled touch needs
    xcodebuild's overhead plus the time each test ran in the first attempt,
    until it failed. A long journey that failed early can take longer to pass;
    the deadline then stops the rerun, and the step fails as it would have
    without one. A crash rerun follows a reboot, and a crashed test's duration
    is cut short, so a rerun with a crash or an unknown duration needs at least
    `min_rerun`.
    """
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


def read_cancelled_touches(simulator, since, output, limit=TOUCH_LOG_LIMIT_SECONDS):
    """Ask the simulator's own log for the touches it cancelled since `since`; never raises.

    Returns (their epoch seconds, a record for status.json); `output` keeps the
    lines the log gave. A log that cannot be read gives no touch, so no rerun.
    """
    record = bounded_tool(["xcrun", "simctl", "spawn", simulator, "log", "show",
                           "--start", "@{}".format(int(since)), "--style", "ndjson",
                           "--predicate", TOUCH_LOG_PREDICATE], output, limit)
    touches = []
    if record.get("exitCode") == 0:
        try:
            with open(output, errors="replace") as stream:
                touches = cancelled_touches(stream)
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
                   unread=None):
    """Return (tests, None) to rerun, or (None, reason).

    An assertion is rerun only in a `cancelled` test: one during which the
    simulator's log shows it cancelled a touch. `unread` says why that log
    was not read, for the reason.
    """
    if attempt["externalSignal"]:
        return None, "the step was interrupted"
    if attempt["stoppedAtDeadline"]:
        return None, "the step reached its deadline"
    if summary is None:
        return None, "the result bundle could not be read: " + (summary_error or "unknown error")
    tests, reason = rerun_candidates(summary, cancelled, unread)
    if reason:
        return None, reason
    if attempt["consoleMarkers"].get("executionTimeAllowanceFailures"):
        return None, "a test exceeded its execution time allowance"
    reason = crash_report_reason(tests, summary, reports, attempt)
    if reason:
        return None, reason
    if (any("crash" in causes for causes in tests.values()) and not recovered
            and not any(report["process"] == SIMULATOR_CRASH_PROCESS for report in reports)):
        return None, "no SimRenderServer crash report or rendering-service recovery appeared"
    not_idle = attempt.get("appNotIdle") or {}
    for test in sorted(tests):
        if tests[test] & {"queryTimeout", "lostConnection"} and test in not_idle:
            return None, "the app did not go idle before {} failed (\"{}\"), so its {} may be a hang".format(
                test, not_idle[test], "query timeout" if "queryTimeout" in tests[test] else "lost connection")
    needed = rerun_seconds(tests, attempt.get("failedTestSeconds") or {}, min_rerun)
    if remaining < needed:
        return None, "only {:.0f} s remain before the deadline, and the rerun needs {:.0f} s".format(
            max(0, remaining), needed)
    return sorted(tests), None


class Supervisor:
    def __init__(self, args):
        self.args = args
        self.started = time.monotonic()
        self.deadline = self.started + args.deadline_seconds
        self.external_signals = []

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
                  "failedTestStarts": {}, "appNotIdle": {}}
        started = time.monotonic()
        if self.external_signals:
            result["externalSignal"] = self.external_signals[0]
            return result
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
                                for name, marker in CONSOLE_MARKERS.items():
                                    if marker in text:
                                        result["consoleMarkers"][name] += 1
                                test_started = STARTED_TEST_CASE.search(text)
                                if test_started:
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
                                if ENDED_TEST_CASE.search(text):
                                    current_test = test_start = None
                            pending = pending[-1024 * 1024:]
            finally:
                if child.poll() is None:  # Only an exception can leave the loop early.
                    self.stop(child, 3, result)
                    child.wait()
                if stage or stdout_held:
                    # Nothing in xcodebuild's group outlives a stop or a held stdout.
                    self.kill_group(child.pid)
                child.stdout.close()
        if capture is not None:
            capture.join(timeout=20)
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
    try:
        with open(output, "wb") as stream:
            completed = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
        return {"command": command, "exitCode": completed.returncode}
    except (OSError, subprocess.SubprocessError) as error:
        return {"command": command, "error": str(error)}


def listed_state(listing, simulator):
    """The device's state in what `simctl list devices --json` printed, or None when it is not there."""
    try:
        for devices in (json.loads(listing).get("devices") or {}).values():
            for device in devices:
                if str(device.get("udid", "")).upper() == simulator.upper():
                    return device.get("state")
    except (ValueError, AttributeError, TypeError):
        pass
    return None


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
    ended = "lostConnection" in causes or any(xctest_ended_app(report) for report in reports)
    parts = ([crash_summary(reports)] if "crash" in causes else []) + (
        ["a UI query timed out"] if "queryTimeout" in causes else []) + (
        ["XCTest's own code ended the app"] if ended else []) + (
        ["the simulator cancelled a touch"] if "cancelledTouch" in causes else [])
    summary = " and ".join(parts)
    return summary[:1].upper() + summary[1:]


def cause_title(causes):
    """The annotation's title: the cause that asks most of a rerun comes first."""
    if "crash" in causes:
        return "Simulator crash"
    if "queryTimeout" in causes:
        return "UI query timeout"
    return "App ended by XCTest" if "lostConnection" in causes else "Cancelled touch"


def cause_phrase(causes):
    if "crash" in causes:
        return "a simulator crash"
    if "queryTimeout" in causes:
        return "a UI query timeout"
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
    starts = {test: attempt["failedTestStarts"][test] for test in tests_needing_touch_evidence(summary)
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
            needed = rerun_seconds(rerun_candidates(summary, set(starts))[0], attempt["failedTestSeconds"],
                                   args.min_rerun_seconds)
            record["boot"] = boot_simulator(args.simulator, min(BOOT_LIMIT_SECONDS, remaining - needed),
                                            output / "boot.log", lambda: bool(supervisor.external_signals))
            if not record["boot"]["finished"]:
                failure = boot_failure(record["boot"])
        else:
            failure = "the simulator was {}, and no rerun could follow ({})".format(
                state or "in an unknown state", reason)
    if failure is None:
        touches, read = read_cancelled_touches(args.simulator, min(starts.values()) - 2,
                                               output / "simulator-touch-log.ndjson", args.touch_log_seconds)
        record.update(read)
        failure = touch_log_failure(read, args.touch_log_seconds)
    cancelled = tests_with_cancelled_touch(touches, starts, attempt["failedTestSeconds"])
    record["cancelledAtUTC"] = {
        test: [datetime.fromtimestamp(when, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ") for when in times]
        for test, times in cancelled.items()}
    if failure:
        record["notRead"] = failure
    status["cancelledTouches"] = record
    return cancelled, UNREAD_TOUCH_LOG + failure if failure else None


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


def collect_failure(supervisor, args, bundle, attempt, console_temp, report_dirs, since, status):
    """Keep the failed first attempt's evidence.

    Returns (tests to rerun, their causes, the seconds the rerun needs), or
    three Nones.
    """
    output = Path(args.diagnostics)
    output.mkdir(parents=True)
    shutil.move(console_temp, str(output / "console.log"))
    summary, summary_error = None, None
    if Path(bundle).exists():
        try:
            summary = read_summary(bundle)
            attempt["failures"] = summarize_failures(summary)
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            summary_error = str(error)
    else:
        summary_error = "no result bundle at " + bundle
    reports, recovered, status["coreSimulatorLog"] = collect_crash_evidence(
        args, report_dirs, since, output, "", status)
    status["simulatorDevices"] = bounded_tool(
        ["xcrun", "simctl", "list", "devices", "--json"], output / "simctl-devices.json", 15)
    status["crashReports"] = reports
    status["coreSimulatorRecovery"] = recovered

    def rerun_with(cancelled, unread=None):
        """The decision when the log names a touch in each `cancelled` test, and the seconds left."""
        remaining = supervisor.remaining()
        tests, reason = rerun_decision(attempt, summary, summary_error, reports, recovered,
                                       remaining, args.min_rerun_seconds, cancelled, unread)
        return tests, reason, remaining

    cancelled, unread = touch_evidence(supervisor, args, summary, attempt, output, status, rerun_with)
    tests, reason, remaining = rerun_with(cancelled, unread)
    if supervisor.external_signals:
        # An outside signal also ends the wait for a simulator booted for its log.
        tests, reason = None, "the step was interrupted"
    status["rerun"] = {"tests": tests, "reasonNotRerun": reason,
                       "remainingSecondsAtDecision": round(remaining)}
    status["crashSummary"] = status["causeSummary"] = None
    if not tests:
        return None, None, None
    candidates = rerun_candidates(summary, cancelled)[0]
    causes = sorted(set().union(*candidates.values()))
    needed = rerun_seconds(candidates, attempt["failedTestSeconds"], args.min_rerun_seconds)
    status["rerun"].update(causes=causes, neededSeconds=round(needed))
    if "crash" in causes:
        status["crashSummary"] = crash_summary(reports)
    status["causeSummary"] = cause_summary(causes, reports)
    return tests, causes, needed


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
    since = evidence_start(report_dirs, args.core_simulator_log)
    handlers = {signum: signal.signal(signum, supervisor.on_signal)
                for signum in (signal.SIGINT, signal.SIGTERM)}
    descriptor, console_temp = tempfile.mkstemp(prefix=".console-", suffix=".log",
                                                dir=str(output.parent))
    os.close(descriptor)
    deadline_shot = output.parent / (output.name + "-deadline.png")

    def interrupted():
        # An outside signal wins over every other outcome, as Ctrl-C would.
        if supervisor.external_signals:
            status["exitCode"] = 128 + supervisor.external_signals[0]
            if status.get("rerun") and status["rerun"].get("reasonNotRerun") is None:
                status["rerun"]["reasonNotRerun"] = "the step was interrupted"
            return True
        return False

    try:
        attempt = supervisor.run(command, console_temp, deadline_shot)
        status["attempts"].append(attempt)
        if attempt["exitCode"] == 0 and not attempt["stoppedAtDeadline"] and not supervisor.external_signals:
            return 0
        tests, causes, needed = collect_failure(supervisor, args, bundle, attempt, console_temp,
                                                report_dirs, since, status)
        if deadline_shot.exists():
            shutil.move(str(deadline_shot), str(output / "deadline.png"))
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
        if (rerun["exitCode"] == 0 and not rerun["stoppedAtDeadline"] and not supervisor.external_signals
                and rerun_summary is not None and rerun_summary.get("failedTests") == 0
                and (rerun_summary.get("passedTests") or 0) >= len(tests)):
            annotate("warning", title + " recovered",
                     "{} during {}; it passed on a rerun. The first result bundle keeps the failure; "
                     "evidence is in {}.".format(status["causeSummary"], names, output))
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
            annotate("error", title, "The rerun of {} after {} did not pass; see {}.".format(
                names, cause_phrase(causes), rerun_bundle))
            status["exitCode"] = rerun["exitCode"] or attempt["exitCode"] or 1
        return status["exitCode"]
    finally:
        for signum, handler in handlers.items():
            signal.signal(signum, handler)
        for leftover in (console_temp, str(deadline_shot)):
            if os.path.exists(leftover):
                os.unlink(leftover)
        if output.exists():
            status["vmUptimeAtEndSeconds"] = vm_uptime_seconds()
            status["finishedAtUTC"] = utc_now()
            (output / "status.json").write_text(json.dumps(status, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--simulator", required=True)
    parser.add_argument("--deadline-seconds", type=float, required=True)
    parser.add_argument("--diagnostics", required=True, help="Fresh directory, written only on failure")
    parser.add_argument("--min-rerun-seconds", type=float, default=300,
                        help="Seconds a crash rerun, or one without measured test durations, needs at least")
    parser.add_argument("--touch-log-seconds", type=float, default=TOUCH_LOG_LIMIT_SECONDS,
                        help="Seconds the simulator's log may take to say which touches it cancelled")
    parser.add_argument("--interrupt-grace-seconds", type=float, default=90)
    parser.add_argument("--terminate-grace-seconds", type=float, default=15)
    parser.add_argument("--report-directory", action="append", default=None)
    parser.add_argument("--core-simulator-log", default=CORE_SIMULATOR_LOG)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", args.simulator):
        parser.error("--simulator must be an exact UUID, never 'booted'")
    if args.command and args.command[0] == "--":
        args.command.pop(0)
    if not args.command:
        parser.error("Supply the xcodebuild command after --")
    if not (0 < args.deadline_seconds <= 6 * 3600 and 0 <= args.min_rerun_seconds <= 3600
            and 0 < args.touch_log_seconds <= 600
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
