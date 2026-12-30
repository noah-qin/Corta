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

"""Compile production sources for CodeQL without rebuilding unrelated targets."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "CortaTerminal"
XCODE_MODULES = {"CortaTerminal", "CortaSFTP", "CortaPOSIX"}
XCODE_TARGETS = XCODE_MODULES | {"CortaIPC", "CortaCommandLine", "corta-sim-ax",
                                 "corta-exec", "corta-image-decoder"}
SUPPLEMENTAL_TOOLS = ("corta-dump", "corta-bench", "corta-fuzz", "corta-record")
NATIVE_SUFFIXES = {".c", ".cc", ".cpp", ".cxx", ".m", ".mm"}


def run(command):
    print("+ " + " ".join(map(str, command)), flush=True)
    start = time.monotonic()
    subprocess.run(list(map(str, command)), cwd=ROOT, check=True)
    print(f"Completed in {time.monotonic() - start:.1f}s", flush=True)


def build_app(derived_data):
    # Serialize extraction, then retry a lost batch one file at a time.
    run(["xcodebuild", "clean", "build", "-jobs", "1", "-project", "Corta.xcodeproj", "-scheme", "Corta",
         "-configuration", "Debug", "-destination", "generic/platform=macOS",
         "-derivedDataPath", derived_data, "-disableAutomaticPackageResolution",
         "-onlyUsePackageVersionsFromResolvedFile", "-skipPackageUpdates", "CODE_SIGNING_ALLOWED=NO",
         "CODE_SIGNING_REQUIRED=NO", "DEVELOPMENT_TEAM=", "EXCLUDED_SOURCE_FILE_NAMES=*.metal",
         "COMPILER_INDEX_STORE_ENABLE=NO", "COMPILATION_CACHE_ENABLE_CACHING=NO",
         "SWIFT_ENABLE_COMPILE_CACHE=NO", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=YES",
         "OTHER_SWIFT_FLAGS=$(inherited) -driver-batch-size-limit 8", "-showBuildTimingSummary"])
    retry_missing_app_sources(derived_data)


def retry_missing_app_sources(derived_data):
    """Give only missing or stale app primaries one more traced compile."""
    directory = os.environ.get("CODEQL_EXTRACTOR_SWIFT_SOURCE_ARCHIVE_DIR")
    if not directory:
        return
    archive = Path(directory)
    objects = derived_data / "Build/Intermediates.noindex/Corta.build/Debug/Corta.build/Objects-normal/arm64"
    inputs = objects / "CortaDev.SwiftFileList"
    if not inputs.is_file():
        print("No app input list; leaving coverage to the final archive check.", flush=True)
        return

    missing = []
    for name in inputs.read_text().splitlines():
        source = Path(name)
        if source.suffix != ".swift" or not source.is_relative_to(ROOT / "Corta"):
            continue
        absolute = archive / name.lstrip("/")
        entry = absolute if absolute.is_file() else archive / source.relative_to(ROOT)
        if not entry.is_file() or entry.read_bytes() != source.read_bytes():
            missing.append(source)
    if not missing:
        return
    # A missing staging directory or a changed layout must not cost a
    # second full build. The independent src.zip check always runs.
    if len(missing) > 16:
        print(f"{len(missing)} app sources absent or stale; skipping unbounded retry.", flush=True)
        return

    # Reuse this build's complete input list, generated sources and modules.
    # Re-running Xcode would emit the whole module again, immediately before
    # the same primary batch that was killed. Never write to CodeQL's archive.
    products = derived_data / "Build/Products/Debug"
    scratch = derived_data / "retry-swift"
    scratch.mkdir(exist_ok=True)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"]).decode().strip()
    frontend = Path(subprocess.check_output(["xcrun", "--find", "swift-frontend"]).decode().strip())
    platform = Path(subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"]).decode().strip())
    # swift-frontend is invoked directly, so supply the driver's macro search
    # paths for both Observation (toolchain) and SwiftUI (macOS platform).
    plugins = frontend.parent.parent / "lib/swift/host/plugins"
    usr = platform / "Developer/usr"
    external_plugins = f"{usr}/lib/swift/host/plugins#{usr}/bin/swift-plugin-server"
    for index, source in enumerate(missing):
        print(f"Retrying Swift extraction for {source.relative_to(ROOT)}", flush=True)
        primary = scratch / f"{index}.txt"
        primary.write_text(f"{source}\n")
        # SwiftMatcher requires -frontend as argv[1]. The compiler also accepts
        # plain -c, but that would produce an object without tracing this primary.
        run(["xcrun", "swift-frontend", "-frontend", "-c", "-module-name", "Corta", "-swift-version", "6",
             "-D", "DEBUG", "-enable-testing", "-Onone", "-default-isolation", "MainActor",
             "-enable-upcoming-feature", "MemberImportVisibility",
             "-enable-upcoming-feature", "InferIsolatedConformances",
             "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
             "-enable-experimental-feature", "DebugDescriptionMacro",
             "-target", "arm64-apple-macosx26.0", "-sdk", sdk, "-I", products, "-F", products,
             "-F", products / "PackageFrameworks", "-module-cache-path", derived_data / "ModuleCache.noindex",
             "-plugin-path", plugins, "-external-plugin-path", external_plugins,
             "-filelist", inputs, "-primary-filelist", primary, "-o", scratch / f"{index}.o"])


def tracked_sources():
    files = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0")
    return sorted(path for path in files if path)


def native_sources():
    return [path for path in tracked_sources() if Path(path).suffix.lower() in NATIVE_SUFFIXES]


def build_c(derived_data):
    sources = native_sources()
    if sources == ["Corta/SharedMemory.c"]:
        derived_data.mkdir(parents=True, exist_ok=True)
        run(["xcrun", "clang", "-c", "-std=gnu17", "-DDEBUG=1", "-arch", "arm64",
             "-mmacosx-version-min=26.0", "Corta/SharedMemory.c", "-o", derived_data / "SharedMemory.o"])
    elif sources:
        # A new native target/header setup may need project-specific compiler flags.
        print("Native source inventory changed; using the full Xcode extraction build.", flush=True)
        build_app(derived_data)
    else:
        print("No native sources to extract.", flush=True)


def supplemental_layout_supported(manifest, products):
    expected = XCODE_TARGETS | {"LicenseHeaders", "ReleaseCheck", "corta-license", "corta-release-check",
                                *SUPPLEMENTAL_TOOLS}
    actual = {t["name"] for t in manifest["targets"] if t["type"] != "test"}
    return (actual == expected and not manifest.get("dependencies") and
            all((products / (name + ".swiftmodule")).exists() for name in XCODE_MODULES))


def build_swift_tools(derived_data):
    products = derived_data / "Build/Products/Debug"
    prepared_manifest = Path(os.environ.get("RUNNER_TEMP", str(derived_data))) / "codeql-package.json"
    manifest = (json.loads(prepared_manifest.read_text()) if prepared_manifest.is_file() else
                json.loads(subprocess.check_output(
                    ["swift", "package", "--disable-sandbox", "--package-path", str(PACKAGE), "dump-package"], cwd=ROOT)))
    scratch = derived_data / "supplemental"
    if not supplemental_layout_supported(manifest, products):
        print("Package layout changed; extracting all SwiftPM products.", flush=True)
        run(["swift", "build", "--package-path", PACKAGE, "--scratch-path", scratch,
             "--arch", "arm64", "--disable-build-manifest-caching"])
        return
    # SwiftPM builds these tools with their own settings and without the core.
    for product in ("corta-license", "corta-release-check"):
        run(["swift", "build", "--package-path", PACKAGE, "--scratch-path", scratch,
             "--product", product, "--arch", "arm64", "--disable-build-manifest-caching"])
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    version = next(p["version"] for p in manifest["platforms"] if p["platformName"] == "macos")
    for product in SUPPLEMENTAL_TOOLS:
        target = next(t for t in manifest["targets"] if t["name"] == product)
        isolation = {"kind": {"defaultIsolation": {"_0": "nonisolated"}}, "tool": "swift"}
        visibility = {"kind": {"enableUpcomingFeature": {"_0": "MemberImportVisibility"}}, "tool": "swift"}
        if (any(target.get(k) for k in ("path", "sources", "exclude", "resources", "pluginUsages")) or
            target.get("settings") != [isolation, visibility] or
            any(d.get("byName", [None])[0] not in XCODE_MODULES for d in target.get("dependencies", []))):
            run(["swift", "build", "--package-path", PACKAGE, "--scratch-path", scratch,
                 "--product", product, "--arch", "arm64", "--disable-build-manifest-caching"])
            continue
        sources = sorted((PACKAGE / "Sources" / product).rglob("*.swift"))
        if not sources:
            raise RuntimeError(f"No sources for {product}")
        run(["xcrun", "swiftc", "-c", "-whole-module-optimization", "-Onone", "-swift-version", "6",
             "-D", "SWIFT_PACKAGE", "-D", "DEBUG", "-package-name", "cortaterminal",
             "-enable-upcoming-feature", "MemberImportVisibility",
             "-module-name", product.replace("-", "_"), "-target", f"arm64-apple-macosx{version}",
             "-sdk", sdk, "-I", products, "-F", products / "PackageFrameworks",
             "-o", scratch / (product + ".o"), *sources])


def verify_coverage(language, database):
    archive = database / "src.zip"
    if language == "swift":
        expected = [path for path in tracked_sources()
                    if path.startswith(("Corta/", "CortaTerminal/Sources/")) and path.endswith(".swift")]
        # The optional adapter is compiled by an Xcode script build phase.
        # Compile-only declarations emit import metadata, never executable code.
        expected.extend(["scripts/device-kit/Actions.swift", "scripts/device-kit/Canvas.swift"])
    else:
        expected = native_sources()
    if not expected:
        raise RuntimeError("Empty production source inventory")
    # A suffix match can pick up a dependency or another copy of the project.
    # CodeQL archives absolute paths without the leading slash, or relative paths.
    missing = []
    with zipfile.ZipFile(archive) as source_archive:
        entries = {entry.filename.lstrip("/"): entry for entry in source_archive.infolist()}
        for path in expected:
            source = ROOT / path
            entry = entries.get(source.as_posix().lstrip("/")) or entries.get(path)
            if not entry or source_archive.read(entry) != source.read_bytes():
                missing.append(path)
    if missing:
        # Extractor crashes do not necessarily fail the compiler invocation.
        # Surface the frontend's context without dumping commands or env vars.
        markers = ("While type-checking", "While evaluating request", "terminated by signal")
        for log in (database.parent / "log").glob("build-tracer*.log"):
            lines = [line for line in log.read_text(errors="replace").splitlines()
                     if any(marker in line for marker in markers)]
            for line in lines[-30:]:
                print(line[:1000], file=sys.stderr)
        raise RuntimeError("Missing or stale production files in CodeQL source archive: " + ", ".join(missing))
    print(f"Verified {len(expected)} production {language} source files in CodeQL's archive.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("app", "c", "swift-tools", "verify-swift", "verify-c"))
    parser.add_argument("--derived-data", type=Path, required=True)
    args = parser.parse_args()
    if args.mode.startswith("verify-"):
        verify_coverage("swift" if args.mode == "verify-swift" else "c-cpp", args.derived_data.resolve())
    else:
        {"app": build_app, "c": build_c, "swift-tools": build_swift_tools}[args.mode](args.derived_data.resolve())
