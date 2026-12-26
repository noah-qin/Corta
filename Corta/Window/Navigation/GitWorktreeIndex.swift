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

import Darwin
import Foundation

/// Passive discovery only. Never invoke git, a shell, hooks, filters or
/// repository configuration. Read bounded regular files on a worker.
nonisolated struct GitWorktreeIndex: Sendable {
    struct Checkout: Hashable, Sendable {
        var root: String
        var branch: String
    }

    private(set) var checkouts: [Checkout] = []
    private(set) var current: [String: Checkout] = [:]

    init(directories: [String]) {
        var scanned = Set<String>()
        var visited = Set<String>()
        for path in directories.prefix(64) {
            guard !Task.isCancelled, path.hasPrefix("/"), visited.insert(path).inserted,
                  let root = DirectoryHistory.projectRoot(for: path) else { continue }
            let marker = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(".git")
            guard let repository = Self.repository(marker) else { continue }
            if scanned.insert(repository.path).inserted {
                checkouts += Self.list(repository)
            }
            current[path] = checkouts.first { $0.root == root }
                ?? checkouts.first { Self.sameObject($0.root, root, type: S_IFDIR) }
        }
    }

    private static func repository(_ marker: URL) -> URL? {
        if isDirectory(marker) { return marker }
        guard let gitdir = pointer(marker), gitdir.deletingLastPathComponent().lastPathComponent == "worktrees",
              let backlink = read(gitdir.appendingPathComponent("gitdir")), backlink.hasPrefix("/"),
              sameObject(backlink, marker.path, type: S_IFREG) else { return nil }
        let common = gitdir.deletingLastPathComponent().deletingLastPathComponent()
        return common.lastPathComponent == ".git" && isDirectory(common) ? common : nil
    }

    private static func list(_ repository: URL) -> [Checkout] {
        var found = [Checkout]()
        if let branch = head(repository) {
            found.append(Checkout(root: repository.deletingLastPathComponent().path, branch: branch))
        }
        let linked = repository.appendingPathComponent("worktrees")
        guard isDirectory(linked), let children = FileManager.default.enumerator(
            at: linked, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants])
        else { return found }
        for case let directory as URL in children.prefix(128) {
            if Task.isCancelled { break }
            guard isDirectory(directory), let branch = head(directory),
                let path = read(directory.appendingPathComponent("gitdir")), path.hasPrefix("/"),
                path.hasSuffix("/.git") else { continue }
            let marker = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
            guard let target = pointer(marker),
                sameObject(target.path, directory.path, type: S_IFDIR) else { continue }
            found.append(Checkout(root: marker.deletingLastPathComponent().path, branch: branch))
        }
        return found.sorted { $0.root < $1.root }
    }

    private static func head(_ directory: URL) -> String? {
        guard let reference = read(directory.appendingPathComponent("HEAD")) else { return nil }
        let prefix = "ref: refs/heads/"
        if reference.hasPrefix(prefix), reference.count > prefix.count {
            return String(reference.dropFirst(prefix.count))
        }
        guard [40, 64].contains(reference.count), reference.allSatisfy(\.isHexDigit) else { return nil }
        return String(reference.prefix(12))
    }

    private static func pointer(_ marker: URL) -> URL? {
        guard let reference = read(marker), reference.hasPrefix("gitdir: ") else { return nil }
        let path = String(reference.dropFirst(8))
        let url = URL(fileURLWithPath: path, isDirectory: true, relativeTo: marker.deletingLastPathComponent())
            .standardizedFileURL
        return isDirectory(url) ? url : nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Foundation may enumerate /var as /private/var. Compare the objects
    /// that Git points to, still refusing a symlink at either leaf.
    private static func sameObject(_ left: String, _ right: String, type: mode_t) -> Bool {
        var lhs = stat(), rhs = stat()
        return lstat(left, &lhs) == 0 && lstat(right, &rhs) == 0
            && lhs.st_mode & S_IFMT == type && rhs.st_mode & S_IFMT == type
            && lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private static func read(_ url: URL) -> String? {
        let file = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size > 0, info.st_size <= 4096 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        let count = bytes.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
        guard count == bytes.count, let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .newlines)
        guard !line.isEmpty, SFTPBrowserModel.peerText(line, limit: 4096) == line else { return nil }
        return line
    }
}
