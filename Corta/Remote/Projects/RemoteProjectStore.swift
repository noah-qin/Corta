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
import Foundation

/// Explicit saves only. Read on demand, independently of workspaces.json,
/// session restoration, recent hosts and remote copy metadata.
nonisolated struct RemoteProjectStore: Sendable {
    static let maximumBytes = 2 << 20
    /// Serial queue for blocking `remote-projects.json` I/O and `flock`.
    static let writeQueue = DispatchQueue(label: "Corta.RemoteProjectStore", qos: .userInitiated)
    var directory = AppPaths.applicationSupportDirectory
    var fileURL: URL { directory.appendingPathComponent("remote-projects.json") }

    struct Snapshot: Sendable, Equatable {
        fileprivate var revision: Data?
        fileprivate(set) var projects: [RemoteProject] = []
        subscript(_ id: UUID) -> RemoteProject? { projects.first { $0.workspaceID == id } }
    }

    private struct File: Codable {
        var version = 1
        var projects: [RemoteProject]
    }

    private func validate(_ projects: [RemoteProject]) throws {
        guard projects.count <= WorkspaceStore.maximumRecords else { throw RemoteProject.Problem.limit }
        var ids = Set<UUID>()
        for project in projects {
            _ = try project.checked()
            guard ids.insert(project.id).inserted else { throw RemoteProject.Problem.unavailable }
        }
    }

    func load() throws -> Snapshot {
        guard let data = try PrivateFile.readBounded(fileURL, maximumBytes: Self.maximumBytes) else {
            return Snapshot()
        }
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.version == 1 else { throw RemoteProject.Problem.unavailable }
        try validate(file.projects)
        // An unrecognized field might belong to a newer version. Never
        // erase it by decoding only the fields we know about.
        let encoded = try JSONEncoder().encode(file)
        guard let known = try JSONSerialization.jsonObject(with: encoded) as? NSDictionary,
              known.isEqual(try JSONSerialization.jsonObject(with: data)) else {
            throw RemoteProject.Problem.unavailable
        }
        return Snapshot(revision: data, projects: file.projects)
    }

    func replace(
        _ projects: [RemoteProject], reviewing before: Snapshot, shouldCommit: () -> Bool = { true }
    ) throws -> Snapshot {
        try validate(projects)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(File(projects: projects))
        guard data.count <= Self.maximumBytes else { throw RemoteProject.Problem.limit }
        try PrivateFile.createDirectory(at: directory)
        AppPaths.makeOwnerOnly(directory: directory)
        // Lock a dedicated owner-only file so unrelated stores in the same
        // Application Support folder do not contend with remote project saves.
        let lockURL = directory.appendingPathComponent(".remote-projects.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw RemoteProject.Problem.unavailable }
        defer { close(descriptor) }
        _ = makeOwnerOnly(descriptor: descriptor)
        var result: Int32
        repeat { result = flock(descriptor, LOCK_EX | LOCK_NB) } while result < 0 && errno == EINTR
        guard result == 0 else { throw RemoteProject.Problem.stale }
        defer { flock(descriptor, LOCK_UN) }
        do {
            try PrivateFile.replace(at: fileURL, with: data, shouldCommit: {
                do {
                    guard try PrivateFile.readBounded(fileURL, maximumBytes: Self.maximumBytes) == before.revision
                    else { return false }
                    return shouldCommit()
                } catch { return false }
            }, prepare: { makeOwnerOnly(descriptor: $0) })
        } catch let error as POSIXError where error.code == .ECANCELED {
            throw RemoteProject.Problem.stale
        }
        return Snapshot(revision: data, projects: projects)
    }
}
