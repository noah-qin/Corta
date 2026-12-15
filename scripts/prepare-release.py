#!/usr/bin/env python3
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

"""Prepare consistent release metadata without building or writing to GitHub."""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import subprocess
import xml.etree.ElementTree as ET

from release_copy import FIRST_BRANDED, read_copy, render_notes

FILES = (
    "Corta.xcodeproj/project.pbxproj",
    "CortaTerminal/Sources/CortaTerminal/Support/Version.swift",
    "CHANGELOG.md",
    "README.md",
)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def semver(value):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value):
        raise ValueError(f"Expected a stable semantic version, got {value!r}")
    return tuple(map(int, value.split(".")))


def setting(project, name):
    values = set(re.findall(rf"\b{name} = ([^;]+);", project))
    if len(values) != 1:
        raise ValueError(f"Project configurations disagree about {name}: {values}")
    return values.pop()


def section(changelog, version):
    match = re.search(rf"^## \[{re.escape(version)}\][^\n]*\n(.*?)(?=^## \[|^\[Unreleased\]:|\Z)",
                      changelog, re.M | re.S)
    if not match:
        raise ValueError(f"CHANGELOG has no section for {version}")
    return match.group(1).strip()


def title_suffix(title):
    if not title.isprintable():
        raise ValueError("Release title must be a single line of printable text")
    title = title.strip()
    return f" — {title}" if title else ""


def editorial(root, version, title):
    return read_copy(root, version, title) if semver(version) >= FIRST_BRANDED else None


def release_name(version, copy, title):
    if copy:
        return copy.name
    suffix = title_suffix(title)
    return f"{version}{suffix}" if suffix else f"Corta v{version}"


