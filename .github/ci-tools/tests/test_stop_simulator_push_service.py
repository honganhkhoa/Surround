#!/usr/bin/env python3
"""Exercise the push service switch with a fake xcrun, so no simulator is needed."""

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "stop-simulator-push-service.py"
spec = importlib.util.spec_from_file_location("push_service", SCRIPT)
push_service = importlib.util.module_from_spec(spec)
spec.loader.exec_module(push_service)

UDID = "01234567-89AB-CDEF-0123-456789ABCDEF"
CALLS = ["simctl spawn {} launchctl {} user/foreground/com.apple.apsd".format(UDID, command)
         for command in ("bootout", "disable", "print")]
# launchctl's answers in hosted iPadOS 18.6 and 26.5 simulators.
GONE = 'echo "Bad request."; echo "Could not find service \\"com.apple.apsd\\" in domain for uid: 501"; exit 113'
RUNNING = ('printf "user/501/com.apple.apsd = {\\n\\tactive count = 4\\n\\tstate = running\\n'
           '\\t\\tstate = active\\n\\tpid = 42\\n}\\n"')
# The background process keeps the output open after its parent is stopped.
HANG = "sleep 20 & wait"


class PushServiceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def switch_off(self, bootout="exit 0", disable="exit 0", show=GONE, hosted="true", try_seconds=0, limit=30):
        """Run the script with shell code for each launchctl command; its output, warnings and calls.
        The code finds the number of the attempt in $attempt."""
        calls = self.folder / "calls"
        calls.write_text("")
        xcrun = self.folder / "xcrun"
        xcrun.write_text('#!/bin/sh\necho "$*" >> "{0}"\nattempt=$(grep -c bootout "{0}")\ncase "$5" in\n'
                         'bootout) {1} ;;\ndisable) {2} ;;\nprint) {3} ;;\n'
                         'esac\n'.format(calls, bootout, disable, show))
        xcrun.chmod(0o755)
        output, warnings = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, PATH="{}:{}".format(self.folder, os.environ["PATH"])), \
                mock.patch("sys.argv", [str(SCRIPT), UDID]), \
                mock.patch.multiple(push_service, CALL_LIMIT_SECONDS=limit, TRY_SECONDS=try_seconds,
                                    PAUSE_SECONDS=0.01), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(warnings):
            os.environ.pop("GITHUB_ACTIONS", None)
            if hosted is not None:
                os.environ["GITHUB_ACTIONS"] = hosted
            push_service.main()  # An exception or an exit here would be a failed script.
        return output.getvalue(), warnings.getvalue(), calls.read_text().splitlines()

    def test_ends_the_service_and_stores_the_setting(self):
        output, warnings, calls = self.switch_off()
        self.assertRegex(output, r"push notification service is off after \d+ s, at attempt 1\.$")
        self.assertEqual(warnings, "")
        self.assertEqual(calls, CALLS)

    def test_a_simulator_that_booted_without_the_service_is_off_too(self):
        output, warnings, calls = self.switch_off(bootout='echo "Boot-out failed: 3: No such process"; exit 3')
        self.assertIn("push notification service is off", output)
        self.assertEqual(warnings, "")
        self.assertEqual(calls, CALLS)

    def test_a_developers_simulator_keeps_its_service(self):
        for hosted in (None, "", "false"):
            with self.subTest(hosted=hosted):
                self.assertEqual(self.switch_off(hosted=hosted), ("", "", []))

    def test_tries_again_until_the_service_is_gone(self):
        for first, reason in (
                ({"show": '[ $attempt -gt 2 ] || {{ {}; exit 0; }}; {}'.format(RUNNING, GONE)},
                 "bootout exited 0; disable exited 0; print exited 0 (state = running, pid = 42)"),
                ({"disable": '[ $attempt -gt 2 ] || { echo Unknown domain; exit 125; }'},
                 "bootout exited 0; disable exited 125 (Unknown domain); print exited 113 (Bad request.")):
            with self.subTest(reason):
                output, warnings, calls = self.switch_off(try_seconds=60, **first)
                self.assertRegex(output, r"push notification service is off after \d+ s, at attempt 3\. ")
                self.assertIn(" Attempt 2: " + reason, output)
                self.assertEqual(warnings, "")
                self.assertEqual(calls, CALLS * 3)

    def test_gives_up_with_a_warning(self):
        for answers, reason in (({"disable": "echo Unknown domain; exit 125"}, "disable exited 125 (Unknown domain)"),
                                ({"show": RUNNING}, "print exited 0 (state = running, pid = 42)"),
                                ({"show": "echo Unable to lookup in current state: Shutdown; exit 149"},
                                 "print exited 149 (Unable to lookup in current state: Shutdown)")):
            with self.subTest(reason):
                output, warnings, calls = self.switch_off(**answers)
                self.assertEqual(output, "")
                self.assertIn("Warning: the simulator's push notification service may still run", warnings)
                self.assertIn(reason, warnings)
                self.assertEqual(calls, CALLS)

    def test_a_hanging_call_is_stopped_at_its_limit(self):
        started = time.monotonic()
        output, warnings, _ = self.switch_off(bootout=HANG, disable=HANG, show=HANG, limit=1)
        self.assertEqual(output, "")
        self.assertIn(" Attempt 1: bootout took longer than 1 seconds; disable took longer than 1 seconds; "
                      "print took longer than 1 seconds.", warnings)
        # A first call that is cut off, as on a busy runner: the next attempt still ends the service.
        output, warnings, _ = self.switch_off(bootout='[ $attempt -gt 1 ] || { ' + HANG + '; }',
                                              show='[ $attempt -gt 1 ] || {{ {}; exit 0; }}; {}'.format(RUNNING, GONE),
                                              limit=1, try_seconds=60)
        self.assertIn(", at attempt 2. Attempt 1: bootout took longer than 1 seconds; disable exited 0; "
                      "print exited 0 (state = running, pid = 42).", output)
        self.assertEqual(warnings, "")
        self.assertLess(time.monotonic() - started, 15)


if __name__ == "__main__":
    unittest.main()
