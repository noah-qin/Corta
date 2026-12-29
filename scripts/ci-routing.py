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

"""Compare V2 with the existing selector before publishing any Actions outputs."""

import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import time

CHECKS = ("core", "app", "feed", "ssh", "fuzz", "script_tests")
FULL = frozenset(CHECKS)
SCOPES = {
    "docs": set(),
    "website": set(),  # website.yml owns build and verification.
    "scripts": {"script_tests"},
    "feed": {"feed", "script_tests"},
    "ssh": {"core", "ssh", "script_tests"},
    "app": {"app"},
    "core": {"core", "app", "ssh", "fuzz"},
}
DOCS = {"README.md", "CHANGELOG.md", "CONTRIBUTING.md", "CODE_OF_CONDUCT.md",
        "SECURITY.md", "CLAUDE.md"}
SCRIPT_FILES = {
    "scripts/appcast-header.py", "scripts/check-doc-links.py", "scripts/check-pr-title.py",
    "scripts/prepare-release.py", "scripts/release-ci-evidence.py", "scripts/release_copy.py",
    "scripts/simulator/frames.py",
}


def category(path):
    if path == "docs/CONFIGURATION.md":
        return "app"  # Checked against the app's configuration schema.
    if path in DOCS or (path.startswith(("docs/", ".github/")) and path.endswith(".md")):
        return "docs"
    if path in {"appcast.xml", "scripts/verify-appcast.swift", "scripts/tests/test_appcast_formats.py"}:
        return "feed"
    if path == "scripts/verify-ssh-integration.py":
        return "ssh"
    if path in SCRIPT_FILES or (path.startswith("scripts/tests/test_") and path.endswith(".py")
                                and path != "scripts/tests/test_ci_routing.py"):
        return "scripts"
    if path.endswith(("Package.swift", "Package.resolved", ".xcconfig", ".xcodeproj/project.pbxproj",
                      ".xcscheme", ".xcode-version")) or path.startswith(".github/"):
        return "build"
    if path.startswith("website/") and path.endswith((".tsx", ".ts", ".mjs", ".json", ".css", ".md", ".lock")):
        return "website"
    if path.startswith(("CortaTerminal/Sources/", "CortaTerminal/Tests/")) and path.endswith(
            (".swift", ".c", ".h", ".md", ".in", ".txt")):
        return "core"
    if path.startswith(("Corta/", "CortaTests/", "CortaUITests/", "CortaPerformanceTests/",
                        "AppIcon.icon/", "AppIconDev.icon/", "TestPlans/")) and path.endswith(
            (".swift", ".c", ".h", ".m", ".mm", ".metal", ".json", ".png", ".svg",
             ".xcstrings", ".xcprivacy", ".xctestplan", ".txt")):
        return "app"
    return "unknown"


def plan(paths, previous):
    groups = {category(path) for path in paths}
    group = next(iter(groups)) if len(groups) == 1 else ("mixed" if groups else "full")
    candidate = SCOPES.get(group, FULL)
    # Never narrow an existing check, including when the other selector evolves.
    if not previous <= candidate:
        return group, candidate, FULL
    return group, candidate, candidate


def legacy_outputs():
    # Keep CodeQL's language/baseline policy entirely in the original entry point.
    with tempfile.TemporaryDirectory() as directory:
        output = Path(directory) / "outputs"
        subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("ci-docs-only.py"))],
                       env={**os.environ, "GITHUB_OUTPUT": str(output)}, check=True, timeout=120)
        values = dict(line.split("=", 1) for line in output.read_text().splitlines())
    if any(values[key] not in ("true", "false") for key in (*CHECKS, "docs_only")):
        raise ValueError("Invalid selector flags")
    languages = json.loads(values["languages"])
    baselines = json.loads(values["codeql_baselines"])
    if (not isinstance(languages, list) or not isinstance(baselines, dict)
            or not {"swift", "c-cpp", "python", "actions"} <= set(languages) | set(baselines)
            or set(languages) & set(baselines)
            or not all(isinstance(value, int) and value > 0 for value in baselines.values())):
        raise ValueError("Invalid CodeQL outputs")
    return values


def select():
    values = legacy_outputs()
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    # Reuse complete NUL-delimited Git diff handling, including both sides of renames.
    changed_paths = runpy.run_path(str(Path(__file__).with_name("ci-docs-only.py")))["changed_paths"]
    paths = changed_paths(os.environ["GITHUB_EVENT_NAME"], event)
    previous = {key for key in CHECKS if values[key] == "true"}
    group, candidate, selected = plan(paths, previous)
    if previous - candidate:
        print("::warning::V2 would omit legacy checks. Running full CI.")
    return values, group, previous, candidate, selected


def main():
    start = time.monotonic()
    try:
        values, group, previous, candidate, selected = select()
    except Exception as error:
        print(f"::warning::Cannot classify changes ({type(error).__name__}). Running full CI.")
        values = {"docs_only": "false", "languages": '["swift","c-cpp","python","actions"]',
                  "codeql_baselines": "{}"}
        group, previous, candidate, selected = "error", None, None, FULL

    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        for key in ("docs_only", "languages", "codeql_baselines"):
            print(f"{key}={values[key]}", file=output)
        for key in CHECKS:
            print(f"{key}={str(key in selected).lower()}", file=output)

    rows = [f"### CI routing · {group} · {time.monotonic() - start:.2f}s",
            "Scope flags before event-specific requirements", "",
            "| Selector | Checks |", "| --- | --- |"]
    for label, flags in (("Legacy", previous), ("V2", candidate), ("Effective", selected)):
        names = "unavailable" if flags is None else (", ".join(sorted(flags)) or "none")
        rows.append(f"| {label} | {names} |")
    print("\n".join(rows))
    if "GITHUB_STEP_SUMMARY" in os.environ:
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            print("\n".join(rows), file=summary)


if __name__ == "__main__":
    main()
