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

import CortaPOSIX
import Darwin
import Foundation
import Testing

@testable import CortaTerminal

@Suite(.serialized)
struct ResolvedDirectoryTests {
    private let root = URL(fileURLWithPath: "/private/tmp/ResolvedDirectory-\(UUID())", isDirectory: true)

    private func folder(_ suffix: String) throws -> URL {
        let path = root.appendingPathComponent(suffix)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    @Test func spawnsInTheReviewedDirectoryAndClosesItsDescriptor() throws {
        defer { cleanup() }
        let path = try folder("source/子目录").path
        let selected = try ResolvedDirectory(path: path)
        let pty = try PTY.spawn(
            executable: "/bin/sh",
            arguments: [
                "-c", "pwd -P; if [ -e /dev/fd/\(selected.descriptor) ]; then echo LEAK; fi; echo READY; read x",
            ],
            environment: ["PATH": "/usr/bin:/bin"],
            workingDirectory: path, resolvedDirectory: selected)
        defer { pty.close() }
        let output = pty.readOutput(containing: "READY")
        #expect(output.contains("READY") && output.contains(path))
        #expect(!output.contains("LEAK"))
        #expect(pty.confirmedWorkingDirectory(path) == path)
        try pty.write(text: "\n")
        // Drain the canonical line echo so the last tty close can finish.
        _ = pty.readOutput()
        #expect(pty.waitForExit() == .exited(code: 0))
    }

    @Test func rejectsAnInheritedOrMismatchedWorkingDirectory() throws {
        defer { cleanup() }
        let selected = try ResolvedDirectory(path: folder("selected").path)
        for path in [nil, root.path] {
            #expect(throws: PTYError.spawnFailed(code: EINVAL)) {
                try PTY.spawn(executable: "/bin/true", workingDirectory: path, resolvedDirectory: selected)
            }
        }
        for invalid in ["", "relative", "/bad\u{0}suffix"] {
            #expect(throws: PTYError.spawnFailed(code: EINVAL)) { try ResolvedDirectory(path: invalid) }
        }
    }

    @Test func neverTraversesANewLinkInAnyParent() throws {
        defer { cleanup() }
        let real = try folder("real/docs")
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real.deletingLastPathComponent())
        #expect(throws: PTYError.self) { try ResolvedDirectory(path: link.path) }
        #expect(throws: PTYError.self) { try ResolvedDirectory(path: link.appendingPathComponent("docs").path) }
    }

    @Test(arguments: [true, false])
    func staleDescriptorsCannotStartAfterReview(rename: Bool) throws {
        defer { cleanup() }
        let old = try folder("old")
        let selected = try ResolvedDirectory(path: old.path)
        if rename {
            try FileManager.default.moveItem(at: old, to: root.appendingPathComponent("moved"))
        } else {
            try FileManager.default.removeItem(at: old)
        }
        try FileManager.default.createSymbolicLink(at: old, withDestinationURL: folder("other"))
        #expect(throws: PTYError.self) {
            try PTY.spawn(executable: "/bin/true", workingDirectory: old.path, resolvedDirectory: selected)
        }
    }
}