def prepare(root, bump="patch", date=None, title="", *, preview=False):
    suffix = title_suffix(title)
    date = date or datetime.now(timezone.utc).date().isoformat()
    paths = {name: root / name for name in FILES}
    texts = {name: path.read_text() for name, path in paths.items()}
    project = texts[FILES[0]]
    current = setting(project, "MARKETING_VERSION")
    project_build = int(setting(project, "CURRENT_PROJECT_VERSION"))
    if f'public static let string = "{current}"' not in texts[FILES[1]]:
        raise ValueError("The terminal and project versions disagree")

    # Ignore prerelease/non-version tags. Only ancestors describe this code.
    tags = [tag for tag in git("tag", "--merged", "HEAD").splitlines()
            if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag)]
    previous = max(tags, key=lambda tag: semver(tag[1:])) if tags else None
    base = max(semver(current), semver(previous[1:]) if previous else (0, 0, 0))
    # Respect a manually chosen higher version. Otherwise the default is a
    # patch; dispatch may explicitly choose a minor or major release.
    already_prepared = re.search(rf"^## \[{re.escape(current)}\]", texts["CHANGELOG.md"], re.M)
    if previous and semver(current) > semver(previous[1:]) and bump == "patch" and not already_prepared:
        version = current
    else:
        major, minor, patch = base
        version = {"patch": f"{major}.{minor}.{patch + 1}",
                   "minor": f"{major}.{minor + 1}.0",
                   "major": f"{major + 1}.0.0"}[bump]
    if git("tag", "--list", f"v{version}"):
        raise ValueError(f"Tag v{version} already exists; refusing to reuse a version")

    copy = editorial(root, version, title)
    if copy:
        suffix = title_suffix(copy.title)
    feed = ET.parse(root / "appcast.xml")
    namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
    builds = [int(node.text) for node in feed.iter(namespace + "version")]
    build = max([project_build, *builds]) + 1
    project = re.sub(r"\bMARKETING_VERSION = [^;]+;", f"MARKETING_VERSION = {version};", project)
    project = re.sub(r"\bCURRENT_PROJECT_VERSION = [^;]+;", f"CURRENT_PROJECT_VERSION = {build};", project)
    texts[FILES[0]] = project
    texts[FILES[1]] = texts[FILES[1]].replace(
        f'public static let string = "{current}"', f'public static let string = "{version}"')

    changelog = texts["CHANGELOG.md"]
    unreleased = section(changelog, "Unreleased")
    subjects = git("log", "--format=%s", f"{previous}..HEAD" if previous else "HEAD").splitlines()
    subjects = [subject for subject in subjects
                if not subject.startswith(("chore: release ", "chore: publish "))]
    notes = unreleased
    if not unreleased and subjects:
        notes += "\n\n### Commits\n\n" + "\n".join(f"- {subject}" for subject in subjects)
    notes = notes.strip() or "- Release maintenance."
    # Replace only Unreleased's body, leaving all historical notes intact.
    changelog = re.sub(r"(^## \[Unreleased\][^\n]*\n).*?(?=^## \[|^\[Unreleased\]:|\Z)",
                       lambda m: m.group(1) + f"\n## [{version}]{suffix} - {date}\n\n{notes}\n\n",
                       changelog, count=1, flags=re.M | re.S)
    repository = "https://github.com/noah-qin/Corta"
    changelog, count = re.subn(r"^\[Unreleased\]:.*$",
                             f"[Unreleased]: {repository}/compare/v{version}...main\n"
                             f"[{version}]: {repository}/releases/tag/v{version}",
                             changelog, count=1, flags=re.M)
    if count != 1:
        raise ValueError("CHANGELOG is missing its Unreleased comparison link")
    texts["CHANGELOG.md"] = changelog

    readme = texts["README.md"]
    # Historical compatibility and shell-integration instructions retain
    # their old versions; only the current download/status changes.
    start = readme.index("## Install")
    # The installation section ends at the next heading, not at a particular
    # sentence: user-facing prose can change without breaking a release.
    next_section = re.search(r"^## ", readme[start + len("## Install"):], re.M)
    end = start + len("## Install") + next_section.start() if next_section else len(readme)
    install = readme[start:end]
    install = re.sub(r"Corta-(?:[0-9]+\.[0-9]+\.[0-9]+|<version>)\.dmg", f"Corta-{version}.dmg", install)
    install, count = re.subn(r"> \*\*Release status:\*\*.*?(?=\n\n|\Z)",
                            f"> **Release status:** [{version}]({repository}/releases/tag/v{version}),\n"
                            f"> prepared on {date}. Manually running Release on `main` starts tests,\n"
                            "> build, sign and notarise the app, publish a release, and update\n"
                            "> the signed update feed. See [GitHub Releases](https://github.com/noah-qin/Corta/releases/latest)\n"
                            "> for the latest successfully published build.",
                            install, count=1, flags=re.S)
    # Version-independent instructions point to the latest published build.
    # Keep their x.y.z example unchanged; older READMEs still update in place.
    generic_download = (
        "Corta-x.y.z.dmg.sha256" in install
        and f"{repository}/releases/latest" in install
    )
    if count != 1 and not generic_download:
        raise ValueError("README is missing its release status block")
    texts["README.md"] = readme[:start] + install + readme[end:]
    if preview:
        return {
            "title": release_name(version, copy, title),
            "tag": f"v{version}", "build": build,
            "notes": render_notes(version, notes, copy, setting(project, "MACOSX_DEPLOYMENT_TARGET"),
                                  "arm64", "[SHA-256 after packaging]", "[Xcode after build]", preview=True),
            "changelog": changelog,
            "sparkle": copy.sparkle() if copy else "",
            "social": copy.social() if copy else "",
        }
    # Validate all input before writing any file.
    for name, path in paths.items():
        path.write_text(texts[name])
    return {"version": version, "tag": f"v{version}", "build": build}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bump", choices=("patch", "minor", "major"), default="patch")
    parser.add_argument("--title", default="", help="Optional assertion of the editorial title")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--github-title", metavar="TAG")
    mode.add_argument("--notes", metavar="VERSION", help="Read the technical changelog section")
    mode.add_argument("--render", metavar="VERSION", help="Render the final body using real build evidence")
    mode.add_argument("--preview", choices=("all", "notes", "changelog", "sparkle", "social", "json"),
                      nargs="?", const="all", help="Read-only release preview")
    mode.add_argument("--check-copy", action="store_true")
    for flag in ("minimum", "architectures", "sha256", "toolchain"):
        parser.add_argument("--" + flag, default="")
    args = parser.parse_args()
    root = Path.cwd()
    if args.check_copy:
        directory = root / "docs/releases"
        if not directory.is_dir():
            raise ValueError("Missing docs/releases")
        for path in sorted(directory.glob("*.md")):
            if path.name not in ("README.md", "TEMPLATE.md"):
                semver(path.stem)
                read_copy(root, path.stem)
    elif args.github_title:
        version = args.github_title.removeprefix("v")
        print(release_name(version, editorial(root, version, args.title), args.title))
    elif args.notes:
        print(section(Path("CHANGELOG.md").read_text(), args.notes))
    elif args.render:
        version = args.render
        copy = editorial(root, version, args.title)
        log = Path("CHANGELOG.md").read_text()
        if copy:
            headings = re.findall(rf"^## \[{re.escape(version)}\].*$", log, re.M)
            prefix = f"## [{version}] — {copy.title} - "
            if len(headings) != 1 or not headings[0].startswith(prefix):
                raise ValueError("Prepared CHANGELOG heading does not match release copy")
        print(render_notes(version, section(log, version), copy, args.minimum, args.architectures,
                           args.sha256, args.toolchain))
    elif args.preview:
        data = prepare(root, args.bump, title=args.title, preview=True)
        if args.preview == "json":
            print(json.dumps(data, ensure_ascii=False))
        elif args.preview == "all":
            print("# " + data["title"] + "\n\n" + data["notes"])
            print("\n## Sparkle preview\n\n" + data["sparkle"])
            print("\n## Social preview\n\n" + data["social"])
            print("\n## CHANGELOG preview\n")
            print(next(line for line in data["changelog"].splitlines()
                       if line.startswith(f"## [{data['tag'][1:]}]")))
        else:
            print(data[args.preview])
    else:
        print(json.dumps(prepare(root, args.bump, title=args.title)))


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        raise SystemExit(str(error)) from error
