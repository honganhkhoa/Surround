#!/usr/bin/env python3
"""Show failed first attempts, including recoveries, in the Actions job summary."""

import argparse
import json
from pathlib import Path
import re

CAUSES = {
    "crash": "simulator crash",
    "cancelledTouch": "cancelled touch",
    "lateRelease": "late popover release",
    "queryTimeout": "query timeout",
    "lostConnection": "XCTest disconnect",
    "launchAssertion": "launch assertion timeout",
}


def identifier(value):
    # Only identifiers go into the Markdown table. Failure text, logs and
    # commands can contain arbitrary content, including fixture data.
    return value if re.fullmatch(r"[a-zA-Z0-9._/-]{1,200}", value) else "unknown"


def failed_tests(attempt):
    names = set(attempt.get("failedTestSeconds") or {})
    for failure in attempt.get("failures", []):
        if failure.get("test"):
            names.add(failure["test"].removesuffix("()"))
    # Console records can survive a timeout reading the result bundle.
    names.update(t["test"] for t in attempt.get("tests", []) if t["outcome"] == "failed")
    # Console selectors include the target. Bundle IDs start at the class,
    # which can itself be named SurroundUITests.
    return {"/".join(name.split("/")[-2:]) for name in names}


def has_stack(status, selectors, kind):
    for capture in (status.get("stacks") or {}).get("captures", []):
        if capture.get("kind") == kind and capture.get("test") in selectors:
            if any((r.get("sample") or {}).get("callGraph") is True for r in capture.get("rounds", [])):
                return True
    return False


def signals(status, first, tests):
    labels = {CAUSES.get(cause, "unclassified") for cause in (status.get("rerun") or {}).get("causes", [])}
    for failure in first.get("failures", []):
        text = (failure.get("failure") or "").lower()
        if "process main thread busy" in text:
            labels.add("busy main thread")
        if "timed out while evaluating ui query" in text:
            labels.add("query timeout")
        if "timed out while acquiring background assertion" in text:
            labels.add("launch assertion timeout")
        if text.startswith(("xctassert", "failed -")):
            labels.add("assertion")
    if first.get("stoppedAtDeadline"):
        labels.add("phase deadline")
    if first.get("consoleMarkers", {}).get("executionTimeAllowanceFailures"):
        labels.add("test timeout")
    selectors = {"SurroundUITests/" + test for test in tests}
    if selectors.intersection(first.get("appNotIdle") or {}):
        labels.add("idle wait")
    if has_stack(status, selectors, "appIdleWait"):
        labels.add("idle stack captured")
    if has_stack(status, selectors, "ownGameQuery"):
        labels.add("own-game query stack captured")
    return ", ".join(sorted(labels)) or "see diagnostics"


def incident(status):
    attempts = status["attempts"]
    first = attempts[0]
    exit_code = status.get("exitCode")
    if exit_code == 0 and len(attempts) == 1 and first["exitCode"] == 0:
        return None
    if exit_code is None:
        outcome = "incomplete"
    elif len(attempts) > 1:
        outcome = "recovered" if exit_code == 0 else "retry failed"
    else:
        outcome = "failed"
    tests = failed_tests(first)
    names = ", ".join(sorted(identifier(t) for t in tests)) or "unknown"
    seconds = " + ".join(str(round(a["elapsedSeconds"])) for a in attempts)
    return names, signals(status, first, tests), seconds, outcome


def render(root, runtime):
    rows = []
    for path in sorted(root.glob("*-Diagnostics/status.json")):
        phase = path.parent.name.removeprefix("SurroundUITests-").removesuffix("-Diagnostics")
        try:
            row = incident(json.loads(path.read_bytes()))
        except (OSError, ValueError, IndexError, KeyError, AttributeError, TypeError, OverflowError):
            row = ("unknown", "unreadable diagnostics", "unknown", "incomplete")
        if row:
            rows.append("| " + " | ".join((identifier(phase), *row)) + " |")
    if not rows:
        return ""
    return "\n".join([
        f"### {runtime} UI test incidents", "",
        "| Phase | Initially failed tests | Signals | Attempt seconds | Result |",
        "|---|---|---|---:|---|",
        *rows, "",
    ])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("runtime", choices=["iOS 18", "iOS 26", "iPadOS 18", "iPadOS 26"])
    args = parser.parse_args()
    print(render(args.root, args.runtime), end="")
