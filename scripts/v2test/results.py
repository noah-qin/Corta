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

"""Convert evidence to individual observations. Never infer outcomes from totals."""
from collections import Counter
import json
import re
from urllib.parse import unquote
import xml.etree.ElementTree as ET

STATUS = {"passed": "passed", "success": "passed", "failed": "failed", "failure": "failed",
          "skipped": "skipped", "expected failure": "expected_failure", "blocked": "blocked", "expected_failure": "expected_failure"}


def observation(key, status, detail=""):
    if not isinstance(key, str) or not key.strip() or not isinstance(status, str):
        raise ValueError("missing test identity or status")
    if status.lower() not in STATUS:
        raise ValueError(f"unknown result {status!r} for {key}")
    return dict(id=key, status=STATUS[status.lower()], detail=str(detail))


def xcresult(nodes, target="", suite="", case="", depth=0):
    if not isinstance(nodes, list) or depth > 64:
        raise ValueError("invalid xcresult tree")
    for node in nodes:
        if not isinstance(node, dict) or not isinstance(node.get("nodeType"), str):
            raise ValueError("invalid xcresult node")
        kind = node["nodeType"]
        name = node.get("name", "")
        ident = node.get("nodeIdentifier") or name
        if not isinstance(ident, str) or not isinstance(name, str):
            raise ValueError("invalid node identifier")
        children = node.get("children", [])
        if not isinstance(children, list):
            raise ValueError("invalid children")
        if kind in ("Unit test bundle", "UI test bundle", "Test Bundle", "Test bundle"):
            yield from xcresult(children, name.removesuffix(".xctest"), depth=depth+1)
        elif kind in ("Test Suite", "Test suite"):
            yield from xcresult(children, target, ident, depth=depth+1)
        elif kind in ("Test Case", "Test Case Run", "Arguments", "Repetition", "Test Case Execution"):
            if not case and not ident:
                raise ValueError("empty test identifier")
            url = node.get("nodeIdentifierURL", "")
            if not case and isinstance(url, str) and url.startswith("test://"):
                parts = unquote(url).split("/")
                if len(parts) >= 6 and parts[-3].endswith("Tests"):
                    ident = "/".join(parts[-3:])
            key = case or (ident if "/" in ident else "/".join(filter(None, (suite, ident))))
            if target and not case and key.count("/") == 1 and not key.startswith(target + "/"):
                key = target + "/" + key
            nested = list(xcresult(children, target, suite, key, depth+1))
            if nested:
                yield from nested
                if node.get("result") == "Failed" and not any(r["status"] == "failed" for r in nested):
                    raise ValueError("failed parent with no failed child: " + key)
            else:
                if not key or key.endswith("/"):
                    raise ValueError("empty case identifier")
                reason = [c.get("name", "") for c in children if "Message" in c["nodeType"]]
                yield observation(key, node.get("result"), " ".join([name, *reason]))
        else:
            if kind in ("Failure Message", "Issue") and not case:
                raise ValueError("unattributed failure: " + name)
            if node.get("result") == "Failed" and not children:
                raise ValueError("unparsed failed node: " + name)
            yield from xcresult(children, target, suite, case, depth+1)


def check_case_totals(nodes, summary):
    # xcresult summaries count test cases, not the argument and retry nodes
    # that we retain as individual observations. Verify the two levels apart.
    counts = Counter()
    pending = list(nodes)
    while pending:
        node = pending.pop()
        if node["nodeType"] == "Test Case":
            result = node.get("result")
            if not isinstance(result, str) or result.lower() not in STATUS:
                raise ValueError("missing or invalid xcresult case result")
            counts[STATUS[result.lower()]] += 1
        else:
            pending.extend(node.get("children", []))
    expected = {"passed": summary["passedTests"], "failed": summary["failedTests"],
                "skipped": summary["skippedTests"], "expected_failure": summary["expectedFailures"]}
    if any(counts[k] != n for k, n in expected.items()) or sum(counts.values()) != summary["totalTestCount"]:
        raise ValueError("xcresult case totals do not match the supplied summary")


