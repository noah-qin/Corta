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

"""Source inventory for Corta's Swift Testing, XCTest and unittest conventions."""
import ast
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[2]
ROOTS = ("CortaTerminal/Tests", "CortaTests", "CortaUITests", "CortaPerformanceTests",
         "scripts/tests", "TestPlans", "website/scripts", "scripts/simulator-runner")
TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\])*"', re.S)
DECL = re.compile(r'(?:^|(?<=@Test)|(?<=@Suite)|(?<=\)))( *)(?:(?:@(?!(?:Suite|Test)\b)\w+|private|public|final|nonisolated|static|internal) +)*'
                  r'(struct|class|extension|enum|func) +([\w.]+)', re.M)


def sources(ref):
    if ref:
        sha = subprocess.check_output(["git", "rev-parse", "--verify", "--end-of-options",
                                       ref + "^{commit}"], cwd=ROOT, text=True).strip()
        paths = subprocess.check_output(["git", "ls-tree", "-d", "--name-only", sha, "--", *ROOTS],
                                        cwd=ROOT, text=True).splitlines()
        if not paths:
            raise ValueError("revision has no Corta test directories")
        data = subprocess.check_output(["git", "archive", sha, *paths], cwd=ROOT)
        with tarfile.open(fileobj=io.BytesIO(data)) as archive:
            for f in archive:
                if f.isfile() and f.name.endswith((".swift", ".py", ".xctestplan", ".mjs")):
                    yield f.name, archive.extractfile(f).read().decode()
    else:
        for folder in ROOTS:
            for f in sorted((ROOT / folder).rglob("*")):
                if f.suffix in (".swift", ".py", ".xctestplan", ".mjs"):
                    yield str(f.relative_to(ROOT)), f.read_text()


def python_cases(path, src):
    classes = {}
    for c in ast.parse(src).body:
        if isinstance(c, ast.ClassDef):
            methods = {}
            for base in c.bases:
                methods.update(classes.get(ast.unparse(base), {}))
            methods.update({m.name: m.lineno for m in c.body
                            if isinstance(m, ast.FunctionDef) and m.name.startswith("test")})
            classes[c.name] = methods
            guards = [ast.unparse(d) for d in c.decorator_list if "skip" in ast.unparse(d)]
            for name, line in methods.items():
                yield f"scripts/{Path(path).stem}.{c.name}/{name}", dict(path=path, line=line, condition=" ".join(guards))


def swift_cases(path, src, suites):
    target = path.split("/")[2] if path.startswith("CortaTerminal/") else path.split("/")[0]
    if path.startswith("scripts/simulator-runner/"):
        target = "CortaProbeTests"
    code = TOKEN.sub(lambda m: re.sub(r'[^\n]', ' ', m[0]), src)
    # Attribute argument lists can contain nested calls, arrays and strings.
    events = re.compile(r'@(?:Suite|Test)\b|' + DECL.pattern, re.M)
    stack = []
    attrs = {}
    for match in events.finditer(code):
        if match[2] is None:
            end = match.end()
            if code[end:end+1] == "(":
                depth = 1
                end += 1
                while depth and end < len(code):
                    depth += (code[end] == "(") - (code[end] == ")")
                    end += 1
                if depth:
                    raise ValueError(f"unclosed attribute in {path}")
            attrs[match[0]] = src[match.start():end]
            continue
        _, kind, name = match.groups()
        prefix = src[src.rfind("\n", 0, match.start()) + 1:match.end()]
        spaces = re.match(" *", prefix)[0]
        while stack and stack[-1][0] >= len(spaces):
            stack.pop()
        suite = ".".join(s for _, s in stack)
        if kind != "func":
            stack.append((len(spaces), name))
            if "@Suite" in attrs:
                suites[target + "/" + ".".join(s for _, s in stack)] = attrs.pop("@Suite")
            continue
        attr = attrs.pop("@Test", "")
        if not attr and not (target in ("CortaUITests", "CortaProbeTests") and name.startswith("test")):
            continue
        start = match.end()
        sig = re.match(r'\s*\(([^)]*)\)', code[start:])
        if not sig:
            raise ValueError(f"unknown signature {path} {name}")
        labels = re.findall(r'(?:^|,)\s*(\w+)(?:\s+\w+)?\s*:', sig[1])
        signature = name + "(" + "".join(x + ":" for x in labels) + ")"
        key = "/".join(filter(None, [target, suite, signature]))
        end = re.search(r'^' + spaces + r'}', code[start:], re.M)
        body = src[start:start + end.start()] if end else src[start:].splitlines()[0]
        param = attr.partition("arguments:")[2].strip().removesuffix(")")
        if not suite:
            raise ValueError(f"unresolved suite in {path}: {name}")
        yield key, dict(path=path, line=src.count("\n", 0, match.start()) + 1,
                        arguments=param, trait=attr, runtime=sorted(set(re.findall(
                            r'XCTSkip\w*|CORTA_[A-Z_0-9]+', body))),
                        fingerprint=hashlib.sha256(body.encode()).hexdigest()[:20])
    if attrs.get("@Test"):
        raise ValueError(f"unmatched @Test in {path}")


