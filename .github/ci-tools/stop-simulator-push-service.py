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
developer's simulator. The switch only saves processor time, so a call that
fails or hangs ends in a warning and never in a failed step.
Python 3.9+; macOS xcrun.
"""

import argparse
import os
import subprocess
import sys
import time

SERVICE = "user/foreground/com.apple.apsd"
# With the service running, one `simctl spawn` of launchctl took 3 to 37
# seconds in 23 hosted jobs of December 2026. So the callers start this script
# beside other work.
CALL_LIMIT_SECONDS = 60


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
            return False, "launchctl {} took longer than {} seconds".format(command, CALL_LIMIT_SECONDS)
    return process.returncode == 0, "launchctl {} exited {}: {}".format(
        command, process.returncode, " ".join(output.decode(errors="replace").split())[:200])


def switch_off(simulator):
    """Switch the service off; what went wrong, or None once launchd no longer has it."""
    # This comes first so that the other calls meet a calmer machine. It fails
    # in a simulator that booted with the setting and has no service to end.
    launchctl("bootout", simulator)
    stored, refusal = launchctl("disable", simulator)
    _, state = launchctl("print", simulator)
    if "Could not find service" not in state:
        return state
    return None if stored else refusal


def main():
    parser = argparse.ArgumentParser(description="Switch off the push service in a hosted runner's simulator.")
    parser.add_argument("simulator", metavar="UDID")
    simulator = parser.parse_args().simulator
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return
    started = time.monotonic()
    problem = switch_off(simulator)
    if problem:
        print("Warning: the simulator's push notification service may still run, or come back with the next "
              "boot; continuing. " + problem, file=sys.stderr)
    else:
        print("The simulator's push notification service is off; that took {:.0f} s.".format(
            time.monotonic() - started))


if __name__ == "__main__":
    main()
