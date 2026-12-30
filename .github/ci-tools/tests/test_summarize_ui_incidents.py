#!/usr/bin/env python3
"""Exercise the job summary without launching an app or contacting GitHub."""

import importlib.util
import json
from pathlib import Path
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "summarize-ui-incidents.py"
spec = importlib.util.spec_from_file_location("summary", SCRIPT)
summary = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary)

TEST = "SurroundUITests/GameContinuityUITests/testLeavingAnalyze"
OTHER = "SurroundUITests/GameContinuityUITests/testAnother"
OWN_GAME = "SurroundUITests/SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive"


class IncidentTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.attempt = {
            "exitCode": 65, "elapsedSeconds": 182.4,
            "failures": [{"test": "GameContinuityUITests/testLeavingAnalyze()",
                          "failure": "Failed to get matching snapshots: Timed out while evaluating UI query."}],
        }
        self.status = {"exitCode": 65, "attempts": [self.attempt]}

    def report(self):
        path = self.root / "SurroundUITests-iPadOS26-Continuity-1-Diagnostics"
        path.mkdir(exist_ok=True)
        (path / "status.json").write_text(json.dumps(self.status))
        return summary.render(self.root, "iPadOS 26")

    def test_absent_records_and_clean_passes_have_no_incident_table(self):
        self.assertEqual(summary.render(self.root, "iPadOS 26"), "")
        self.status.update(exitCode=0, attempts=[{"exitCode": 0, "appNotIdle": {TEST: "warning"}}])
        self.status["stacks"] = {"captures": [{"kind": "ownGameQuery", "test": OWN_GAME,
                                             "rounds": [{"sample": {"callGraph": True}}]}]}
        self.assertEqual(self.report(), "")

    def test_recovery_shows_both_durations_and_uses_the_supervisor_verdict(self):
        self.status.update(exitCode=0, rerun={"causes": ["queryTimeout", "cancelledTouch"]})
        self.status["attempts"].append({"exitCode": 0, "elapsedSeconds": 31.1})
        self.assertIn("| cancelled touch, query timeout | 182 + 31 | recovered |", self.report())
        # A zero xcodebuild exit can still leave the supervisor without a verified result.
        self.status["exitCode"] = 1
        self.assertIn("| retry failed |", self.report())

    def test_identifies_a_missing_idle_reply_with_a_matching_call_graph(self):
        self.attempt["appNotIdle"] = {TEST: "warning"}
        self.attempt["failedTestSeconds"] = {TEST: 45}
        self.status["stacks"] = {"captures": [{"kind": "appIdleWait", "test": TEST,
                                             "rounds": [{"sample": {"callGraph": True}}]}]}
        report = self.report()
        self.assertIn("idle stack captured, idle wait, query timeout", report)
        self.assertEqual(report.count("testLeavingAnalyze"), 1)
        self.assertIn("| failed |", report)

    def test_late_release_recovery_keeps_the_original_assertion(self):
        self.attempt["failures"] = [{"test": "DemoGameUITests/testGameTakesTouchesAfterLinkOverLockedThemeDemo()",
                                     "failure": "XCTAssertTrue failed - A tap outside closes the popover"}]
        self.status.update(exitCode=0, rerun={"causes": ["lateRelease"]})
        self.status["attempts"].append({"exitCode": 0, "elapsedSeconds": 75})
        self.assertIn("| assertion, late popover release | 182 + 75 | recovered |", self.report())

    def test_same_named_target_and_class_merge_console_and_result_bundle(self):
        selector = "SurroundUITests/SurroundUITests/testExample"
        self.attempt.update(failures=[{"test": "SurroundUITests/testExample()"}],
                            failedTestSeconds={selector: 45},
                            tests=[{"test": selector, "outcome": "failed"}])
        self.assertIn("| SurroundUITests/testExample | see diagnostics |", self.report())

    def test_result_bundle_alone_keeps_the_class_for_idle_signals(self):
        selector = "SurroundUITests/SurroundUITests/testExample"
        self.attempt.update(failures=[{"test": "SurroundUITests/testExample()"}],
                            appNotIdle={selector: "warning"})
        self.status["stacks"] = {"captures": [{"kind": "appIdleWait", "test": selector,
                                             "rounds": [{"sample": {"callGraph": True}}]}]}
        self.assertIn("| SurroundUITests/testExample | idle stack captured, idle wait |", self.report())

    def test_does_not_attribute_another_tests_idle_wait_or_a_failed_sample(self):
        self.attempt["appNotIdle"] = {OTHER: "warning"}
        self.status["stacks"] = {"captures": [
            {"kind": "appIdleWait", "test": OTHER, "rounds": [{"sample": {"callGraph": True}}]},
            {"kind": "appIdleWait", "test": TEST, "rounds": [{"sample": {"callGraph": False}}]},
        ]}
        self.assertNotIn("idle", self.report())

    def test_recovered_own_game_query_reports_its_stack_separately_from_idle_waits(self):
        self.attempt["failures"][0]["test"] = "SurroundUITests/testOwnGameNavigationAndSwitchingRemainResponsive()"
        self.status["exitCode"] = 0
        self.status["attempts"].append({"exitCode": 0, "elapsedSeconds": 31.1})
        self.status["stacks"] = {"captures": [{"kind": "ownGameQuery", "test": OWN_GAME,
                                             "rounds": [{"sample": {"callGraph": True}}]}]}
        self.assertIn("| own-game query stack captured, query timeout | 182 + 31 | recovered |", self.report())

    def test_own_game_query_requires_a_call_graph_for_the_failed_test(self):
        self.status["stacks"] = {"captures": [
            {"kind": "ownGameQuery", "test": OWN_GAME, "rounds": [{"sample": {"callGraph": True}}]},
            {"kind": "ownGameQuery", "test": TEST, "rounds": [], "activityEndedBeforeRound": 1},
            {"kind": "ownGameQuery", "test": TEST, "rounds": [{"sample": {"callGraph": False}}]},
        ]}
        self.assertIn("| query timeout |", self.report())

    def test_launch_timeouts_are_named_whether_or_not_the_daemon_confirmed_recovery(self):
        self.attempt["failures"][0]["failure"] = ("Failed to get background assertion for target app with pid 123: "
                                                  "Timed out while acquiring background assertion.")
        self.assertIn("| launch assertion timeout | 182 | failed |", self.report())
        self.status.update(exitCode=0, rerun={"causes": ["launchAssertion"]})
        self.status["attempts"].append({"exitCode": 0, "elapsedSeconds": 45})
        self.assertIn("| launch assertion timeout | 182 + 45 | recovered |", self.report())

    def test_console_fallback_after_result_read_timeout(self):
        self.attempt.pop("failures")
        self.attempt["tests"] = [{"test": TEST, "outcome": "failed"}, {"test": OTHER, "outcome": "passed"}]
        self.assertIn("testLeavingAnalyze", self.report())
        self.assertNotIn("testAnother", self.report())

    def test_failed_phase_without_a_test_name(self):
        self.attempt.update(failures=[], stoppedAtDeadline=True)
        self.assertIn("| unknown | phase deadline | 182 | failed |", self.report())

    def test_partial_and_unreadable_records_do_not_hide_other_phases(self):
        path = self.root / "Earlier-Diagnostics"
        path.mkdir()
        (path / "status.json").write_text("{")
        report = self.report()
        self.assertIn("| unreadable diagnostics | unknown | incomplete |", report)
        self.assertIn("query timeout", report)
        del self.status["exitCode"]
        self.assertIn("| query timeout | 182 | incomplete |", self.report())

    def test_omits_untrusted_text_and_commands(self):
        self.attempt.update(command=["secret"], failures=[{"test": "bad|<tag>",
                            "failure": "XCTAssertTrue failed - secret\n|another row|"}])
        report = self.report()
        self.assertIn("| unknown | assertion |", report)
        self.assertNotIn("secret", report)
        self.assertNotIn("<tag>", report)


if __name__ == "__main__":
    unittest.main()
