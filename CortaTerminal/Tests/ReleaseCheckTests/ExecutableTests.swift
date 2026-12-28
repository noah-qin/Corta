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

import Foundation
import ReleaseCheck
import Testing

@Suite("Embedded release executables")
struct ExecutableTests {
    private static let paths = [
        "Contents/MacOS/TestApp",
        "Contents/MacOS/corta-exec",
        "Contents/Helpers/CortaImageDecoder.app/Contents/MacOS/corta-image-decoder",
        "Contents/Resources/bin/corta",
        "Contents/MacOS/corta-sim-ax",
    ]

    private func withBundle(_ test: (URL) throws -> Void) throws {
        let files = FileManager.default
        let app = files.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
        defer { try? files.removeItem(at: app) }
        for relative in Self.paths {
            let url = app.appendingPathComponent(relative)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #require(files.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o755]))
        }
        try test(app)
    }

    @Test func completeBundleChecksEveryEmbeddedPath() throws {
        try withBundle { app in
            var probed: [String] = []
            let checks = ReleaseCheck.executableChecks(in: app.path, bundleExecutable: "TestApp") { path in
                probed.append(path)
                return "arm64"
            }
            #expect(checks.compactMap(\.problem).isEmpty)
            #expect(probed.sorted() == Self.paths.map { app.appendingPathComponent($0).path }.sorted())
        }
    }

    @Test(arguments: paths)
    func missingExecutableNamesItsPath(relative: String) throws {
        try withBundle { app in
            try FileManager.default.removeItem(at: app.appendingPathComponent(relative))
            let checks = ReleaseCheck.executableChecks(in: app.path, bundleExecutable: "TestApp") { _ in "arm64" }
            #expect(checks.compactMap(\.problem) == ["no executable at \(relative)"])
        }
    }

    @Test(arguments: paths)
    func unusableExecutableIsRejectedBeforeProbing(relative: String) throws {
        try withBundle { app in
            let files = FileManager.default
            let url = app.appendingPathComponent(relative)
            func check() {
                let results = ReleaseCheck.executableChecks(in: app.path, bundleExecutable: "TestApp") { path in
                    #expect(path != url.path)
                    return "arm64"
                }
                #expect(results.compactMap(\.problem) == ["\(relative) is not a regular executable file"])
            }
            try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            check()
            try files.removeItem(at: url)
            try files.createDirectory(at: url, withIntermediateDirectories: false)
            check()
        }
    }

    @Test(arguments: paths)
    func architectureMustBeReadableAndArm64Only(relative: String) throws {
        try withBundle { app in
            func problems(_ archs: String) -> [String] {
                ReleaseCheck.executableChecks(in: app.path, bundleExecutable: "TestApp") { path in
                    path == app.appendingPathComponent(relative).path ? archs : "arm64"
                }.compactMap(\.problem)
            }
            #expect(problems("") == ["unreadable architecture at \(relative)"])
            #expect(problems("x86_64 arm64") == ["\(relative) is built for 'x86_64 arm64', not arm64 only (D21)"])
        }
    }
}
