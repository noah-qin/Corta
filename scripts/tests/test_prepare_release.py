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

"""Exercise real Git history and release file updates in isolated fixtures."""

import importlib.util
import json
import os
from pathlib import Path
import shutil
import sys
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("prepare_release", SCRIPTS / "prepare-release.py")
release = importlib.util.module_from_spec(spec)
sys.path.insert(0, str(SCRIPTS))
try:
    spec.loader.exec_module(release)
finally:
    sys.path.pop(0)


class PrepareReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.original = Path.cwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, self.original)
        self.addCleanup(self.temporary.cleanup)
        for name in release.FILES:
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
        (self.root / release.FILES[0]).write_text(
            "MARKETING_VERSION = 1.2.3;\nCURRENT_PROJECT_VERSION = 6;\n" * 2)
        (self.root / release.FILES[1]).write_text('public static let string = "1.2.3"\n')
        (self.root / "CHANGELOG.md").write_text(
            "# Changelog\n\n## [Unreleased]\n\n### Fixed\n\n- Recovery.\n\n"
            "## [1.2.3] — 2026-01-01\n\n- Old changes.\n\n"
            "[Unreleased]: https://github.com/noah-qin/Corta/compare/v1.2.3...main\n"
            "[1.2.3]: https://github.com/noah-qin/Corta/releases/tag/v1.2.3\n")
        (self.root / "README.md").write_text(
            "## Install\n\nRequires macOS 26.0; Intel last supported in [1.0.1](old).\n"
            "shasum -a 256 -c Corta-1.2.3.dmg.sha256\nopen Corta-1.2.3.dmg\n\n"
            "> **Release status:** [1.2.3](tag),\n> published yesterday.\n\n"
            "For updates, install 1.1.1 shell integration.\n")
        (self.root / "appcast.xml").write_text(
            '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
            '<channel><item><sparkle:version>9</sparkle:version></item></channel></rss>')
        self.git("init", "-q")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "commit.gpgSign", "false")
        self.git("config", "tag.gpgSign", "false")
        self.commit("initial release")
        self.git("tag", "v1.2.3")
        self.commit("fix: recover $HOME and `literal`", empty=True)

    def git(self, *args):
        return subprocess.check_output(["git", *args], text=True, stderr=subprocess.DEVNULL).strip()

    def commit(self, message, empty=False):
        self.git("add", ".")
        self.git("commit", "-qm", message, *(('--allow-empty',) if empty else ()))

    def prepare(self, bump="patch"):
        return release.prepare(self.root, bump, "2026-10-06")

    def branded(self):
        copy = self.root / "docs/releases/1.9.0.md"
        copy.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(SCRIPTS.parent / "docs/releases/1.9.0.md", copy)
        for name in release.FILES[:2]:
            path = self.root / name
            path.write_text(path.read_text().replace("1.2.3", "1.8.2"))
        project = self.root / release.FILES[0]
        project.write_text(project.read_text() + "MACOSX_DEPLOYMENT_TARGET = 26.0;\n")
        self.git("tag", "v1.8.2")
        return copy

    def cli(self, *args):
        return subprocess.check_output(["python3", "-B", str(SCRIPTS / "prepare-release.py"), *args], text=True)

    def test_approved_copy_and_offline_preview_match_final_notes(self):
        import hashlib
        copy = self.branded()
        self.assertEqual(hashlib.sha256(copy.read_bytes()).hexdigest(),
                         "d0503cf9a63bda75a1c0a6c643d25a5aea6a6ff32269a749fddb3a37ea86ab51")
        log = self.root / "CHANGELOG.md"
        log.write_text(log.read_text().replace("- Recovery.", "- Recovery.\n\n### Contributors\n\n- [Ada](url)."))
        before = {name: (self.root / name).read_bytes() for name in release.FILES}
        preview = json.loads(self.cli("--preview", "json", "--bump", "minor"))
        self.assertEqual(before, {name: (self.root / name).read_bytes() for name in release.FILES})
        self.assertEqual(preview["title"], "1.9.0 — Efficiency & Control")
        self.assertEqual(preview["tag"], "v1.9.0")
        self.assertEqual(preview["build"], 10)
        self.assertEqual(preview["title"], self.cli("--github-title", "v1.9.0").strip())
        self.assertEqual(preview["sparkle"].count("\n- "), 5)
        self.assertTrue(preview["sparkle"].startswith("Work faster. Stay in control."))
        self.assertIn("/releases/tag/v1.9.0", preview["social"])
        intro = copy.read_text().split("\n\n", 1)[1].rstrip()
        self.assertTrue(preview["notes"].startswith(intro + "\n\n## Full Changelog"))
        self.assertEqual(preview["notes"].count("### Highlights"), 1)
        self.assertNotIn("## Corta v", preview["notes"])
        self.assertEqual(preview["notes"].count("[Ada](url)"), 1)
        self.assertEqual(preview["notes"].count("- Recovery."), 1)
        self.assertIn("## [1.9.0] — Efficiency & Control - ", preview["changelog"])
        self.assertIn("## [1.2.3] — 2026-01-01", preview["changelog"])
        self.cli("--bump", "minor", "--title=Efficiency & Control")
        self.assertEqual(log.read_text(), preview["changelog"])
        args = ["--render", "1.9.0", "--minimum", "26.0", "--architectures", "arm64",
                "--sha256", "c" * 64, "--toolchain", "Xcode 27.3 (27C47)"]
        rendered = self.cli(*args)
        self.assertEqual(rendered.strip(), preview["notes"].replace("[SHA-256 after packaging]", "c" * 64)
                         .replace("[Xcode after build]", "Xcode 27.3 (27C47)"))
        for required in ("Requires macOS 26.0 or later on a Mac with Apple silicon.",
                         "shasum -a 256 -c Corta-1.9.0.dmg.sha256", "SHA-256  " + "c" * 64,
                         "Built with Xcode 27.3 (27C47)", "drag Corta into Applications",
                         "blob/v1.9.0/CHANGELOG.md"):
            self.assertIn(required, rendered)
        for invalid in (args[:-2], args + ["--title=Other"]):
            with self.assertRaises(subprocess.CalledProcessError):
                self.cli(*invalid)
        log.write_text(log.read_text().replace("Efficiency & Control", "Wrong"))
        with self.assertRaises(subprocess.CalledProcessError):
            self.cli(*args)

    def test_branded_patch_with_quotes_dash_and_no_closing(self):
        copy = self.branded()
        copy.unlink()
        name = '“Focus” & Flow — Editor\'s Choice'
        copy.with_name("1.9.1.md").write_text(
            f"# 1.9.1 — {name}\n\n**Keep moving.**\n\nFind your place.\n\n"
            "### Highlights\n\n- **Focus** — Stay on task.\n")
        self.git("tag", "v1.9.0")
        self.assertEqual(self.prepare()["version"], "1.9.1")
        self.assertEqual(self.cli("--github-title", "v1.9.1").strip(), "1.9.1 — " + name)
        self.assertIn(f"## [1.9.1] — {name} - 2026-10-06", Path("CHANGELOG.md").read_text())

    def test_bad_branded_copy_fails_before_writes(self):
        copy = self.branded()
        good = copy.read_text()
        before = {name: (self.root / name).read_bytes() for name in release.FILES}
        for title in ("Other", " ", "Other\nTitle", "$(false)"):
            with self.assertRaises(ValueError):
                release.prepare(self.root, "minor", title=title)
        for old, bad in (("1.9.0", "1.9.1"), ("Efficiency & Control", ""),
                         ("Efficiency & Control", "v1.9.0 Again"), ("Efficiency & Control", "A\nB"),
                         ("Efficiency & Control", "[Bad](url)"), ("Efficiency & Control", "A\u202eB"),
                         ("### Highlights", "## Wrong"), ("**Faster Search**", "*Faster Search**"),
                         ("Work faster.", "Work\tfast."), ("Work faster.", "<script>")):
            copy.write_text(good.replace(old, bad))
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                self.prepare("minor")
        copy.rename(copy.with_name("1.9.1.md"))
        with self.assertRaisesRegex(ValueError, "1.9.0.md"):
            self.prepare("minor")
        self.assertEqual(before, {name: (self.root / name).read_bytes() for name in release.FILES})

    def test_repeated_names_or_taglines_are_rejected(self):
        path = self.branded()
        other = path.with_name("1.9.1.md")
        for old, new in (("Efficiency & Control", "Refinements"), ("Work faster.", "Focus.")):
            other.write_text(path.read_text().replace("1.9.0", "1.9.1").replace(old, new))
            with self.assertRaisesRegex(ValueError, "repeated"):
                self.prepare("minor")

    def test_branded_rehearsal_and_safe_title_transport(self):
        self.branded()
        scripts = self.root / "scripts"
        scripts.mkdir()
        for name in ("prepare-release.py", "release_copy.py"):
            shutil.copy(SCRIPTS / name, scripts)
        env = dict(os.environ, GITHUB_RUN_ID="19", GITHUB_OUTPUT="out", DRY_RUN="true", BUMP="minor")
        command = ["bash", str(SCRIPTS / "prepare-release.sh")]
        refs = self.git("show-ref")
        result = subprocess.run(command, env=dict(env, RELEASE_TITLE="$(touch marker)"), capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(Path("marker").exists())
        subprocess.run(command, check=True, env=env)
        self.assertIn("tag=v1.9.0", Path("out").read_text())
        self.assertIn("Efficiency & Control", Path("rehearsal.patch").read_text())
        self.assertEqual(self.git("show-ref"), refs)
        workflow = (SCRIPTS.parent / ".github/workflows/release.yml").read_text()
        for line in workflow.splitlines():
            if "inputs.title" in line:
                self.assertEqual(line.strip(), "RELEASE_TITLE: ${{ inputs.title }}")
        self.assertIn('bash scripts/publish-draft.sh "$TAG" "$name"', workflow)
        self.assertIn('--render "$VERSION" --title="$RELEASE_TITLE"', workflow)

    def test_optional_title(self):
        title = "  Efficiency & Control  "
        result = release.prepare(self.root, "minor", "2026-10-06", title=title)
        self.assertEqual(result["tag"], "v1.3.0")
        log = (self.root / "CHANGELOG.md").read_text()
        self.assertIn("## [1.3.0] — Efficiency & Control - 2026-10-06", log)
        self.assertIn("- Recovery.", release.section(log, "1.3.0"))
        for value, expected in [(title, "1.3.0 — Efficiency & Control"), (" ", "Corta v1.3.0")]:
            name = subprocess.check_output(
                ["python3", "-B", str(SCRIPTS / "prepare-release.py"), "--github-title",
                 result["tag"], "--title", value], text=True)
            self.assertEqual(name.strip(), expected)

    def test_multiline_title_rejected(self):
        with self.assertRaisesRegex(ValueError, "single line"):
            release.prepare(self.root, title="Topic\n## [Unreleased]")

    def test_patch_keeps_all_versions_and_builds_consistent(self):
        self.assertEqual(self.prepare(), {"version": "1.2.4", "tag": "v1.2.4", "build": 10})
        project = (self.root / release.FILES[0]).read_text()
        self.assertEqual(project.count("MARKETING_VERSION = 1.2.4;"), 2)
        self.assertEqual(project.count("CURRENT_PROJECT_VERSION = 10;"), 2)
        self.assertIn('string = "1.2.4"', (self.root / release.FILES[1]).read_text())
        changelog = (self.root / "CHANGELOG.md").read_text()
        self.assertIn("## [Unreleased]\n\n## [1.2.4] - 2026-10-06", changelog)
        self.assertIn("- Recovery.", release.section(changelog, "1.2.4"))
        self.assertNotIn("### Commits", release.section(changelog, "1.2.4"))
        self.assertNotIn("fix: recover $HOME and `literal`", release.section(changelog, "1.2.4"))
        self.assertEqual(release.section(changelog, "1.2.3"), "- Old changes.")
        readme = (self.root / "README.md").read_text()
        self.assertIn("Corta-1.2.4.dmg.sha256", readme)
        self.assertIn("[1.0.1](old)", readme)
        self.assertIn("1.1.1 shell integration", readme)

    def test_readme_dmg_placeholder_is_synchronized(self):
        path = self.root / "README.md"
        path.write_text(path.read_text().replace("Corta-1.2.3.dmg", "Corta-<version>.dmg"))
        self.prepare()
        self.assertIn("Corta-1.2.4.dmg.sha256", path.read_text())
        self.assertNotIn("Corta-<version>.dmg", path.read_text())

    def test_explicit_minor(self):
        self.assertEqual(self.prepare("minor")["version"], "1.3.0")

    def test_current_readme_layout_has_no_release_prose_dependency(self):
        readme = (Path(__file__).resolve().parents[2] / "README.md").read_text()
        path = self.root / "README.md"
        path.write_text(readme)
        self.prepare()
        self.assertEqual(path.read_text(), readme)
        self.assertIn("Corta-x.y.z.dmg.sha256", path.read_text())

    def test_generic_readme_requires_a_latest_release_link(self):
        path = self.root / "README.md"
        path.write_text("## Install\n\nCorta-x.y.z.dmg.sha256\n\n## First steps\n")
        before = {name: (self.root / name).read_text() for name in release.FILES}
        with self.assertRaisesRegex(ValueError, "release status"):
            self.prepare()
        self.assertEqual({name: (self.root / name).read_text() for name in release.FILES}, before)

    def test_explicit_major(self):
        directory = self.root / "docs/releases"
        directory.mkdir(parents=True)
        (directory / "2.0.0.md").write_text(
            "# 2.0.0 — Next\n\n**Make it simple.**\n\nA simpler interface.\n\n"
            "### Highlights\n\n- **Settings** — Find controls sooner.\n")
        self.assertEqual(self.prepare("major")["version"], "2.0.0")

    def test_numeric_tag_order_ignores_prereleases(self):
        self.git("tag", "v1.2.9")
        self.git("tag", "v1.2.10")
        self.git("tag", "v9.0.0-beta")
        self.assertEqual(self.prepare()["version"], "1.2.11")

    def test_manually_chosen_higher_version_is_respected(self):
        for name in release.FILES[:2]:
            path = self.root / name
            path.write_text(path.read_text().replace("1.2.3", "1.3.0"))
        self.assertEqual(self.prepare()["version"], "1.3.0")

    def test_new_push_after_failed_preparation_gets_a_new_section(self):
        self.prepare()
        self.commit("chore: release 1.2.4")
        self.commit("fix: resolve signing failure", empty=True)
        self.assertEqual(self.prepare()["version"], "1.2.5")
        changelog = (self.root / "CHANGELOG.md").read_text()
        self.assertEqual(changelog.count("## [1.2.4]"), 1)
        self.assertIn("### Commits", release.section(changelog, "1.2.5"))
        self.assertIn("fix: resolve signing failure", release.section(changelog, "1.2.5"))
        self.assertNotIn("### Commits", release.section(changelog, "1.2.4"))

    def test_empty_unreleased_still_collects_commits(self):
        path = self.root / "CHANGELOG.md"
        path.write_text(path.read_text().replace("### Fixed\n\n- Recovery.\n\n", ""))
        self.commit("chore: publish 1.2.3 to the update feed", empty=True)
        self.prepare()
        notes = release.section(path.read_text(), "1.2.4")
        self.assertIn("### Commits", notes)
        self.assertIn("fix: recover", notes)
        self.assertNotIn("chore: publish", notes)

    def test_notes_cli_reads_both_heading_styles(self):
        self.prepare()
        for version, expected in (("1.2.4", "- Recovery."), ("1.2.3", "- Old changes.")):
            result = subprocess.run(["python3", "-B", str(SCRIPTS / "prepare-release.py"),
                                     "--notes", version], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(expected, result.stdout)
            self.assertNotIn("### Commits", result.stdout)

    def test_invalid_metadata_does_not_partially_update_files(self):
        path = self.root / "CHANGELOG.md"
        path.write_text(path.read_text().replace("[Unreleased]:", "[Missing]:"))
        before = {name: (self.root / name).read_bytes() for name in release.FILES}
        with self.assertRaisesRegex(ValueError, "comparison link"):
            self.prepare()
        self.assertEqual(before, {name: (self.root / name).read_bytes() for name in release.FILES})

    def test_disagreeing_project_configurations_fail(self):
        path = self.root / release.FILES[0]
        path.write_text(path.read_text() + "MARKETING_VERSION = 1.2.2;\n")
        with self.assertRaisesRegex(ValueError, "disagree"):
            self.prepare()

    def test_first_release_without_tags(self):
        self.git("tag", "-d", "v1.2.3")
        self.assertEqual(self.prepare()["version"], "1.2.4")

    def test_rehearsal_changes_no_git_refs_and_creates_transferable_patch(self):
        (self.root / "scripts").mkdir()
        shutil.copy(SCRIPTS / "prepare-release.py", self.root / "scripts")
        shutil.copy(SCRIPTS / "release_copy.py", self.root / "scripts")
        refs = self.git("show-ref")
        output = self.root / "output.txt"
        environment = dict(os.environ, DRY_RUN="true", BUMP="patch", GITHUB_OUTPUT=str(output),
                           GITHUB_RUN_ID="42")
        result = subprocess.run(["bash", str(SCRIPTS / "prepare-release.sh")],
                                env=environment, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.git("show-ref"), refs)
        self.assertIn("tag=v1.2.4", output.read_text())
        self.assertIn("published=false", output.read_text())
        self.git("restore", ".")
        self.git("apply", "rehearsal.patch")
        self.assertIn('string = "1.2.4"', (self.root / release.FILES[1]).read_text())

    def automatic_fixture(self):
        """Mock only GitHub; branching, commits, push and fetch use real Git."""
        remote = self.root / "remote.git"
        self.git("init", "--bare", str(remote))
        self.git("branch", "-M", "main")
        self.git("remote", "add", "origin", str(remote))
        self.git("push", "-q", "origin", "main", "--tags")
        scripts = self.root / "scripts"
        scripts.mkdir()
        shutil.copy(SCRIPTS / "prepare-release.py", scripts)
        shutil.copy(SCRIPTS / "release_copy.py", scripts)
        shutil.copy(SCRIPTS / "check-pr-title.py", scripts)
        binaries = self.root / "bin"
        binaries.mkdir()
        gh = binaries / "gh"
        gh.write_text('''#!/usr/bin/env python3
import json, os, pathlib, subprocess, sys
args = sys.argv[1:]
path = pathlib.Path('github-state.json')
state = json.loads(path.read_text()) if path.exists() else {}
def git(*args):
    return subprocess.check_output(['git', *args], text=True).strip()
if args[:2] == ['pr', 'list']:
    print('1' if state else '')
elif args[:2] == ['pr', 'create']:
    state = {'state': 'OPEN', 'head': git('rev-parse', 'HEAD'), 'ci': 0}
    print('https://example.invalid/pull/1')
elif args[:2] == ['pr', 'view']:
    field = args[args.index('--json') + 1]
    print({'number': '1', 'state': state.get('state'), 'headRefOid': state.get('head'),
           'mergeCommit': state.get('head')}[field])
elif args[:2] == ['workflow', 'run']:
    state['ci'] += 1
elif args[:2] == ['run', 'list'] and '--status' in args:
    if state.get('list_error'):
        sys.exit(1)
    print('\\n'.join(str(run) for run in state.get('held', [])))
elif args[:2] == ['run', 'list']:
    print('11')
elif args[:2] == ['run', 'cancel']:
    if args[2] in [str(run) for run in state.get('uncancellable', [])]:
        sys.exit(1)
    state.setdefault('cancelled', []).append(args[2])
elif args[:3] == ['api', '--method', 'DELETE']:
    if state.get('undeletable'):
        sys.exit(1)
    state.setdefault('deleted', []).append(args[3])
elif args[:2] == ['run', 'watch']:
    pass
elif args[:2] == ['run', 'view']:
    for name in ('Terminal core (SwiftPM)', 'App, tests and the update feed'):
        print(f"{name}\t{state.get('conclusion', 'success')}\thttps://example.invalid/job")
    if state.get('title_job'):
        print("Pull request title\\tskipped\\thttps://example.invalid/title-job")
elif args[:1] == ['api'] and args[1].endswith('/pulls'):
    if state.get('title_api_error'):
        sys.exit(1)
    print(state.get('title', 'chore: release 1.2.4'))
elif args[:3] == ['api', '--method', 'POST']:
    fields = dict(arg.split('=', 1) for arg in args[4:] if '=' in arg)
    state.setdefault('statuses', []).append([args[3], fields['context'], fields['state']])
elif args[:2] == ['pr', 'merge']:
    git('--git-dir=remote.git', 'update-ref', 'refs/heads/main', state['head'])
    state['state'] = 'MERGED'
elif args[:2] == ['release', 'view']:
    if not state.get('published'):
        sys.exit(1)
    print(json.dumps({'isDraft': False, 'targetCommitish': state['head']}))
else:
    raise SystemExit('Unexpected GitHub command: ' + repr(args))
path.write_text(json.dumps(state))
''')
        gh.chmod(0o755)
        return dict(os.environ, PATH=f"{binaries}:{os.environ['PATH']}",
                    DRY_RUN="false", BUMP="patch", GITHUB_RUN_ID="42",
                    GITHUB_OUTPUT=str(self.root / "output.txt"), RUNNER_TEMP=str(self.root),
                    GITHUB_REPOSITORY="noah-qin/Corta")

    def run_automatic(self, environment):
        return subprocess.run(["bash", str(SCRIPTS / "prepare-release.sh")],
                              env=environment, capture_output=True, text=True)

    def test_branded_retry_reads_the_original_merge_after_main_moves(self):
        copy = self.branded()
        self.commit("docs: prepare reviewed copy")
        env = dict(self.automatic_fixture(), BUMP="minor")
        first = self.run_automatic(env)
        self.assertEqual(first.returncode, 0, first.stderr)
        head = self.git("rev-parse", "HEAD")
        original = copy.read_bytes()
        self.git("checkout", "-q", "main")
        self.git("merge", "--ff-only", head)
        copy.write_text(copy.read_text().replace("Work faster.", "Newer text."))
        self.git("add", "docs/releases")
        self.git("commit", "-qm", "docs: change copy after preparation")
        self.git("push", "-q", "origin", "main")
        retry = self.run_automatic(env)
        self.assertEqual(retry.returncode, 0, retry.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD"), head)
        self.assertEqual(copy.read_bytes(), original)
        self.assertEqual(Path("output.txt").read_text().count("tag=v1.9.0"), 2)

    def test_automatic_preparation_retries_same_merged_commit(self):
        environment = self.automatic_fixture()
        first = self.run_automatic(environment)
        self.assertEqual(first.returncode, 0, first.stderr)
        head = self.git("rev-parse", "HEAD")
        second = self.run_automatic(environment)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD"), head)
        state = json.loads((self.root / "github-state.json").read_text())
        self.assertEqual(state["ci"], 1)
        output = (self.root / "output.txt").read_text()
        self.assertEqual(output.count("tag=v1.2.4"), 2)
        self.assertEqual(output.count(f"commit={head}"), 2)

    def test_dispatched_ci_is_reported_as_the_pr_head_statuses(self):
        environment = self.automatic_fixture()
        result = self.run_automatic(environment)
        self.assertEqual(result.returncode, 0, result.stderr)
        state = json.loads((self.root / "github-state.json").read_text())
        head = state["head"]
        self.assertEqual(state["statuses"], [
            [f"repos/noah-qin/Corta/statuses/{head}", "Terminal core (SwiftPM)", "success"],
            [f"repos/noah-qin/Corta/statuses/{head}", "App, tests and the update feed", "success"],
        ])

    def test_held_bot_pr_runs_are_cancelled_before_the_merge(self):
        environment = self.automatic_fixture()
        (self.root / "github-state.json").write_text(json.dumps({}))
        first = self.run_automatic(environment)
        self.assertEqual(first.returncode, 0, first.stderr)
        state = json.loads((self.root / "github-state.json").read_text())
        self.assertNotIn("cancelled", state)
        # A second preparation of an open PR, with two runs held for approval.
        state.update(state="OPEN", held=[71, 72])
        (self.root / "github-state.json").write_text(json.dumps(state))
        second = self.run_automatic(environment)
        self.assertEqual(second.returncode, 0, second.stderr)
        state = json.loads((self.root / "github-state.json").read_text())
        self.assertEqual(state["cancelled"], ["71", "72"])
        self.assertEqual(state["state"], "MERGED")

    def test_a_held_run_that_will_not_cancel_is_deleted(self):
        environment = self.automatic_fixture()
        (self.root / "github-state.json").write_text(json.dumps({"held": [71], "uncancellable": [71]}))
        result = subprocess.run(["bash", str(SCRIPTS / "cancel-held-pr-runs.sh"), "chore/release-42"],
                                env=environment, capture_output=True, text=True, cwd=self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        state = json.loads((self.root / "github-state.json").read_text())
        self.assertEqual(state["deleted"], ["repos/noah-qin/Corta/actions/runs/71"])

    def test_tidying_held_runs_never_fails_a_release(self):
        environment = self.automatic_fixture()
        for state in ({"list_error": True},
                      {"held": [71], "uncancellable": [71], "undeletable": True}):
            with self.subTest(state=state):
                (self.root / "github-state.json").write_text(json.dumps(state))
                result = subprocess.run(["bash", str(SCRIPTS / "cancel-held-pr-runs.sh"), "chore/release-42"],
                                        env=environment, capture_output=True, text=True, cwd=self.root)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("::warning::", result.stdout)

    def test_a_job_that_did_not_succeed_is_never_reported_as_passed(self):
        environment = self.automatic_fixture()
        bash = shutil.which("bash")
        (self.root / "github-state.json").write_text(json.dumps({"head": "abc", "conclusion": "cancelled"}))
        result = subprocess.run([bash, str(SCRIPTS / "report-ci-statuses.sh"), "11", "abc"],
                                env=environment, capture_output=True, text=True, cwd=self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        state = json.loads((self.root / "github-state.json").read_text())
        self.assertEqual([status[2] for status in state["statuses"]], ["failure", "failure"])

    def test_dispatched_title_status_checks_the_actual_bot_title(self):
        environment = self.automatic_fixture()
        for title, expected in (("chore: release 1.2.4", "success"),
                                ("chore: publish 1.2.4 to the update feed", "success"),
                                ("Fix releases", "failure"),
                                ("fix: preserve $(false) and `literal`", "success")):
            with self.subTest(title=title):
                state_path = self.root / "github-state.json"
                state_path.write_text(json.dumps({"head": "abc", "title_job": True, "title": title}))
                result = subprocess.run(["bash", str(SCRIPTS / "report-ci-statuses.sh"), "11", "abc"],
                                        env=environment, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                statuses = json.loads(state_path.read_text())["statuses"]
                self.assertEqual(statuses[-1][1:3], ["Pull request title", expected])

    def test_title_lookup_failure_is_not_reported_as_a_pass(self):
        environment = self.automatic_fixture()
        state_path = self.root / "github-state.json"
        state_path.write_text(json.dumps({"head": "abc", "title_job": True, "title_api_error": True}))
        result = subprocess.run(["bash", str(SCRIPTS / "report-ci-statuses.sh"), "11", "abc"],
                                env=environment, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        statuses = json.loads(state_path.read_text())["statuses"]
        self.assertEqual(statuses[-1][1:3], ["Pull request title", "failure"])

    def test_retry_of_published_release_only_hands_off_to_feed(self):
        environment = self.automatic_fixture()
        first = self.run_automatic(environment)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.git("tag", "v1.2.4")
        self.git("push", "origin", "refs/tags/v1.2.4")
        path = self.root / "github-state.json"
        state = json.loads(path.read_text())
        state["published"] = True
        path.write_text(json.dumps(state))
        second = self.run_automatic(environment)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertIn("published=true", (self.root / "output.txt").read_text())

    def test_old_failed_run_cannot_overtake_a_newer_release(self):
        environment = self.automatic_fixture()
        first = self.run_automatic(environment)
        self.assertEqual(first.returncode, 0, first.stderr)
        self.git("tag", "v1.3.0")
        second = self.run_automatic(environment)
        self.assertNotEqual(second.returncode, 0)
        self.assertIn("newer release tag exists", second.stderr)


if __name__ == "__main__":
    unittest.main()
