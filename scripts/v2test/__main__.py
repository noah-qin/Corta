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

"""Local Corta validation. Running without arguments only prints a plan."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

sys.dont_write_bytecode = True

from inventory import ROOT, compare, inventory
from results import parse, read_baseline, read_summary, report

GROUPS = ("quick", "core", "app", "ui", "simulator", "metal", "performance", "release")
PLANS = {"app": "Unit", "simulator": "Unit", "metal": "Unit", "ui": "UI", "performance": "Release"}


def selected(group, key, row):
    if group == "quick":
        return key.startswith("scripts/")
    if group == "core":
        return row["path"].startswith("CortaTerminal/")
    if PLANS[group] not in row["plans"]:
        return False
    if group == "simulator":
        return row["path"].startswith("CortaTests/Simulator/")
    if group == "metal":
        return "supportsMetal4" in row["condition"] and "!MetalRenderTarget" not in row["condition"]
    return True


def command(group, keys, out):
    if group == "quick":
        return [sys.executable, "-B", "-m", "unittest", "discover", "-s", "scripts/tests", "-v"]
    if group == "core":
        return ["swift", "test", "--package-path", "CortaTerminal", "--no-parallel",
                "--xunit-output", str(out / "core.xml")]
    cmd = ["xcodebuild", "test", "-project", "Corta.xcodeproj", "-scheme", "Corta",
           "-destination", "platform=macOS", "-testPlan", PLANS[group],
           "-configuration", "Benchmark" if group == "performance" else "Debug",
           "-parallel-testing-enabled", "NO", "CODE_SIGN_IDENTITY=-", "CODE_SIGN_STYLE=Manual",
           "CODE_SIGNING_REQUIRED=NO", "DEVELOPMENT_TEAM=", "-resultBundlePath",
           str(out / (group + ".xcresult"))]
    if group in ("simulator", "metal"):
        cmd.extend("-only-testing:" + k for k in sorted(keys))
    return cmd


def checks(group, args):
    if group == "quick":
        return []
    issues = []
    if sys.platform != "darwin":
        issues.append("macOS required")
    for exe in (["swift"] if group == "core" else ["swift", "xcrun", "xcodebuild"]):
        if not shutil.which(exe):
            issues.append("missing " + exe)
    if not args.allow_heavy:
        issues.append("requires --allow-heavy")
    if group in ("ui", "performance"):
        if not args.allow_ui:
            issues.append("requires --allow-ui and interactive desktop")
        fixtures = os.getenv("TEST_RUNNER_CORTA_UI_FIXTURES")
        if not fixtures or not Path(fixtures).is_dir():
            issues.append("missing TEST_RUNNER_CORTA_UI_FIXTURES directory")
    return issues


def execute(group, cmd, out):
    log = out / (group + ".log")
    # Do not inherit opt-in integration, account, live simulator or device selectors.
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("CORTA_", "TEST_RUNNER_CORTA_", "SIMCTL_CHILD_CORTA_"))
           or k in ("TEST_RUNNER_CORTA_UI_FIXTURES", "TEST_RUNNER_CORTA_FEEDBACK_STAGE")}
    if group == "performance":
        for suffix in ("BASELINE", "UPLOAD", "CONSTRUCTION"):
            env["TEST_RUNNER_CORTA_" + suffix + "_OUTPUT"] = str(out / (suffix.lower() + ".txt"))
    with log.open("w") as stream:
        run = subprocess.run(cmd, cwd=ROOT, env=env, stdout=stream, stderr=subprocess.STDOUT)
    path = log
    if group == "core":
        # SwiftPM can reserve the requested path for XCTest and append
        # the testing library name for the package's Swift Testing suites.
        swift_testing = out / "core-swift-testing.xml"
        path = swift_testing if swift_testing.is_file() else out / "core.xml"
    elif group != "quick":
        path = out / (group + ".json")
        with path.open("w") as stream:
            subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path",
                            str(out / (group + ".xcresult"))], stdout=stream, check=True)
    return path, run.returncode


def save(out, obj):
    obj["head"] = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    (out / "report.json").write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n")
    lines = ["# Corta · " + obj["group"], "", "| Metric | Count |", "| --- | ---: |"]
    for key, value in obj["totals"].items():
        lines.append(f"| {key} | {value if value is not None else 'unknown'} |")
    if "ok" in obj:
        lines += ["", "**" + ("PASS" if obj["ok"] else "INCOMPLETE / FAILED") + "**"]
    if obj.get("summary"):
        lines += ["", "## xcresult summary (aggregate only)", str(obj["summary"])]
    for title in ("errors", "baseline_only", "unmatched", "new_skips", "skipped_methods", "blocked", "unobserved"):
        if obj.get(title):
            lines += ["", "## " + title] + ["- " + x for x in obj[title]]
    if obj.get("observations"):
        lines += ["", "## Non-passing observations"]
    for row in obj.get("observations", []):
        if row["status"] != "passed":
            lines.append("- " + row["status"] + " " + row["id"] + " " + row["detail"])
    for key, values in obj.get("unit_conditions", {}).items():
        lines += ["", f"Unit · {key} · {len(values)} static candidates"]
    for key, values in obj.get("diff", {}).items():
        lines += ["", f"## {key} ({len(values)})"] + ["- " + str(x) for x in values]
    for path, names in obj.get("website", {}).items():
        lines += ["", "## " + path] + ["- " + x for x in names]
    if "methods" in obj:
        lines += ["", "## Methods"]
        for k, v in sorted(obj["methods"].items()):
            tags = v["plans"] + (["parameterized"] if v.get("arguments") else [])
            lines.append(f"- `{k}` {v['path']}:{v['line']} {' '.join(tags)} {v['condition']}")
    (out / "report.md").write_text("\n".join(lines) + "\n")
    print(obj["totals"], out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", nargs="?", choices=["inventory", "plan", "doctor", "run", "report"],
                        default="plan")
    parser.add_argument("group", nargs="?", choices=GROUPS, default="quick")
    parser.add_argument("--out", type=Path, help="new directory, defaults to a temporary directory")
    parser.add_argument("--since", help="compare inventory with Git revision")
    parser.add_argument("--input", type=Path, action="append", default=[])
    parser.add_argument("--summary", type=Path, help="xcresult aggregate for context only")
    parser.add_argument("--baseline", type=Path, help="reviewed prior report for same group")
    parser.add_argument("--allow-heavy", action="store_true")
    parser.add_argument("--allow-ui", action="store_true")
    args = parser.parse_args()
    if len({p.resolve() for p in args.input}) != len(args.input):
        parser.error("duplicate input")
    if args.action == "report" and not (args.input or args.summary):
        parser.error("report needs --input")
    if args.action != "report" and args.input:
        parser.error("--input only applies to report")
    if args.action != "inventory" and args.since:
        parser.error("--since only applies to inventory")
    if args.summary and args.action != "report":
        parser.error("--summary requires report")
    baseline = read_baseline(args.baseline, args.group) if args.baseline else None
    data = inventory()
    methods = data["methods"]
    out = args.out.resolve() if args.out else Path("<fresh-directory>")
    if args.action not in ("plan", "doctor"):
        if args.out:
            out.mkdir(parents=True)
        else:
            out = Path(tempfile.mkdtemp(prefix="corta-"))
    if args.action == "inventory":
        if args.since:
            previous = inventory(args.since)
            data["since"] = args.since
            data["diff"] = compare(previous["methods"], methods)
            data["previous_unit_conditions"] = previous["unit_conditions"]
        save(out, dict(group="inventory", totals=Counter(k.split("/")[0] for k in methods), **data))
        return 0
    groups = ["quick", "core", "app", "ui", "performance"] if args.group == "release" else [args.group]
    expected, errors, blocked, rows = {}, [], [], []
    inputs = list(args.input)
    metal = args.group in ("metal", "performance", "release")
    probe = ["swift", "scripts/metal-capability.swift", "--require-metal4"]
    if metal and args.action != "report":
        print(shlex.join(probe))
    # Preflight the entire selection before running even its first group.
    # A blocked UI stage must not leave a release run building the app.
    prerequisites = {} if args.action == "report" else {g: checks(g, args) for g in groups}
    if args.action == "run" and metal:
        failures = [f"{g}: {', '.join(issues)}" for g, issues in prerequisites.items() if issues]
        if failures:
            errors.extend(failures)
        else:
            try:
                subprocess.run(probe, cwd=ROOT, check=True)
            except (OSError, subprocess.CalledProcessError) as exc:
                errors.append(str(exc))
        if errors:
            prerequisites = {g: [args.group + " preflight failed"] for g in groups}
    for group in groups:
        keys = {k: v for k, v in methods.items() if selected(group, k, v)}
        if not keys:
            raise ValueError("empty selection: " + group)
        expected.update(keys)
        if args.action == "report":
            continue
        cmd = command(group, keys, out)
        issues = prerequisites[group]
        print(group, len(keys), shlex.join(cmd))
        if args.action == "run" and not issues:
            try:
                path, code = execute(group, cmd, out)
                inputs.append(path)
                if code:
                    errors.append(f"{group} exited {code}")
            except (OSError, subprocess.CalledProcessError) as exc:
                issues.append(str(exc))
        if issues:
            blocked.extend(keys)
            errors.append(group + ": " + ", ".join(issues))
            print(errors[-1])
    if args.action == "doctor" and not errors and args.group != "quick":
        subprocess.run(["swift", "--version"], check=True)
        if args.group != "core":
            subprocess.run(["xcodebuild", "-version"], check=True)
            subprocess.run(["xcrun", "--find", "xcresulttool"], check=True)
            print("Repository Xcode pin", (ROOT / ".xcode-version").read_text().strip())
        if metal:
            subprocess.run(probe, cwd=ROOT, check=True)
    if args.action in ("plan", "doctor"):
        return int(args.action == "doctor" and bool(errors))
    summary = None
    if args.summary:
        try:
            summary = read_summary(args.summary)
            if summary["failedTests"] or summary["expectedFailures"]:
                errors.append("non-passing xcresult summary")
            if not inputs:
                errors.append("summary has no method identities")
            elif len(inputs) != 1:
                errors.append("a summary needs exactly one matching xcresult export")
        except (ValueError, OSError) as exc:
            errors.append(str(exc))
    for path in inputs:
        try:
            parsed = list(parse(path, summary=summary if len(inputs) == 1 else None))
            if not parsed:
                raise ValueError("no observations")
            rows.extend(parsed)
        except (ValueError, KeyError, OSError, ET.ParseError, TypeError) as exc:
            errors.append(f"{path}: {exc}")
    result = report(expected, rows, blocked, errors, baseline)
    if summary and args.input:
        for name, status in [("passedTests", "passed"), ("failedTests", "failed"),
                             ("skippedTests", "skipped"), ("expectedFailures", "expected_failure")]:
            if summary[name] and not any(r["status"] == status for r in rows):
                errors.append("summary outcome missing from detail: " + name)
                result["ok"] = False
    result["baseline"] = str(args.baseline) if args.baseline else None
    save(out, dict(group=args.group, summary=summary, inputs=list(map(str, inputs)), **result))
    return int(not result["ok"])


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