def inventory(ref=None):
    methods, suites, plans, website = {}, {}, {}, {}
    for path, src in sources(ref):
        if path.endswith(".mjs"):
            if path.endswith(".test.mjs"):
                website[path] = re.findall(r'^test\("([^"]+)"', src, re.M)
            continue
        if path.endswith(".xctestplan"):
            plans[Path(path).stem] = json.loads(src)["testTargets"]
            continue
        rows = python_cases(path, src) if path.endswith(".py") else swift_cases(path, src, suites)
        for key, row in rows:
            if key in methods:
                raise ValueError("duplicate method " + key)
            methods[key] = row
    for key, row in methods.items():
        trait = suites.get(key.rsplit("/", 1)[0], "") + row.pop("trait", "")
        row.setdefault("condition", "")
        for guard in re.finditer(r"\.(?:enabled|disabled)\(", trait):
            tail = trait[guard.end():]
            depth = 1
            for i, char in enumerate(tail):
                depth += (char == "(") - (char == ")")
                if not depth:
                    row["condition"] += " ".join((guard[0] + tail[:i+1]).split())
                    break
        row["plans"] = []
        for plan, targets in plans.items():
            for t in targets:
                target, rest = key.split("/", 1)
                ids = {rest, rest.split("/")[0], rest.removesuffix("()")}
                if (t["target"]["name"] == target and t.get("enabled", True)
                        and ("selectedTests" not in t or ids.intersection(t["selectedTests"]))
                        and not ids.intersection(t.get("skippedTests", []))):
                    row["plans"].append(plan)
    return dict(methods=methods, plans=plans, website=website, unit_conditions=unit_conditions(methods))


def unit_conditions(methods):
    """Static candidates only. A trait does not establish an actual skip."""
    groups = {}
    for key, row in methods.items():
        guard = row["condition"]
        if "Unit" not in row["plans"] or not guard:
            continue
        if "!MetalRenderTarget.supportsMetal4" in guard:
            label = "requires_no_metal4"
        elif "MetalRenderTarget.supportsMetal4" in guard:
            label = "requires_metal4"
        elif "ProcessInfo.processInfo.environment" in guard:
            label = "environment"
        else:
            label = "other"
        groups.setdefault(label, []).append(key)
    return groups


def compare(before, after):
    removed, added = before.keys() - after.keys(), after.keys() - before.keys()
    changed = {k: {f: [before[k].get(f), after[k].get(f)]
                   for f in ("arguments", "condition", "runtime", "plans", "path")
                   if before[k].get(f) != after[k].get(f)} for k in sorted(before.keys() & after.keys())}
    signatures = [[a, b] for a in sorted(removed) for b in sorted(added)
                  if a.split("(")[0] == b.split("(")[0]]
    return dict(signature_changes=signatures, added=sorted(added), removed=sorted(removed),
                changed={k: v for k, v in changed.items() if v},
                possible_renames=[[a, b] for a in sorted(removed) for b in sorted(added)
                                  if before[a].get("fingerprint") == after[b].get("fingerprint", "-")])
