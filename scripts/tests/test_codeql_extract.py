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

"""Prevent extraction optimizations from omitting new production targets."""

import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

spec = importlib.util.spec_from_file_location("extract", Path(__file__).resolve().parents[1] / "codeql-extract.py")
extract = importlib.util.module_from_spec(spec)
spec.loader.exec_module(extract)


class TracedBuildTests(unittest.TestCase):
    def test_app_build_bounds_concurrent_swift_extraction(self):
        with patch.object(extract, "run") as run:
            extract.build_app(Path("derived-data"))
        run.assert_called_once()
        command = run.call_args.args[0]
        self.assertEqual(command[command.index("-jobs") + 1], "1")
        flags = next(arg for arg in command if str(arg).startswith("OTHER_SWIFT_FLAGS="))
        tokens = flags.split()
        self.assertEqual(tokens.count("-driver-batch-size-limit"), 1)
        self.assertEqual(tokens[tokens.index("-driver-batch-size-limit") + 1], "4")
        self.assertNotIn("-driver-batch-count", tokens)


class SupplementalTargetsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.products = Path(self.temp.name)
        for name in ("CortaTerminal", "CortaSFTP", "CortaPOSIX"):
            (self.products / (name + ".swiftmodule")).mkdir()
        self.targets = [{"name": name, "type": "regular", "dependencies": []}
                        for name in ("CortaTerminal", "CortaSFTP", "CortaPOSIX", "CortaIPC",
                                     "CortaCommandLine", "corta-sim-ax", "corta-exec", "corta-image-decoder")]

    def manifest(self):
        extras = ("LicenseHeaders", "ReleaseCheck", "corta-license", "corta-release-check",
                  "corta-dump", "corta-bench", "corta-fuzz", "corta-record")
        return {"targets": self.targets + [{"name": name, "type": "regular"} for name in extras]}

    def test_existing_layout_reuses_fresh_xcode_modules(self):
        self.assertTrue(extract.supplemental_layout_supported(self.manifest(), self.products))

    def test_new_target_external_package_or_missing_module_falls_back(self):
        manifest = self.manifest()
        manifest["targets"].append({"name": "NewTool", "type": "executable"})
        self.assertFalse(extract.supplemental_layout_supported(manifest, self.products))
        manifest = self.manifest()
        manifest["dependencies"] = [{"package": "external"}]
        self.assertFalse(extract.supplemental_layout_supported(manifest, self.products))
        (self.products / "CortaSFTP.swiftmodule").rmdir()
        self.assertFalse(extract.supplemental_layout_supported(self.manifest(), self.products))


class CoverageTests(unittest.TestCase):
    def test_missing_source_reports_extractor_crash_without_weakening_gate(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            database = root / "swift"
            database.mkdir()
            (root / "log").mkdir()
            (root / "log/build-tracer.log").write_text(
                "command: omitted\nWhile type-checking 'loadFonts'\n"
                "Extractor terminated by signal 11\n")
            with zipfile.ZipFile(database / "src.zip", "w"):
                pass
            diagnostic = io.StringIO()
            with patch.object(extract, "native_sources", return_value=["Corta/New.c"]), \
                    patch("sys.stderr", diagnostic):
                with self.assertRaisesRegex(RuntimeError, "Corta/New.c"):
                    extract.verify_coverage("c-cpp", database)
            self.assertIn("While type-checking 'loadFonts'", diagnostic.getvalue())
            self.assertIn("terminated by signal 11", diagnostic.getvalue())
            self.assertNotIn("command: omitted", diagnostic.getvalue())

    def test_swift_archive_includes_the_embedded_adapter(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "scripts/device-kit").mkdir(parents=True)
            for name in ("Actions", "Canvas"):
                (root / f"scripts/device-kit/{name}.swift").write_text("source")
            with patch.object(extract, "ROOT", root), patch.object(extract, "tracked_sources", return_value=[]):
                with zipfile.ZipFile(root / "src.zip", "w"):
                    pass
                with self.assertRaisesRegex(RuntimeError, "scripts/device-kit/Actions.swift"):
                    extract.verify_coverage("swift", root)
                with zipfile.ZipFile(root / "src.zip", "a") as archive:
                    archive.writestr("scripts/device-kit/Actions.swift", "source")
                with self.assertRaisesRegex(RuntimeError, "scripts/device-kit/Canvas.swift"):
                    extract.verify_coverage("swift", root)
                with zipfile.ZipFile(root / "src.zip", "a") as archive:
                    archive.writestr("scripts/device-kit/Canvas.swift", "source")
                extract.verify_coverage("swift", root)

    def test_missing_native_file_fails_coverage(self):
        with tempfile.TemporaryDirectory() as directory:
            database = Path(directory)
            source = database / "Corta/SharedMemory.c"
            source.parent.mkdir()
            source.write_text("source")
            root = patch.object(extract, "ROOT", database)
            root.start()
            self.addCleanup(root.stop)
            with zipfile.ZipFile(database / "src.zip", "w") as archive:
                archive.write(source)
            with patch.object(extract, "native_sources", return_value=["Corta/SharedMemory.c"]):
                extract.verify_coverage("c-cpp", database)
                source.write_text("new")
                with self.assertRaisesRegex(RuntimeError, "SharedMemory.c"):
                    extract.verify_coverage("c-cpp", database)
            with patch.object(extract, "native_sources", return_value=["Corta/New.c"]):
                with self.assertRaisesRegex(RuntimeError, "Corta/New.c"):
                    extract.verify_coverage("c-cpp", database)


if __name__ == "__main__":
    unittest.main()
