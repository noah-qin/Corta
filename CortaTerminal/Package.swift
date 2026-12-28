// swift-tools-version: 6.2
// Copyright 2026 Noah Qin
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0

import PackageDescription

// The terminal core is deliberately NOT `@MainActor`. The Xcode project
// sets `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, which is right for
// the AppKit shell and wrong for the parser, grid and PTY reader — they
// run off the main thread (`DECISIONS.md` D04). Disabling default
// isolation here is the entire reason this package exists.
//
// `MemberImportVisibility`, as in the app's targets: a file sees members
// only of the modules it imports itself, so an import a file relies on is
// one it states.
let swiftSettings: [SwiftSetting] = [
    .defaultIsolation(nil),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "CortaTerminal",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "CortaTerminal", targets: ["CortaTerminal"]),
        .library(name: "CortaSFTP", targets: ["CortaSFTP"]),
        .library(name: "CortaPOSIX", targets: ["CortaPOSIX"]),
        .library(name: "CortaIPC", targets: ["CortaIPC"]),
        .executable(name: "corta", targets: ["CortaCommandLine"]),
        .executable(name: "corta-dump", targets: ["corta-dump"]),
        .executable(name: "corta-record", targets: ["corta-record"]),
        .executable(name: "corta-bench", targets: ["corta-bench"]),
        .executable(name: "corta-sim-ax", targets: ["corta-sim-ax"]),
        .executable(name: "corta-exec", targets: ["corta-exec"]),
        .executable(name: "corta-image-decoder", targets: ["corta-image-decoder"]),
        .executable(name: "corta-fuzz", targets: ["corta-fuzz"]),
        .executable(name: "corta-license", targets: ["corta-license"]),
        .executable(name: "corta-release-check", targets: ["corta-release-check"]),
    ],
    targets: [
        // The process plumbing the core's PTY, the SFTP channel and the app's
        // image decoder all need: a descriptor that survives a racing close,
        // how a child ended, and a spawn's signal state. Shared through
        // `package` access, so neither library re-exports it.
        .target(
            name: "CortaPOSIX",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "CortaTerminal",
            dependencies: ["CortaPOSIX"],
            swiftSettings: swiftSettings
        ),
        // The SFTP client, spoken to `ssh -s … sftp` over pipes. A sibling of
        // the core, not part of it: the terminal never needs it, the app
        // imports the two separately, and neither depends on the other — a
        // dependency would make Xcode link the core twice and turn it into
        // an embedded dynamic framework. `ModuleBoundaryTests` keep it so.
        .target(
            name: "CortaSFTP",
            dependencies: ["CortaPOSIX"],
            swiftSettings: swiftSettings
        ),
        // Isolate version-dependent CoreSimulator accessibility calls.
        .executableTarget(name: "corta-sim-ax", swiftSettings: swiftSettings),
        // The spawn helper `Spawn.swift` posix_spawns and then execve's over
        // — see that file's doc comment for why this replaced `fork()`.
        // A separate target, not a source file inside `CortaTerminal`: it
        // must become its own Mach-O image so `posix_spawn` can launch it.
        .executableTarget(
            name: "corta-exec",
            swiftSettings: swiftSettings
        ),
        // The PNG decoder the app spawns for Kitty images: ImageIO in a
        // process of its own under the independent App Sandbox, so a
        // decoder bug cannot reach Corta's TCC grants. Embedded as its own
        // helper app; see its doc comment.
        .executableTarget(
            name: "corta-image-decoder",
            swiftSettings: swiftSettings
        ),
        // Feeds stdin to a terminal and prints the grid, so the core can be
        // checked by hand against a real program's output without a window.
        .executableTarget(
            name: "corta-dump",
            dependencies: ["CortaTerminal"],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "corta-record",
            dependencies: ["CortaTerminal", "CortaPOSIX"],
            swiftSettings: swiftSettings
        ),
        // Baseline measurements: parse throughput and scrollback memory,
        // measured, not estimated. Run with `-c release` for real numbers.
        .executableTarget(
            name: "corta-bench",
            dependencies: ["CortaTerminal", "CortaPOSIX"],
            swiftSettings: swiftSettings
        ),
        // Fuzz harness over the terminal feed path, the OSC and Kitty
        // payload handlers and the SFTP frame decoder (`--target`). Built
        // with `-Xswiftc -sanitize=fuzzer` it is a fuzz target; built
        // plainly it replays files named on the command line, so a crashing
        // input can be reproduced and the checked-in corpus can run in CI
        // without a fuzzer-enabled toolchain. An executable may depend on
        // both libraries; only the libraries must not depend on each other.
        .executableTarget(
            name: "corta-fuzz",
            dependencies: ["CortaTerminal", "CortaSFTP"],
            swiftSettings: swiftSettings
        ),
        // The license-header rules (`docs/LICENSING.md`) and the tool that
        // checks and adds them. A library of its own so the rules are
        // testable without the file system; nothing in the terminal core
        // depends on it.
        .target(
            name: "LicenseHeaders",
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "corta-license",
            dependencies: ["LicenseHeaders"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "LicenseHeadersTests",
            dependencies: ["LicenseHeaders"],
            swiftSettings: swiftSettings
        ),
        // The release rules (`docs/RELEASING.md`) and the one tool that
        // enforces them. The judgements over text are a library so they are
        // testable without a built app; the tool gathers the facts.
        .target(
            name: "ReleaseCheck",
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "corta-release-check",
            dependencies: ["ReleaseCheck"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "ReleaseCheckTests",
            dependencies: ["ReleaseCheck"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "CortaTerminalTests",
            dependencies: ["CortaTerminal", "CortaPOSIX"],
            // Golden and recorded inputs and expectations. The tests read
            // these from the source directory through `#filePath`.
            exclude: ["Golden", "Recordings"],
            swiftSettings: swiftSettings
        ),
        // Shared NDJSON protocol, POSIX Unix socket helpers and CLI parser
        // for the opt-in local iOS Simulator control plane. Zero dependencies
        // so the CLI stays lightweight and independent of the terminal core.
        .target(
            name: "CortaIPC",
            swiftSettings: swiftSettings
        ),
        // Share the parser and wire types with the app. Xcode embeds the shared
        // product in Contents/Frameworks, two levels up from Resources/bin.
        // Give the CLI and the app (Corta) distinct Swift module names
        // on case-insensitive filesystems. Keep the installed executable name.
        .executableTarget(
            name: "CortaCommandLine",
            dependencies: ["CortaIPC"],
            path: "Sources/corta",
            swiftSettings: swiftSettings,
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../../Frameworks"])]
        ),
        .testTarget(
            name: "CortaIPCTests",
            dependencies: ["CortaIPC"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "CortaSFTPTests",
            dependencies: ["CortaSFTP", "CortaPOSIX"],
            swiftSettings: swiftSettings
        ),
    ]
)
