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
import Synchronization

/// The same lease covers the whole batch, including any worker that a
/// timed-out PathProbe leaves behind. Never wait on filesystem I/O to cancel.
nonisolated final class AIRuleOperation: Sendable {
    private let cancelled = Mutex(false)
    private let beforeCommit: @Sendable () throws -> Void
    private static let committing = Mutex<Set<String>>([])

    init(beforeCommit: @escaping @Sendable () throws -> Void = {}) {
        self.beforeCommit = beforeCommit
    }

    var isCancelled: Bool { cancelled.withLock { $0 } }

    func cancel() { cancelled.withLock { $0 = true } }

    func answer<Value: Sendable>(
        timeout: DispatchTimeInterval, home: URL = AppPaths.userHomeDirectory,
        _ action: @escaping @Sendable (AIRulesManager) -> Value
    ) -> Value? {
        defer { cancel() }
        return PathProbe.answer(timeout: timeout) {
            action(AIRulesManager(homeDirectory: home, operation: self))
        }
    }

    func commit(_ file: AIRuleFile, change: () throws -> Void) throws {
        try beforeCommit()
        guard !isCancelled else { throw POSIXError(.ECANCELED) }
        let path = file.target.path
        guard Self.committing.withLock({ $0.insert(path).inserted }) else { throw POSIXError(.EBUSY) }
        defer { Self.committing.withLock { _ = $0.remove(path) } }
        guard try file.isCurrent() else { throw POSIXError(.ESTALE) }
        guard !isCancelled else { throw POSIXError(.ECANCELED) }
        try change()
    }
}

/// Read and commit against one destination. Path equality alone misses
/// replacement with identical bytes, chmod, and edits through another link.
nonisolated struct AIRuleFile {
    private struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL, following: Bool = false) throws {
            var info = stat()
            let result = following ? stat(url.path, &info) : lstat(url.path, &info)
            guard result == 0 else {
                if errno == ENOENT { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            device = info.st_dev
            inode = info.st_ino
            mode = info.st_mode
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private let source: URL
    private let entry: Version?
    private let version: Version?
    let target: URL
    let contents: String?

    init(_ url: URL) throws {
        source = url
        entry = try Version(url)
        target = try Self.destination(url)
        version = try Version(target)
        if let version, version.mode & S_IFMT != S_IFREG { throw POSIXError(.EINVAL) }
        guard try Version(url, following: true) == version else { throw POSIXError(.ESTALE) }
        switch UserFile.readTextBounded(at: url) {
        case .missing where version == nil: contents = nil
        case .text(let text) where version != nil: contents = text
        case .unreadable(let error): throw error
        default: throw POSIXError(.ESTALE)
        }
    }

    private static func destination(_ url: URL) throws -> URL {
        let resolved = UserFile.resolvingLinks(url)
        var parent = resolved.deletingLastPathComponent()
        var suffix = [resolved.lastPathComponent]
        // Resolve the existing ancestor even before the agent directory exists.
        while try Version(parent) == nil {
            suffix.append(parent.lastPathComponent)
            parent.deleteLastPathComponent()
        }
        return suffix.reversed().reduce(parent.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
    }

    func isCurrent() throws -> Bool {
        let latest = try AIRuleFile(source)
        guard entry == latest.entry, target.path == latest.target.path, version == latest.version,
            (contents ?? "").utf8.elementsEqual((latest.contents ?? "").utf8)
        else { return false }
        // The bounded read may itself have blocked.
        return try Version(source) == entry && Version(target) == version && Self.destination(source) == target
    }

    func commit(_ text: String?, operation: AIRuleOperation) throws {
        // Atomic replacement only checks the parent directory. Respect a read-only target too.
        if version != nil, access(target.path, W_OK) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
        }
        // Even an exact created envelope reached through a symlink must
        // leave the link usable. Never recursively remove a path.
        if text == nil, entry == version, version != nil {
            try operation.commit(self) {
                guard unlink(target.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            return
        }
        let data = Data((text ?? "").utf8)
        guard data.count <= UserFile.defaultMaximumBytes else { throw POSIXError(.EFBIG) }
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mode = (version?.mode ?? 0o600) & 0o777
        try PrivateFile.replace(at: target, with: data, commit: { temporary, destination in
            try operation.commit(self) {
                if version != nil {
                    try PrivateFile.renameTemporary(temporary, to: destination)
                } else {
                    // Publishing a new file must fail if someone got there first.
                    guard link(temporary.path, destination.path) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    unlink(temporary.path)
                }
            }
        }, prepare: { fchmod($0, mode) == 0 ? 0 : errno })
    }
}
