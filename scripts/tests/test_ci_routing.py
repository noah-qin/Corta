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

"""V2 must cover the current selector on real files as well as synthetic diffs."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


v2 = load("ci-routing")
old = load("ci-docs-only")


class RoutingTests(unittest.TestCase):
    def compare(self, paths):
        old_scope = old.scope_for_paths(paths)
        previous = {name for name in old.CHECKS if old_scope[name]}
        group, candidate, selected = v2.plan(paths, previous)
        self.assertLessEqual(previous, selected, paths)
        return selected

    def test_each_tracked_file_preserves_legacy_coverage(self):
        paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=SCRIPTS.parent)
        self.assertEqual(set(old.CHECKS), v2.FULL)
        for path in paths.decode().split("\0")[:-1]:
            self.compare([path])

    def test_single_domain(self):
        for path, expected in (
            ("README.md", set()), ("website/src/app/page.tsx", set()),
            ("website/bun.lock", set()), ("scripts/prepare-release.py", {"script_tests"}),
            ("docs/CONFIGURATION.md", {"app"}), ("Corta/Foo.swift", {"app"}),
            ("CortaTerminal/Sources/Parser.swift", {"core", "app", "ssh", "fuzz"}),
            ("scripts/verify-ssh-integration.py", {"core", "ssh", "script_tests"}),
            ("appcast.xml", {"feed", "script_tests"}),
        ):
            with self.subTest(path=path):
                self.assertEqual(self.compare([path]), expected)

    def test_only_package_test_sources_skip_the_app_and_fuzz(self):
        targets = ("CortaIPCTests", "CortaSFTPTests", "CortaTerminalTests",
                   "LicenseHeadersTests", "ReleaseCheckTests")
        paths = [f"CortaTerminal/Tests/{target}/Example.swift" for target in targets]
        self.assertEqual(self.compare(paths), {"core", "ssh"})
        for path in paths:
            self.assertEqual(self.compare([path]), {"core", "ssh"})
        for extra in ("CortaTerminal/Tests/CortaSFTPTests/Package.swift",
                      "CortaTerminal/Tests/CortaSFTPTests/Fixtures/Example.swift",
                      "CortaTerminal/Tests/CortaSFTPTests/Sample.txt",
                      "CortaTerminal/Tests/CortaSFTPTests/Test.c",
                      "CortaTerminal/Tests/CortaSFTPTests2/Test.swift",
                      "CortaTerminal/Tests/Fuzz/Fuzz.swift", "CortaTerminal/Sources/Parser.swift",
                      "Corta/Foo.swift", "README.md", ".github/workflows/ci.yml"):
            self.assertEqual(self.compare(paths + [extra]), v2.FULL, extra)
            if extra.startswith("CortaTerminal/"):
                self.assertTrue({"app", "fuzz"} <= self.compare([extra]), extra)

    def test_package_flags_only_on_agreement(self):
        path = "CortaTerminal/Tests/CortaSFTPTests/SFTPTransferTests+Downloads.swift"
        values = {key: str(key in ("core", "ssh")).lower() for key in old.CHECKS}
        values.update(docs_only="false", languages='["swift"]',
                      codeql_baselines='{"python":1, "actions":2, "c-cpp":3}')
        with patch.object(v2, "legacy_outputs", return_value=values), \
                patch.object(v2.runpy, "run_path", return_value={"changed_paths": lambda *_: [path]}):
            result = self.run_selector("pull_request", {})
            self.assertEqual(result["package_tests_only"], "true")
            self.assertEqual(result["refresh_swift"], "true")
            self.assertEqual(result["app"], "false")
            self.assertEqual(result["fuzz"], "false")
            self.assertEqual(self.run_selector("push", {})["refresh_swift"], "false")
            values["app"] = "true"
            result = self.run_selector("pull_request", {})
            self.assertEqual(result["package_tests_only"], "false")
            self.assertEqual(result["refresh_swift"], "false")
            self.assertEqual(result["app"], "true")

    def test_only_refresh_missing_swift_for_unaffected_prs(self):
        for group in ("website", "docs", "package-tests"):
            self.assertTrue(v2.can_refresh(group, {"languages": '["swift"]'}, "pull_request"))
            self.assertFalse(v2.can_refresh(group, {"languages": '["python"]'}, "pull_request"))
        for group in ("app", "core", "mixed", "error", "build", "unknown"):
            self.assertFalse(v2.can_refresh(group, {"languages": '["swift"]'}, "pull_request"))

    def test_wait_for_main_is_bounded_and_stops_on_evidence_or_completion(self):
        for result, running, elapsed in ((123, True, 30), (None, False, 0), (None, True, 1500)):
            now = [0]

            def sleep(seconds):
                now[0] += seconds

            actual = v2.wait_for_main("base", lambda: result if now[0] else None,
                                      active=lambda _: running, clock=lambda: now[0], sleep=sleep)
            self.assertEqual(actual, result)
            self.assertEqual(now[0], elapsed)

    def test_wait_requires_active_push_of_the_exact_base(self):
        run = dict(head_branch="main", head_sha="a" * 40, event="push", status="in_progress")
        with patch.dict(os.environ, GITHUB_REPOSITORY="owner/repo"), \
                patch.object(subprocess, "check_output") as api:
            for extra in ({}, {"status": "queued"}, {"status": "completed"}, {"event": "pull_request"},
                          {"head_sha": "b" * 40}, {"head_branch": "topic"}):
                api.return_value = json.dumps({"workflow_runs": [{**run, **extra}]})
                self.assertEqual(v2.active_main(run["head_sha"]), extra in ({}, {"status": "queued"}))

    def test_refresh_verifies_exact_base_and_merge_inputs(self):
        base, head = "a" * 40, "b" * 40
        event = {"pull_request": {"base": {"ref": "main", "sha": base}, "head": {"sha": head}}}
        row = dict(ref="refs/heads/main", category="/language:swift", tool={"name": "CodeQL"},
                   commit_sha=base, id=17, error="", warning="", rules_count=1, results_count=0, sarif_id="id")
        with tempfile.TemporaryDirectory() as tmp:
            payload, output = Path(tmp) / "event", Path(tmp) / "outputs"
            payload.write_text(json.dumps(event))
            with patch.dict(os.environ, GITHUB_EVENT_NAME="pull_request", GITHUB_EVENT_PATH=str(payload),
                            GITHUB_SHA="c" * 40, GITHUB_REPOSITORY="owner/repo", GITHUB_OUTPUT=str(output),
                            LANGUAGES='["swift", "python"]', BASELINES='{"actions":9,"c-cpp":2}'), \
                    patch.object(subprocess, "check_output") as command:
                def run(*responses):
                    output.write_text("")
                    command.side_effect = [b"README.md\0", *responses]
                    v2.refresh_swift()
                    return dict(line.split("=", 1) for line in output.read_text().splitlines())

                valid = json.dumps([row])
                inactive = '{"workflow_runs":[]}'
                result = run(valid, b"", b"README.md\0")
                self.assertEqual(json.loads(result["languages"]), ["python"])
                self.assertEqual(json.loads(result["baselines"]), {"actions": 9, "c-cpp": 2, "swift": 17})
                self.assertIn(base + ".." + "c" * 40, command.call_args.args[0])
                self.assertEqual(run(valid, b"", b"Corta/App.swift\0", inactive), {})
                self.assertEqual(run(valid, subprocess.CalledProcessError(1, "git"), inactive), {})
                self.assertEqual(run(json.dumps([dict(row, commit_sha=head)]), inactive), {})
                self.assertEqual(run(json.dumps([dict(row, error="failed"), row]), inactive), {})
                self.assertEqual(run(subprocess.TimeoutExpired("gh", 15)), {})
                self.assertEqual(run("bad response"), {})

    def test_full_fallback(self):
        for paths in ([], ["new"], ["website/unknown.xyz"], ["Corta/new.setting"],
                      ["CortaTerminal/Package.swift"], ["CortaTerminal/Package.resolved"],
                      ["Corta.xcodeproj/project.pbxproj"], ["scripts/ci-routing.py"],
                      [".github/workflows/ci.yml"], ["README.md", "website/src/page.tsx"],
                      ["scripts/prepare-release.py", "Corta/Test.swift"]):
            self.assertEqual(self.compare(paths), v2.FULL, paths)

    def test_disagreement_escalates_before_routing(self):
        group, proposed, effective = v2.plan(["README.md"], {"core"})
        self.assertEqual((group, proposed, effective), ("docs", set(), v2.FULL))

    def run_selector(self, event_name, event):
        with tempfile.TemporaryDirectory() as tmp:
            event_file = Path(tmp) / "event"
            output = Path(tmp) / "output"
            summary = Path(tmp) / "summary"
            event_file.write_text(json.dumps(event))
            with patch.dict(os.environ, GITHUB_EVENT_NAME=event_name, GITHUB_EVENT_PATH=str(event_file),
                            GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=str(summary)):
                v2.main()
            self.assertIn("Effective", summary.read_text())
            return dict(line.split("=", 1) for line in output.read_text().splitlines())

    def assert_full(self, result):
        for flag in v2.CHECKS:
            self.assertEqual(result[flag], "true")
        self.assertEqual(json.loads(result["languages"]), list(old.LANGUAGES))
        self.assertEqual(json.loads(result["codeql_baselines"]), {})

    def test_manual_default_and_bad_event(self):
        self.assert_full(self.run_selector("workflow_dispatch", {}))
        self.assert_full(self.run_selector("pull_request", {}))

    def test_old_classifier_crash(self):
        with patch.object(v2, "legacy_outputs", side_effect=RuntimeError):
            self.assert_full(self.run_selector("push", {}))

    def test_feed_dispatch_preserves_codeql_outputs(self):
        values = {key: "false" for key in old.CHECKS}
        values.update(feed="true", docs_only="false", languages='["python","actions","c-cpp"]',
                      codeql_baselines='{"swift": 123}')
        with patch.object(v2, "legacy_outputs", return_value=values), \
                patch.object(v2.runpy, "run_path", return_value={"changed_paths": lambda *_: ["appcast.xml"]}):
            result = self.run_selector("workflow_dispatch", {"inputs": {"scope": "changed"}})
        for key in ("languages", "codeql_baselines", "feed", "core", "app"):
            self.assertEqual(result[key], values[key])

    def test_timing_propagates_failure_and_stops_on_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / "step"
            summary = Path(tmp) / "summary"
            script.write_text("bash -c 'exit 17'\nexit 0\n")
            result = subprocess.run(["bash", SCRIPTS / "ci-time.sh", "test", script],
                                    env={**os.environ, "GITHUB_STEP_SUMMARY": str(summary)})
            self.assertEqual(result.returncode, 17)
            self.assertIn("exit 17", summary.read_text())

    def test_unit_gate_requires_real_passes_and_consistent_counts(self):
        counts = dict(totalTestCount=3, passedTests=2, failedTests=0, skippedTests=1, expectedFailures=0)
        with tempfile.TemporaryDirectory() as tmp:
            data = Path(tmp) / "summary.json"

            def check(summary):
                data.write_text(json.dumps(summary))
                return subprocess.run([sys.executable, "-B", SCRIPTS / "ci-unit-summary.py", data],
                                      text=True, capture_output=True)

            result = check(counts)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("tests: total=3 passed=2 failed=0 skipped=1 expected-failures=0", result.stdout)
            for bad in ({}, dict(counts, totalTestCount=0, passedTests=0, skippedTests=0),
                        dict(counts, passedTests=0, skippedTests=3),
                        dict(counts, passedTests=1, failedTests=1),
                        dict(counts, passedTests=1, expectedFailures=1),
                        dict(counts, totalTestCount=5), dict(counts, skippedTests=True)):
                with self.subTest(bad=bad):
                    self.assertNotEqual(check(bad).returncode, 0)
