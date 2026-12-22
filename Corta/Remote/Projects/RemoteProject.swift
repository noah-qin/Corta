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

/// A deliberate association with one saved workspace. Host, user and port
/// are typed here or selected from SSH config. No terminal report, preset,
/// private key path or local directory is a source for this record.
nonisolated struct RemoteProject: Codable, Equatable, Sendable, Identifiable {
    let workspaceID: UUID
    let target: SSHTarget
    let directory: String
    let usesAlias: Bool
    var id: UUID { workspaceID }

    enum Problem: Error, Equatable {
        case target, directory, aliasUnavailable, unavailable, stale, limit
    }

    func checked() throws -> Self {
        guard target.identityFile == nil, target.key.utf8.count <= 512,
              SSHTarget(key: target.key) == target else { throw Problem.target }
        guard Self.validPath(directory) else { throw Problem.directory }
        return self
    }

    func verified(aliases: [String]) throws -> Self {
        let result = try checked()
        guard !usesAlias || aliases.contains(target.host) else { throw Problem.aliasUnavailable }
        return result
    }

    /// A project denotes an absolute path on a remote file system. Never
    /// resolve it on this Mac or expand shell syntax. Keep spaces intact.
    static func validPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= 4_096, Workspace.isPlainText(path) else { return false }
        if path == "/" { return true }
        return path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Match Corta's complete SSH connection key and byte-exact remote
    /// path components. Two spellings that look alike on a Mac can be
    /// separate directory names on the server.
    func contains(host: String, path: String) -> Bool {
        let path = Self.normalizedCopyPath(path)
        guard target.key.utf8.elementsEqual(host.utf8), Self.validPath(path), Self.validPath(directory)
        else { return false }
        if directory == "/" { return true }
        return path.utf8.elementsEqual(directory.utf8) || path.utf8.starts(with: (directory + "/").utf8)
    }

    /// Copy records may keep a trailing slash from an older listing. Match
    /// the same folder the browser would show, without accepting `.` or `..`.
    static func normalizedCopyPath(_ path: String) -> String {
        var end = path.endIndex
        while end > path.startIndex {
            let previous = path.index(before: end)
            guard previous > path.startIndex, path[previous] == "/" else { break }
            end = previous
        }
        return String(path[..<end])
    }
}
