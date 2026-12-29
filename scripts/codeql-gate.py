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

"""Verify CodeQL evidence before publication and separate PR findings from scan errors."""

import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

spec = importlib.util.spec_from_file_location("routing", Path(__file__).with_name("ci-docs-only.py"))
routing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(routing)


def api(path, sarif=False):
    accept = "application/sarif+json" if sarif else "application/vnd.github+json"
    endpoint = f"repos/{os.environ['GITHUB_REPOSITORY']}/code-scanning/{path}"
    return json.loads(subprocess.check_output(["gh", "api", "-H", "Accept: " + accept, endpoint]))


def git(args):
    return subprocess.check_output(["git", *args])


def validate_sarif(report, language, sha):
    if report.get("version") != "2.1.0" or len(report["runs"]) != 1:
        raise ValueError("Expected one CodeQL SARIF 2.1.0 run")
    run = report["runs"][0]
    if (run["tool"]["driver"]["name"] != "CodeQL"
            or run["automationDetails"]["id"] != f"/language:{language}/"
            or not isinstance(run.get("results"), list)):
        raise ValueError(f"Invalid CodeQL {language} run or missing results")
    for invocation in run.get("invocations", []):
        if invocation.get("executionSuccessful") is not True:
            raise ValueError("CodeQL invocation failed")
    for source in run.get("versionControlProvenance", []):
        if source.get("revisionId", sha) != sha:
            raise ValueError("Wrong source revision in SARIF")
    return len(run["results"])


def baseline(language, analysis_id, sha):
    if not re.fullmatch("[1-9][0-9]*", analysis_id):
        raise ValueError("Missing or invalid main analysis ID")
    path = "analyses/" + analysis_id
    row = api(path)
    if not routing.valid_analysis(row, language, "refs/heads/main") or row["id"] != int(analysis_id):
        raise ValueError("Invalid main analysis")
    # Recheck the exact ID supplied by the caller against the actual checkout.
    candidate = {language: (row["id"], row["commit_sha"])}
    if not routing.reusable_baselines(candidate, sha, git):
        raise ValueError("Main analysis is unrelated or its inputs changed")
    report = api(path, sarif=True)
    if validate_sarif(report, language, row["commit_sha"]) != row["results_count"]:
        raise ValueError("Incomplete main SARIF")
    report["runs"][0].pop("versionControlProvenance", None)
    return report


def verify_upload(language, upload_id, ref, sha, count):
    if not re.fullmatch("[a-zA-Z0-9-]+", upload_id):
        raise ValueError("Missing SARIF upload ID")
    # Processing and the analyses index can become visible at different times.
    for delay in (0, 2, 4, 8, 16):
        time.sleep(delay)
        rows = api("analyses?sarif_id=" + upload_id)
        if rows != []:
            break
    if not isinstance(rows, list) or len(rows) != 1:
        raise ValueError("Missing or ambiguous analysis for this upload")
    row = rows[0]
    if (not routing.valid_analysis(row, language, ref) or row["commit_sha"] != sha
            or row["sarif_id"] != upload_id or row["results_count"] != count):
        raise ValueError(f"Failed, incomplete or mismatched {language} analysis for {ref} at {sha}")
    print(f"Verified CodeQL {language} analysis {row['id']} with {count} results")


def check_alerts(ref, sha):
    match = re.fullmatch(r"refs/pull/([0-9]+)/merge", ref)
    if not match:
        raise ValueError("Expected a PR merge ref")
    rows = api(f"analyses?pr={match[1]}&tool_name=CodeQL&per_page=100")
    latest = routing.latest_analyses(rows, ref)
    for language in routing.LANGUAGES:
        if language not in latest or latest[language]["commit_sha"] != sha:
            raise ValueError(f"Missing, failed or outdated PR analysis for {language}")
    # Ask GitHub for the PR delta. Never infer new alerts from total counts,
    # severity, or a comparison of filenames and line numbers.
    path = f"alerts?pr={match[1]}&tool_name=CodeQL&state=open&per_page=100"
    page = 1
    found = []
    while True:
        alerts = api(f"{path}&page={page}")
        if not isinstance(alerts, list):
            raise ValueError("Missing PR alert response")
        for alert in alerts:
            instance = alert["most_recent_instance"]
            if (instance["ref"] != ref or instance["commit_sha"] != sha
                    or alert["tool"]["name"] != "CodeQL" or alert["state"] != "open"):
                raise ValueError("Cannot attribute alert to the current PR analysis")
            found.append(int(alert["number"]))
        if len(alerts) < 100:
            break
        page += 1
    if found:
        print(f"::error::{len(found)} open CodeQL PR alerts (all levels): {found}")
        return 1
    print("No open CodeQL alerts on this PR")
    return 0


def main():
    mode = sys.argv[1]
    sha, ref = os.environ["GITHUB_SHA"], os.environ["GITHUB_REF"]
    if git(["rev-parse", "HEAD"]).decode().strip() != sha:
        raise ValueError("Checkout does not match the event commit")
    if mode == "alerts":
        return check_alerts(ref, sha)
    language = os.environ["LANGUAGE"]
    report = Path(os.environ["RUNNER_TEMP"]) / "verified" / "upload.sarif"
    if mode == "reuse":
        data = baseline(language, os.environ["ANALYSIS_ID"], sha)
        report.parent.mkdir(exist_ok=True)
        report.write_text(json.dumps(data))
    elif mode in ("validate", "uploaded"):
        count = validate_sarif(json.loads(report.read_text()), language, sha)
        if mode == "uploaded":
            verify_upload(language, os.environ["UPLOAD_ID"], ref, sha, count)
    else:
        raise ValueError("Unknown gate mode")
    return 0


if __name__ == "__main__":
    sys.exit(main())
