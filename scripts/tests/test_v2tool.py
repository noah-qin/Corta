# Copyright 2026 Noah Qin
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0

"""Offline fixtures. Never invoke Xcode, Swift, device services or a test host."""
import json
from pathlib import Path
import runpy
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

TOOL = Path(__file__).resolve().parents[1] / "v2test"
with patch.object(sys, "path", [str(TOOL), *sys.path]):
    cli = runpy.run_path(str(TOOL / "__main__.py"))
    import inventory
    import results

A = "CortaTests/Suite/f(value:)"
B = "CortaTests/Suite/g()"


def tree(*cases):
    return {"testNodes": [{"nodeType": "Test Plan", "children": [
        {"nodeType": "Unit test bundle", "name": "CortaTests", "children": [
            {"nodeType": "Test Suite", "name": "localized name", "children": list(cases)}]}]}]}


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "tests.json"

    def parse(self, obj):
        self.path.write_text(json.dumps(obj))
        return list(results.parse(self.path))

    def test_runs_and_arguments_do_not_double_count_parents(self):
        case = {"nodeType": "Test Case", "nodeIdentifier": "Suite/f(value:)",
                "name": "Pretty name", "result": "Failed", "children": [
                    {"nodeType": "Arguments", "name": "value: 1", "result": "Passed"},
                    {"nodeType": "Arguments", "name": "value: 2", "result": "Failed",
                     "children": [{"nodeType": "Failure Message", "name": "oops"}]}]}
        retry = {"nodeType": "Test Case", "nodeIdentifier": "Suite/g()", "children": [
            {"nodeType": "Test Case Run", "result": "Skipped"},
            {"nodeType": "Test Case Run", "result": "Passed"}]}
        rows = self.parse(tree(case, retry))
        self.assertIn("oops", rows[1]["detail"])
        r = results.report({A: {}, B: {}}, rows, [], [], {A})
        self.assertFalse(r["ok"])
        self.assertEqual(r["totals"]["observed_methods"], 2)
        self.assertEqual(r["totals"]["executions"], 4)
        self.assertEqual(r["totals"]["failed"], 1)
        self.assertEqual(r["new_skips"], [B])
        self.assertEqual(r["baseline_only"], [A])

    def test_url_and_xctest_names(self):
        rows = self.parse(tree({"nodeType": "Test Case", "name": "human",
                                "nodeIdentifierURL": "test://com.apple.xcode/Corta/" + A,
                                "result": "Passed"}))
        self.assertEqual(rows[0]["id"], A)
        self.assertEqual(results.resolve("Suite/g", {B}), B)
        self.assertIsNone(results.resolve("Suite/g", {B, "Other/Suite/g()"}))

    def test_missing_blocked_unmatched_and_no_baseline(self):
        rows = [results.observation(A, "blocked"), results.observation("other", "passed")]
        r = results.report({A: {}, B: {}}, rows, [], [])
        self.assertEqual(r["blocked"], [A])
        self.assertEqual(r["unobserved"], [B])
        self.assertEqual(r["unmatched"], ["other"])
        self.assertIsNone(r["new_skips"])
        self.assertEqual(r["totals"]["executions"], 0)
        self.assertFalse(r["ok"])

    def test_exact_baseline_required_for_skips(self):
        rows = [results.observation(A, "passed"), results.observation(B, "skipped")]
        for base, ok in [(None, False), ({A}, False), ({B}, True)]:
            self.assertEqual(results.report({A: {}, B: {}}, rows, [], [], base)["ok"], ok)
        for bad in [299, {}, {"group": "app", "skipped_methods": [299]},
                    {"group": "ui", "skipped_methods": [B]}]:
            self.path.write_text(json.dumps(bad))
            with self.assertRaises(ValueError):
                results.read_baseline(self.path, "app")

    def test_malformed_evidence(self):
        for obj in [[], {"testNodes": {}}, tree(1), tree({"nodeType": "Test Case"}),
                    tree({"nodeType": "Test Case", "name": "a", "result": "Unknown"}),
                    {"observations": [{"id": "", "status": "passed"}]}, {"skippedTests": 299}]:
            with self.subTest(obj=obj), self.assertRaises(ValueError):
                self.parse(obj)
        self.path.write_text("{")
        with self.assertRaises(ValueError):
            list(results.parse(self.path))

    def test_summary_is_separate(self):
        summary = dict(totalTestCount=2, passedTests=1, failedTests=0, skippedTests=1, expectedFailures=0)
        self.path.write_text(json.dumps(summary))
        self.assertEqual(results.read_summary(self.path), summary)
        with self.assertRaises(ValueError):
            list(results.parse(self.path))
        for invalid in [True, -1, 5, "2"]:
            self.path.write_text(json.dumps(dict(summary, totalTestCount=invalid)))
            with self.assertRaises(ValueError):
                results.read_summary(self.path)

    def test_summary_counts_parents_and_detects_a_truncated_export(self):
        case = {"nodeType": "Test Case", "nodeIdentifier": "Suite/f(value:)", "result": "Passed",
                "children": [{"nodeType": "Arguments", "result": "Passed", "name": str(i)}
                             for i in (1, 2)]}
        self.path.write_text(json.dumps(tree(case)))
        summary = dict(totalTestCount=1, passedTests=1, failedTests=0, skippedTests=0, expectedFailures=0)
        self.assertEqual(len(list(results.parse(self.path, summary))), 2)
        with self.assertRaisesRegex(ValueError, "case totals"):
            list(results.parse(self.path, dict(summary, totalTestCount=2, passedTests=2)))

    def test_xml_and_unittest(self):
        xml = self.path.with_suffix(".xml")
        xml.write_text('<testsuite><testcase classname="CortaTests.Suite" name="g()">'
                       '<skipped/></testcase></testsuite>')
        self.assertEqual(list(results.parse(xml))[0]["id"], B)
        xml.write_text("<broken")
        with self.assertRaises(ET.ParseError):
            list(results.parse(xml))
        log = self.path.with_suffix(".log")
        log.write_text("test_x (test_file.Tests.test_x) ... diagnostic\nok\n")
        self.assertEqual(list(results.parse(log))[0]["status"], "passed")


