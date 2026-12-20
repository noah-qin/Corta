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
import Testing

@testable import Corta

@MainActor
struct RemoteProjectTests {
    func project(
        _ path: String = "/srv/app", target: SSHTarget = SSHTarget(host: "build-box")
    ) -> RemoteProject {
        RemoteProject(workspaceID: UUID(), target: target, directory: path, usesAlias: false)
    }

    @Test func validatesOnlyAnExplicitTargetAndAbsoluteFolder() throws {
        for path in ["", "src", "~/project", ".", "//", "/srv//app", "/srv/app/", "/../app",
                     "/srv/./app", "/srv/app/..", "/a\nb", "/dev/\u{202E}folder",
                     "/" + String(repeating: "x", count: 4096)] {
            #expect(throws: RemoteProject.Problem.directory) { try project(path).checked() }
        }
        let target = SSHTarget(host: "build-box", user: "developer", port: 2222)
        for path in ["/", "/srv/My app", "/srv/项目", "/a b/$(literal)/note #1"] {
            let valid = project(path, target: target)
            #expect(try valid.checked().directory == path)
            #expect(valid.target.sshArguments == ["-l", "developer", "-p", "2222", "--", "build-box"])
        }
        for bad in [SSHTarget(host: "-bad"), SSHTarget(host: "box", user: "user:password"),
                    SSHTarget(host: "box", port: 0), SSHTarget(host: "box", identityFile: "/id"),
                    SSHTarget(host: "user@box"), SSHTarget(host: "box\nother")] {
            #expect(throws: RemoteProject.Problem.target) { try project(target: bad).checked() }
        }
    }

    @Test func exactKeyAndRemotePathComponents() {
        let item = project(target: SSHTarget(host: "build", user: "alice", port: 2223))
        for path in ["/srv/app", "/srv/app/a", "/srv/app/docs/notes.txt"] {
            #expect(item.contains(host: "alice@build:2223", path: path))
        }
        for path in ["/srv", "/srv/application", "/srv/app-old", "/srv/app/../secret", "/srv/app2/x", "/srv/App"] {
            #expect(!item.contains(host: item.target.key, path: path))
        }
        for key in ["build", "bob@build:2223", "alice@build", "alice@build:22", "alice@build:2223 -i /key"] {
            #expect(!item.contains(host: key, path: "/srv/app/docs/a"))
        }
        #expect(project("/").contains(host: "build-box", path: "/srv/another/path"))
        #expect(!project("/é").contains(host: "build-box", path: "/e\u{301}/notes"))
        #expect(item.contains(host: item.target.key, path: "/srv/app/docs/"))
        #expect(!item.contains(host: item.target.key, path: "/srv/app-old/"))
    }

    @Test func separateOwnerOnlyFileContainsNoAuthenticationOrTerminalData() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteProjectStore(directory: root)
        let value = project("/srv/My Project")
        let saved = try store.replace([value], reviewing: store.load())
        #expect(try store.load() == saved)
        #expect(saved[value.id] == value)
        #expect(!FileManager.default.fileExists(atPath: WorkspaceStore(directory: root).fileURL.path))
        for (url, mode) in [(root, 0o700), (store.fileURL, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == mode)
        }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL))
        let file = try #require(object as? [String: Any])
        let rows = try #require(file["projects"] as? [[String: Any]])
        let record = try #require(rows.first)
        #expect(Set(record.keys) == ["workspaceID", "target", "directory", "usesAlias"])
        #expect(record["target"] as? [String: String] == ["host": "build-box"])
        #expect(throws: (any Error).self) { try store.replace([value, value], reviewing: saved) }
        #expect(try store.load() == saved)
        let next = try store.replace([], reviewing: saved)
        #expect(next.projects.isEmpty)
        #expect(try store.load().projects.isEmpty)
    }

    @Test func readAndWriteFailClosedForExternalChangesAndUntrustedFiles() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteProjectStore(directory: root)
        let before = try store.replace([project()], reviewing: store.load())
        #expect(throws: RemoteProject.Problem.stale) {
            try store.replace([], reviewing: before, shouldCommit: { false })
        }
        #expect(try store.load() == before)
        for payload in ["", "{", #"{"version":2,"projects":[]}"#, #"{"version":1,"projects":[],"future":1}"#,
                        #"{"version":1,"projects":[{}]}"#, #"{"version":1,"projects":[]}"# + "!"] {
            let bytes = Data(payload.utf8)
            try bytes.write(to: store.fileURL)
            #expect(throws: (any Error).self) { try store.load() }
            #expect(throws: (any Error).self) { try store.replace([], reviewing: before) }
            #expect(try Data(contentsOf: store.fileURL) == bytes)
        }
        let other = root.appendingPathComponent("external")
        try FileManager.default.moveItem(at: store.fileURL, to: other)
        try FileManager.default.createSymbolicLink(at: store.fileURL, withDestinationURL: other)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(throws: (any Error).self) { try store.replace([], reviewing: before) }
        #expect(try String(contentsOf: other, encoding: .utf8).hasSuffix("!"))
    }
}