def parse(path, summary=None):
    data = path.read_text()
    if summary and path.suffix in (".xml", ".log"):
        raise ValueError("an xcresult summary requires testNodes JSON")
    if path.suffix == ".xml":
        if "<!DOCTYPE" in data.upper():
            raise ValueError("unexpected DTD")
        root = ET.fromstring(data)
        for test in root.iter("testcase"):
            if not test.get("name") or not test.get("classname"):
                raise ValueError("empty xUnit identity")
            if test.get("status", "run") not in ("run", "passed", "skipped", "failed"):
                raise ValueError("unknown xUnit status")
            status = ("failed" if test.find("error") is not None or test.find("failure") is not None
                      else "skipped" if test.find("skipped") is not None else test.get("status", "passed"))
            if status == "run":
                status = "passed"
            yield observation(test.attrib["classname"].replace(".", "/", 1) + "/" +
                              test.attrib["name"], status, "".join(test.itertext()).strip())
    elif path.suffix == ".log":
        pending = None
        for line in data.splitlines():
            m = re.match(r'(test\w*) \((test_\w+\.\w+)(?:\.\1)?\).*? \.\.\. (.+)', line)
            if m:
                if pending:
                    raise ValueError("missing unittest outcome " + pending)
                pending = "scripts/" + m[2] + "/" + m[1]
                line = m[3]
            if pending and re.fullmatch(r"ok|FAIL|ERROR|skipped .+", line):
                value = line.split()[0]
                yield observation(pending, {"ok": "passed", "FAIL": "failed", "ERROR": "failed",
                                            "skipped": "skipped"}[value], line)
                pending = None
        if pending:
            raise ValueError("truncated unittest log")
    else:
        obj = json.loads(data)
        if not isinstance(obj, dict):
            raise ValueError("expected JSON object")
        if "testNodes" in obj:
            yield from xcresult(obj["testNodes"])
            if summary:
                check_case_totals(obj["testNodes"], summary)
        elif isinstance(obj.get("observations"), list):
            if summary:
                raise ValueError("an xcresult summary requires testNodes JSON")
            if obj.get("errors") or obj.get("blocked") or obj.get("unmatched"):
                raise ValueError("cannot replay a report with errors or blocked tests")
            for row in obj["observations"]:
                if not isinstance(row, dict):
                    raise ValueError("invalid observation")
                yield observation(row["id"], row["status"], row.get("detail", ""))
        else:
            raise ValueError("need test-results tests JSON, summary alone has no identities")


def resolve(raw, methods):
    key = unquote(raw).strip("/")
    key = key.partition("/case/")[0]
    # Swift Testing xUnit writers can append argument values to a signature.
    if ") → " in key:
        key = key.split(" → ", 1)[0]
    if key in methods:
        return key
    # Bare XCTest names and bundle-less exports are safe only if unambiguous.
    matches = [k for k in methods if any(k == x or k.endswith("/" + x)
                                        for x in (key, key + "()"))]
    return matches[0] if len(matches) == 1 else None


def report(methods, rows, blocked, errors, baseline=None):
    seen, skipped, unknown = set(), set(), set()
    counts = Counter()
    blocked = set(blocked)
    for row in rows:
        key = resolve(row["id"], methods)
        if not key:
            unknown.add(row["id"])
            continue
        row["id"] = key
        if row["status"] == "blocked":
            blocked.add(key)
            continue
        counts[row["status"]] += 1
        seen.add(key)
        if row["status"] == "skipped":
            skipped.add(key)
    if blocked & seen:
        errors.append("conflicting blocked and executed identities")
        blocked -= seen
    missing = methods.keys() - seen - blocked
    new = None if baseline is None else sorted(skipped - baseline)
    totals = dict(methods=len(methods), observed_methods=len(seen), executions=sum(counts.values()),
                  passed=counts["passed"], failed=counts["failed"], skipped=counts["skipped"],
                  expected_failures=counts["expected_failure"], blocked=len(blocked),
                  unobserved=len(missing), new_skips=None if new is None else len(new))
    ok = bool(counts["passed"]) and not (errors or unknown or missing or blocked or counts["failed"]
                                or counts["expected_failure"] or (skipped if new is None else new))
    return dict(ok=ok, baseline_only=None if baseline is None else sorted(baseline - skipped), totals=totals, skipped_methods=sorted(skipped), new_skips=new,
                blocked=sorted(blocked), unobserved=sorted(missing), unmatched=sorted(unknown),
                errors=errors, observations=rows)


def read_summary(path):
    obj = json.loads(path.read_text())
    keys = ("totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures")
    if not isinstance(obj, dict) or any(type(obj.get(k)) is not int or obj[k] < 0 for k in keys):
        raise ValueError("invalid xcresult summary")
    if obj[keys[0]] != sum(obj[k] for k in keys[1:]):
        raise ValueError("inconsistent xcresult summary")
    return {k: obj[k] for k in keys}


def read_baseline(path, group):
    old = json.loads(path.read_text())
    if (not isinstance(old, dict) or old.get("group") != group or
            not isinstance(old.get("skipped_methods"), list) or
            not all(isinstance(k, str) and k.count("/") == 2 for k in old["skipped_methods"])):
        raise ValueError("bad baseline or wrong group")
    return set(old["skipped_methods"])
