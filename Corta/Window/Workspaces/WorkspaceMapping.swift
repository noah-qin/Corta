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

/// A mapping is a review of one explicit save. It has no reference to
/// a live window, terminal contents, the workspace store or any Git state.
nonisolated struct WorkspaceMapping: Equatable, Sendable {
    enum Problem: Error, Equatable {
        case invalidRoot, unavailableTarget, incomplete, changed, timedOut, cannotFit
    }

    enum Assessment: Equatable {
        case verified, outsideSource, sourceLink, sourceUnverified, targetLink, targetUnavailable
    }

    /// Short-lived proof for a preview. Persist only the resolved path.
    struct Folder: Equatable, Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t

        static func resolve(_ path: String) -> Self? {
            guard WorkspacePaneStart.validPath(path), let bytes = realpath(path, nil) else { return nil }
            defer { free(bytes) }
            guard let canonical = String(validatingCString: bytes),
                WorkspacePaneStart.validPath(canonical) else { return nil }
            let descriptor = open(canonical, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard descriptor >= 0 else { return nil }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) >= 0,
                let opened = buffer.withUnsafeBufferPointer({
                    $0.baseAddress.flatMap { String(validatingCString: $0) }
                }),
                opened == canonical,
                access(canonical, R_OK | X_OK) == 0 else { return nil }
            return Self(path: canonical, device: info.st_dev, inode: info.st_ino)
        }
    }

    enum Choice: Equatable {
        case mapped, original, replacement(String, Folder), pending
    }

    struct Row: Identifiable, Equatable {
        let path: String
        let count: Int
        let original: Folder?
        let suggested: String?
        let destination: Folder?
        let assessment: Assessment
        var choice: Choice?
        var id: String { path }

        var canKeepOriginal: Bool {
            guard original != nil else { return false }
            return assessment == .outsideSource || assessment == .sourceLink || assessment == .targetLink
        }

        var confirmed: Folder? {
            switch choice {
            case .mapped: destination
            case .original: canKeepOriginal ? original : nil
            case .replacement(_, let folder): folder
            default: nil
            }
        }

        var isReady: Bool { choice == .pending || confirmed != nil }
    }

    let saved: Workspace
    let sourceRoot: String
    let targetRoot: String
    let source: Folder?
    let target: Folder
    var rows: [Row]

    /// Split before comparing. Collapsing ".." here would conceal a
    /// preceding link and could make an unrelated path appear contained.
    static func components(_ path: String) -> [String]? {
        guard WorkspacePaneStart.validPath(path) else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.contains(".."), !parts.contains(".") else { return nil }
        return parts
    }

    private static func suffix(_ path: String, below root: String) -> [String]? {
        guard let leaf = components(path), let parents = components(root),
            leaf.starts(with: parents) else { return nil }
        return Array(leaf.dropFirst(parents.count))
    }

    /// Prefer the saved path's own components so a symlink name is kept.
    /// Reject `.`/`..` before any alias fallback, and match only the root
    /// prefix against `canonicalRoot` so remaining components are still
    /// walked for symlink escapes.
    private static func relativeParts(
        saved path: String, original: Folder?, typedRoot: String, canonicalRoot: Folder?,
        resolve: (String) -> Folder?
    ) -> [String]? {
        guard let savedParts = components(path) else { return nil }
        if let parts = suffix(path, below: typedRoot) { return parts }
        guard original != nil, let canonicalRoot else { return nil }
        if savedParts.isEmpty { return resolve("/") == canonicalRoot ? [] : nil }
        var prefix = ""
        for index in savedParts.indices {
            prefix += "/" + savedParts[index]
            if resolve(prefix) == canonicalRoot {
                return Array(savedParts.dropFirst(index + 1))
            }
        }
        return nil
    }

    private static func append(_ parts: [String], to root: String) -> String {
        let base = root == "/" ? "" : root
        return parts.isEmpty ? root : base + "/" + parts.joined(separator: "/")
    }

    /// Resolve every existing parent, even for a missing final component
    /// or a link which eventually returns to the root.
    private static func walk(
        _ parts: [String], from root: String, inside boundary: Folder,
        resolve: (String) -> Folder?
    ) -> (folder: Folder?, escape: Bool) {
        var location = boundary
        var path = root
        for component in parts {
            path = append([component], to: path)
            guard let next = resolve(path) else { return (nil, false) }
            guard suffix(next.path, below: boundary.path) != nil else { return (nil, true) }
            location = next
        }
        return (location, false)
    }

    static func inspect(
        _ saved: Workspace, from old: String, to new: String,
        resolve: (String) -> Folder? = Folder.resolve
    ) throws -> Self {
        guard let sourceParts = components(old), let targetParts = components(new) else { throw Problem.invalidRoot }
        let from = "/" + sourceParts.joined(separator: "/")
        let to = "/" + targetParts.joined(separator: "/")
        guard let target = resolve(to) else { throw Problem.unavailableTarget }
        let source = resolve(from)
        let counts = Dictionary(grouping: saved.panes.compactMap(\.start.directory), by: { $0 })
        let rows = saved.startPaths.map { path -> Row in
            let original = resolve(path)
            func row(_ status: Assessment, _ suggestion: String? = nil, _ destination: Folder? = nil) -> Row {
                Row(path: path, count: counts[path]?.count ?? 0, original: original,
                    suggested: suggestion, destination: destination, assessment: status,
                    choice: status == .verified ? .mapped : nil)
            }
            guard let parts = relativeParts(
                saved: path, original: original, typedRoot: from, canonicalRoot: source, resolve: resolve)
            else { return row(.outsideSource) }
            var verified = false
            if let source {
                let check = walk(parts, from: from, inside: source, resolve: resolve)
                if check.escape { return row(.sourceLink) }
                verified = check.folder != nil && original == check.folder
            }
            let proposed = append(parts, to: to)
            let result = walk(parts, from: to, inside: target, resolve: resolve)
            if result.escape { return row(.targetLink, proposed) }
            guard let folder = result.folder else { return row(.targetUnavailable, proposed) }
            return row(verified ? .verified : .sourceUnverified, proposed, folder)
        }
        return Self(saved: saved, sourceRoot: from, targetRoot: to, source: source, target: target, rows: rows)
    }
}

