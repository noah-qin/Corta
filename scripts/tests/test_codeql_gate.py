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

"""Synthetic CodeQL API and SARIF fixtures. No network or actual alerts."""

import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("gate", ROOT / "scripts/codeql-gate.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)

REF = "refs/pull/42/merge"
SHA = "a" * 40
BASE = "b" * 40


def analysis(language="swift", **overrides):
    return {"tool": {"name": "CodeQL"}, "category": f"/language:{language}",
            "ref": REF, "commit_sha": SHA, "id": 17, "sarif_id": "upload-17",
            "rules_count": 100, "results_count": 0, "error": "", "warning": "", **overrides}


def report(**overrides):
    return {"version": "2.1.0", "runs": [{
        "automationDetails": {"id": "/language:swift/"}, "tool": {"driver": {"name": "CodeQL"}},
        "results": [], "versionControlProvenance": [{"revisionId": BASE}], **overrides}]}


class EvidenceTests(unittest.TestCase):
    def test_reuse_checks_commit_and_inputs_before_removing_provenance(self):
        row = analysis(ref="refs/heads/main", commit_sha=BASE)
        with patch.object(gate, "api", side_effect=[row, report()]), \
                patch.object(gate, "git", side_effect=[b"", b"README.md\\0"]) as git:
            result = gate.baseline("swift", "17", SHA)
            self.assertNotIn("versionControlProvenance", result["runs"][0])
            self.assertEqual(git.call_args.args[0][-1], BASE + ".." + SHA)
        with patch.object(gate, "api", return_value=row), \
                patch.object(gate, "git", side_effect=[b"", b"Corta/App.swift\\0"]):
            with self.assertRaises(ValueError):
                gate.baseline("swift", "17", SHA)
        with patch.object(gate, "api", return_value=analysis()):
            with self.assertRaises(ValueError):
                gate.baseline("swift", "17", SHA)

    def test_missing_or_failed_sarif(self):
        for data in ({"version": "2.1.0", "runs": []}, report(results=None),
                     report(automationDetails={"id": "/language:python/"}),
                     report(invocations=[{"executionSuccessful": False}]),
                     report(tool={"driver": {"name": "other"}})):
            with self.subTest(data=data), self.assertRaises(ValueError):
                gate.validate_sarif(data, "swift", BASE)
        with self.assertRaises(ValueError):
            gate.validate_sarif(report(), "swift", SHA)

    @patch.object(gate.time, "sleep")
    def test_upload_requires_current_processed_evidence(self, sleep):
        with patch.object(gate, "api", side_effect=[[], [analysis(results_count=1)]]) as api:
            gate.verify_upload("swift", "upload-17", REF, SHA, 1)
            api.assert_called_with("analyses?sarif_id=upload-17")
        for rows in ([], [analysis(), analysis()], [analysis(commit_sha=BASE)],
                     [analysis(ref="refs/heads/main")], [analysis(error="failed")],
                     [analysis(warning="results ignored")], [analysis(sarif_id="earlier")],
                     [analysis(results_count=1)], [analysis(rules_count=0)], [analysis("actions")]):
            with self.subTest(rows=rows), patch.object(gate, "api", return_value=rows):
                with self.assertRaises(ValueError):
                    gate.verify_upload("swift", "upload-17", REF, SHA, 0)
        with self.assertRaises(ValueError):
            gate.verify_upload("swift", "", REF, SHA, 0)


class GateTests(unittest.TestCase):
    def setUp(self):
        self.rows = [analysis(language) for language in gate.routing.LANGUAGES]

    def test_existing_results_and_no_new_alerts(self):
        self.rows[0]["results_count"] = 2
        with patch.object(gate, "api", side_effect=[self.rows, []]) as api:
            self.assertEqual(gate.check_alerts(REF, SHA), 0)
            self.assertIn("alerts?pr=42&tool_name=CodeQL&state=open", api.call_args.args[0])

    @patch("builtins.print")
    def test_all_levels_block(self, log):
        for level in ("note", "warning", "error", "low", "medium", "high", "critical"):
            alert = {"number": 12, "tool": {"name": "CodeQL"}, "state": "open",
                     "rule": {"severity": level}, "most_recent_instance": {"ref": REF, "commit_sha": SHA}}
            with self.subTest(level=level), patch.object(gate, "api", side_effect=[self.rows, [alert]]):
                self.assertEqual(gate.check_alerts(REF, SHA), 1)
                self.assertIn("open CodeQL PR alerts", log.call_args.args[0])

    def test_stale_alert_is_not_a_current_finding_or_a_pass(self):
        stale = {"most_recent_instance": {"ref": REF, "commit_sha": BASE}}
        with patch.object(gate, "api", side_effect=[self.rows, [stale]]), self.assertRaises(ValueError):
            gate.check_alerts(REF, SHA)

    def test_no_fallback_to_stale_or_missing_evidence(self):
        for rows in ([], self.rows[:-1], [analysis(commit_sha=BASE), *self.rows],
                     [analysis(error="failed"), *self.rows]):
            with patch.object(gate, "api", return_value=rows), self.assertRaises(ValueError):
                gate.check_alerts(REF, SHA)
        with patch.object(gate, "api", side_effect=[self.rows, None]), self.assertRaises(ValueError):
            gate.check_alerts(REF, SHA)

    def test_workflow_orders_publication_and_requires_matrix_success(self):
        workflow = (ROOT / ".github/workflows/codeql.yml").read_text()
        stages = ("upload: never", "verify-swift", "verify-c", "codeql-gate.py validate",
                  "github/codeql-action/upload-sarif@", "codeql-gate.py uploaded", "codeql-gate.py alerts")
        positions = [workflow.index(stage) for stage in stages]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("needs: analyze\n    if: always()", workflow)
        self.assertIn("always() && needs.analyze.result != 'success'", workflow)
        self.assertIn("wait-for-processing: true", workflow)
        self.assertNotIn("continue-on-error", workflow)
