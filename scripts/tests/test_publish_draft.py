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

"""Run the real publication script against a local, stateful gh substitute."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "publish-draft.sh"


class DraftTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        gh = self.root / "gh"
        gh.write_text("""#!/usr/bin/env python3
import json, os, pathlib, shutil, sys
path = pathlib.Path('state.json')
state = json.loads(path.read_text()) if path.exists() else None
_, command, tag, *args = sys.argv[1:]
def option(key):
    return args[args.index(key) + 1]
if command == 'view':
    if not state:
        sys.exit(1)
    print(json.dumps(state))
    sys.exit()
if command == 'create':
    assert state is None and '--verify-tag' in args
    state = dict(isDraft=True, isPrerelease=False, assets=[])
assert state['isDraft']
if command in ('create', 'edit') and '--draft' in args:
    state.update(name=option('--title'), body=pathlib.Path(option('--notes-file')).read_text())
elif command == 'upload':
    assert '--clobber' in args
    state['assets'] = [dict(name=name) for name in args[:2]]
    for name in args[:2]:
        shutil.copy(name, 'remote-' + name)
elif command == 'download':
    for asset in state['assets']:
        name = asset['name']
        dest = pathlib.Path(option('--dir')) / name
        shutil.copy('remote-' + name, dest)
        if os.getenv('CORRUPT'):
            dest.write_text('wrong')
elif command == 'edit' and '--draft=false' in args:
    assert '--latest' in args
    if os.getenv('INTERRUPT'):
        sys.exit(42)
    state['isDraft'] = False
else:
    sys.exit(3)
path.write_text(json.dumps(state))
""")
        gh.chmod(0o755)

    def attempt(self, payload, **options):
        digest = hashlib.sha256(payload).hexdigest()
        archive = "Corta-1.9.0.dmg"
        (self.root / archive).write_bytes(payload)
        (self.root / (archive + ".sha256")).write_text(f"{digest}  {archive}\n")
        (self.root / "notes").write_text(f"SHA-256  {digest}\n")
        result = subprocess.run(
            ["bash", str(SCRIPT), "v1.9.0", "1.9.0 — Efficiency & Control", archive, "notes"],
            cwd=self.root, capture_output=True, text=True,
            env=dict(os.environ, RUNNER_TEMP=str(self.root), PATH=f"{self.root}:{os.environ['PATH']}", **options))
        return result, json.loads((self.root / "state.json").read_text())

    def test_retry_replaces_stale_body_title_and_bytes_only_while_draft(self):
        result, draft = self.attempt(b"first", INTERRUPT="1")
        self.assertEqual(result.returncode, 42, result.stderr)
        draft["name"] = "stale"
        (self.root / "state.json").write_text(json.dumps(draft))
        result, public = self.attempt(b"second")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(public["isDraft"])
        self.assertEqual(public["name"], "1.9.0 — Efficiency & Control")
        self.assertEqual(public["body"], (self.root / "notes").read_text())
        self.assertNotEqual(public["body"], draft["body"])
        result, unchanged = self.attempt(b"third")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(public, unchanged)
        self.assertEqual((self.root / "remote-Corta-1.9.0.dmg").read_bytes(), b"second")

    def test_corrupt_download_blocks_publication(self):
        result, draft = self.attempt(b"archive", CORRUPT="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(draft["isDraft"])