nonisolated extension WorkspaceMapping {
    /// Re-evaluate the evidence at confirmation. A transient launch may
    /// downgrade just the affected slot to a non-executable card. A write
    /// must match every reviewed choice or return to the form unchanged.
    func verifiedChoices(temporary: Bool) throws -> [String: Choice] {
        guard rows.allSatisfy(\.isReady) else { throw Problem.incomplete }
        let needsInspect = rows.contains { $0.choice == .mapped }
        let updated = needsInspect ? (try? Self.inspect(saved, from: sourceRoot, to: targetRoot)) : nil
        let updatedByID = updated.map { Dictionary(uniqueKeysWithValues: $0.rows.map { ($0.id, $0) }) }
        var result = [String: Choice]()
        for row in rows {
            guard let choice = row.choice else { throw Problem.incomplete }
            let stable: Bool
            switch choice {
            case .pending: stable = true
            case .original: stable = row.canKeepOriginal && Folder.resolve(row.path) == row.original
            case let .replacement(path, folder): stable = Folder.resolve(path) == folder
            case .mapped:
                let fresh = updatedByID?[row.id]
                stable = updated?.source == source && updated?.target == target && row.destination != nil
                    && fresh?.destination == row.destination && fresh?.original == row.original
                    && fresh?.assessment == row.assessment
            }
            guard stable || temporary else { throw Problem.changed }
            result[row.path] = stable ? choice : .pending
        }
        return result
    }

    func result(temporary: Bool, newName: String? = nil) throws -> Workspace {
        let verified = try verifiedChoices(temporary: temporary)
        let rowsByPath = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0) })
        let fresh = temporary || newName != nil
        var record = saved
        if fresh { record.id = UUID() }
        if let newName { record.name = Workspace.normalizedName(newName) }
        for index in record.tabs.indices {
            if fresh { record.tabs[index].id = UUID() }
            record.tabs[index].layout = try saved.tabs[index].layout.remapping(fresh: fresh) { start in
                guard let path = start.directory else { return start }
                guard let decision = verified[path] else { throw Problem.incomplete }
                if decision == .pending {
                    switch start.kind {
                    case .local, .chooseDirectory: return .chooseDirectory
                    case .remote: return .manualRemote(fallbackDirectory: nil)
                    case .preset: return .manualPreset(fallbackDirectory: nil)
                    }
                }
                guard let path = rowsByPath[path]?.confirmed?.path else { throw Problem.incomplete }
                return .mapped(start.kind, path)
            }
        }
        return try record.checked()
    }
}

nonisolated extension WorkspaceLayout {
    fileprivate func remapping(
        fresh: Bool, transform: (WorkspacePaneStart) throws -> WorkspacePaneStart
    ) rethrows -> Self {
        switch self {
        case .pane(var pane):
            if fresh { pane.id = UUID() }
            pane.start = try transform(pane.start)
            return .pane(pane)
        case let .split(vertical, fraction, first, second):
            return try .split(
                vertical: vertical, position: fraction,
                first: first.remapping(fresh: fresh, transform: transform),
                second: second.remapping(fresh: fresh, transform: transform))
        }
    }
}