class InventoryTests(unittest.TestCase):
    def test_extensions_labels_conditions_and_plan(self):
        fixture = """@Suite(.enabled(if: live))
struct Example {
    // @Test func absent() {}
    @Test(arguments: [1, 2])
    func check(_ input: Int) {}
}
extension Example {
    @MainActor @Test func more() {}
}
"""
        plan = {"testTargets": [{"target": {"name": "CortaTests"}, "skippedTests": ["Example/more()"]}]}
        with patch.object(inventory, "sources", return_value=[
                ("CortaTests/a.swift", fixture), ("TestPlans/Unit.xctestplan", json.dumps(plan))]):
            m = inventory.inventory()["methods"]
        self.assertEqual(len(m), 2)
        self.assertTrue(m["CortaTests/Example/check(_:)"]["arguments"])
        self.assertEqual(m["CortaTests/Example/check(_:)"]["plans"], ["Unit"])
        self.assertEqual(m["CortaTests/Example/more()"]["plans"], [])
        self.assertIn("live", m["CortaTests/Example/more()"]["condition"])

    def test_diff(self):
        d = inventory.compare({A: {"condition": "a"}, B: {"fingerprint": "x"}},
                              {A: {"condition": "b"}, "new": {"fingerprint": "x"}})
        self.assertIn(A, d["changed"])
        self.assertEqual(d["possible_renames"], [[B, "new"]])

    def test_safety_and_filters(self):
        args = SimpleNamespace(allow_heavy=False, allow_ui=False)
        for group in cli["GROUPS"][1:]:
            self.assertIn("requires --allow-heavy", cli["checks"](group, args))
        self.assertIn("-only-testing:" + A, cli["command"]("simulator", [A], TOOL))
        self.assertIn("Benchmark", cli["command"]("performance", [A], TOOL))

    def test_plan_and_blocked_run_do_not_spawn_test_processes(self):
        sample = {"methods": {A: {"plans": ["Unit"], "path": "CortaTests/Simulator/a.swift"}}}
        with tempfile.TemporaryDirectory() as tmp, patch.object(sys, "argv", [
            "v2test", "run", "simulator", "--out", str(Path(tmp) / "out")
        ]), patch.dict(cli["main"].__globals__, {"inventory": lambda: sample}), \
                patch("subprocess.run") as run, patch("subprocess.check_output", return_value="head"), \
                patch("builtins.print"):
            self.assertEqual(cli["main"](), 1)
            result = json.loads((Path(tmp) / "out/report.json").read_text())
            self.assertEqual(result["blocked"], [A])
            self.assertEqual(result["totals"]["executions"], 0)
            sys.argv[1] = "plan"
            self.assertEqual(cli["main"](), 0)
            run.assert_not_called()

    def test_release_preflights_all_groups_before_starting_any(self):
        methods = {
            "scripts/test_x.Tests/test_x": {"plans": [], "path": "scripts/tests/test_x.py"},
            "CoreTests/X/f()": {"plans": [], "path": "CortaTerminal/Tests/CoreTests/X.swift"},
            A: {"plans": ["Unit", "UI", "Release"], "path": "CortaTests/X.swift"},
        }
        for missing_ui in (True, False):
            with self.subTest(missing_ui=missing_ui), tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "out"
                execute = unittest.mock.Mock()
                def checks(group, args):
                    return ["missing UI permission"] if missing_ui and group == "ui" else []
                with patch.dict(cli["main"].__globals__, {
                    "inventory": lambda: {"methods": methods}, "execute": execute, "checks": checks,
                }), patch.object(sys, "argv", ["v2test", "run", "release", "--out", str(out)]), \
                        patch("subprocess.run", side_effect=OSError("no Metal")) as probe, \
                        patch("subprocess.check_output", return_value="head"), patch("builtins.print"):
                    self.assertEqual(cli["main"](), 1)
                execute.assert_not_called()
                self.assertEqual(probe.call_count, 0 if missing_ui else 1)
                report = json.loads((out / "report.json").read_text())
                self.assertEqual(set(report["blocked"]), set(methods))
                self.assertEqual(report["totals"]["executions"], 0)
                self.assertIn("missing UI permission" if missing_ui else "no Metal", report["errors"][0])

    def test_core_reads_the_swift_testing_export_or_the_requested_path(self):
        with tempfile.TemporaryDirectory() as tmp, patch("subprocess.run") as run:
            out = Path(tmp)
            run.return_value.returncode = 0
            requested = out / "core.xml"
            named = out / "core-swift-testing.xml"
            cmd = cli["command"]("core", [], out)
            self.assertEqual(cmd[-1], str(requested))
            for path in (requested, named):
                path.touch()
                self.assertEqual(cli["execute"]("core", cmd, out), (path, 0))
            requested.unlink()
            self.assertEqual(cli["execute"]("core", cmd, out), (named, 0))

    def test_no_live_device_environment_inheritance(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict("os.environ", {
            "CORTA_TEST_INPUT_SERIAL": "serial", "TEST_RUNNER_CORTA_TEST_RESTART": "id"
        }), patch("subprocess.run") as run:
            cli["execute"]("simulator", ["xcodebuild"], Path(tmp))
            env = run.call_args_list[0].kwargs["env"]
            self.assertNotIn("CORTA_TEST_INPUT_SERIAL", env)
            self.assertNotIn("TEST_RUNNER_CORTA_TEST_RESTART", env)
