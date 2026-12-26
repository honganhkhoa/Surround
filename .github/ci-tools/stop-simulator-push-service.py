#!/usr/bin/env python3
"""Switch off the push notification service in a hosted runner's booted simulator.

Usage: stop-simulator-push-service.py UDID

A simulator on a GitHub runner gets no device certificate from Apple. Its push
service, apsd, connects to Apple's server, drops the connection and connects
again, many times a second, and logs every attempt. Together with the
simulator's and the Mac's diagnosticd, which handle those lines, it took about
one of the runner's three cores in iPad UI test steps of December 2026
(TESTING.md). The UI tests run offline and never register for push.

`launchctl bootout` ends the service in the boot under way. `launchctl
disable` is stored in the simulator and holds for its later boots, whoever
starts them. `simctl boot --disabledJob=com.apple.apsd` is no substitute: it
exits 0 and the service runs all the same.

Outside GitHub Actions this does nothing, because the setting would stay in a
developer's simulator. The switch only saves processor time, so one that fails
or hangs ends in a warning and never in a failed step.
Python 3.9+; macOS xcrun.
"""

import argparse
import itertools
import os
import re
import subprocess
import sys
import time

SERVICE = "user/foreground/com.apple.apsd"
# Right after a boot a hosted runner is at its busiest. In run 51488817332
# (December 24, 2026) the three calls took 10 to 120 seconds together, each
# with a limit of 60, and in 3 of 10 UI jobs the service ran on after them: for
# the whole job in two, and until the next step's switch in the third. So a
# call gets more time, new attempts begin for four minutes, and the callers
# start this script beside other work.
CALL_LIMIT_SECONDS = 120
TRY_SECONDS = 240
PAUSE_SECONDS = 15


def launchctl(command, simulator):
    """Run one launchctl command on the service; whether it succeeded, and what it said."""
    process = subprocess.Popen(["xcrun", "simctl", "spawn", simulator, "launchctl", command, SERVICE],
                               stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    with process.stdout:
        try:
            output, _ = process.communicate(timeout=CALL_LIMIT_SECONDS)
        except subprocess.TimeoutExpired:
            process.kill()
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass  # On a loaded runner a process can outlive its SIGKILL for a while.
            return False, "{} took longer than {} seconds".format(command, CALL_LIMIT_SECONDS)
    text = output.decode(errors="replace")
    # Of a service it finds, print writes over a hundred lines.
    said = ", ".join(re.findall(r"^\t((?:state|runs|pid) = .*)$", text, re.MULTILINE)) or " ".join(text.split())[:200]
    return process.returncode == 0, "{} exited {}{}".format(command, process.returncode, said and " (" + said + ")")


def switch_off(simulator):
    """Try once; None when launchd has the setting and no longer the service, or else what each call said."""
    # bootout comes first so that the other calls meet a calmer machine. It
    # fails in a simulator that booted with the setting and has no service.
    answers = [launchctl(command, simulator) for command in ("bootout", "disable", "print")]
    if answers[1][0] and "Could not find service" in answers[2][1]:
        return None
    return "; ".join(said for _, said in answers)


def main():
    parser = argparse.ArgumentParser(description="Switch off the push service in a hosted runner's simulator.")
    parser.add_argument("simulator", metavar="UDID")
    simulator = parser.parse_args().simulator
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return
    started = time.monotonic()
    failure = ""
    for attempt in itertools.count(1):
        problem = switch_off(simulator)
        seconds = time.monotonic() - started
        if problem is None:
            print("The simulator's push notification service is off after {:.0f} s, at attempt {}.{}".format(
                seconds, attempt, failure))
            return
        failure = " Attempt {}: {}.".format(attempt, problem)
        if seconds >= TRY_SECONDS:
            print("Warning: the simulator's push notification service may still run, or come back with the next "
                  "boot; continuing after {:.0f} s.{}".format(seconds, failure), file=sys.stderr)
            return
        time.sleep(PAUSE_SECONDS)


if __name__ == "__main__":
    main()
