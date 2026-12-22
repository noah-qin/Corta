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

/// A manual template has no field for a command, host or preset identifier.
/// Even a connection made with the Connect sheet is only a kind of slot.
nonisolated enum WorkspacePaneStart: Equatable, Sendable {
    case localDirectory(String)
    case manualRemote(fallbackDirectory: String?)
    case manualPreset(fallbackDirectory: String?)

    /// A deliberate non-executable choice. No previous or guessed path
    /// is kept, even if an offline folder later appears on this Mac.
    case chooseDirectory
    /// Only a canonical destination the user reviewed. Recheck the
    /// directory on every launch, including explicit local alternatives.
    case mapped(Kind, String)

    enum Kind: String, Codable, Sendable {
        case local, remote, preset, chooseDirectory
        var isManual: Bool { self == .remote || self == .preset }
    }

    var requiresMappingFormat: Bool {
        switch self {
        case .mapped, .chooseDirectory: true
        default: false
        }
    }

    var isMapped: Bool {
        if case .mapped = self { return true }
        return false
    }

    var kind: Kind {
        switch self {
        case .localDirectory: .local
        case .manualRemote: .remote
        case .manualPreset: .preset
        case .chooseDirectory: .chooseDirectory
        case .mapped(let kind, _): kind
        }
    }

    var directory: String? {
        switch self {
        case .localDirectory(let path): path
        case .manualRemote(let path), .manualPreset(let path): path
        case .chooseDirectory: nil
        case .mapped(_, let path): path
        }
    }

    static func validPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= 1_024, Workspace.isPlainText(path) else {
            return false
        }
        // A confirmed start folder is already absolute; `.` and `..` would
        // still chdir somewhere the saved path does not name.
        return !path.split(separator: "/", omittingEmptySubsequences: false)
            .contains { $0 == "." || $0 == ".." }
    }
}

nonisolated extension WorkspacePaneStart: Codable {
    private enum CodingKeys: CodingKey { case kind, directory, mapped }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let path = try fields.decodeIfPresent(String.self, forKey: .directory)
        if let path, !Self.validPath(path) { throw WorkspaceStore.Failure.invalid }
        let kind = try fields.decode(Kind.self, forKey: .kind)
        if try fields.decodeIfPresent(Bool.self, forKey: .mapped) == true {
            guard let path, kind != .chooseDirectory else { throw WorkspaceStore.Failure.invalid }
            self = .mapped(kind, path)
            return
        }
        switch kind {
        case .chooseDirectory:
            guard path == nil else { throw WorkspaceStore.Failure.invalid }
            self = .chooseDirectory
        case .local:
            guard let path else { throw WorkspaceStore.Failure.invalid }
            self = .localDirectory(path)
        case .remote: self = .manualRemote(fallbackDirectory: path)
        case .preset: self = .manualPreset(fallbackDirectory: path)
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(kind, forKey: .kind)
        if isMapped { try fields.encode(true, forKey: .mapped) }
        try fields.encodeIfPresent(directory, forKey: .directory)
    }
}

nonisolated struct WorkspacePane: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var isFocused: Bool
    var start: WorkspacePaneStart
}

nonisolated indirect enum WorkspaceLayout: Codable, Equatable, Sendable {
    case pane(WorkspacePane)
    case split(vertical: Bool, position: Double, first: WorkspaceLayout, second: WorkspaceLayout)

    var panes: [WorkspacePane] {
        switch self {
        case .pane(let pane): [pane]
        case .split(_, _, let first, let second): first.panes + second.panes
        }
    }

    /// Validate the tree before any unbounded recursive operation, including
    /// encoding. Geometry can be clamped, but no leaf can be silently dropped.
    func checked(depth: Int = 0) throws -> Self {
        switch self {
        case .pane(let pane):
            guard !pane.start.isMapped || pane.start.kind != .chooseDirectory else {
                throw WorkspaceStore.Failure.invalid
            }
            if let path = pane.start.directory, !WorkspacePaneStart.validPath(path) {
                throw WorkspaceStore.Failure.invalid
            }
            return self
        case .split(let vertical, let position, let first, let second):
            guard depth < PaneLayout.maximumDepth, position.isFinite else { throw WorkspaceStore.Failure.invalid }
            let range = PaneLayout.dividerRange
            return .split(
                vertical: vertical, position: min(max(position, range.lowerBound), range.upperBound),
                first: try first.checked(depth: depth + 1), second: try second.checked(depth: depth + 1))
        }
    }

    private enum CodingKeys: CodingKey { case pane, split }

    private struct Split: Codable {
        var vertical: Bool
        var position: Double
        var first: WorkspaceLayout
        var second: WorkspaceLayout
    }

    init(from decoder: Decoder) throws {
        // Each descent adds both "split" and "first" or "second".
        guard decoder.codingPath.count <= 2 * PaneLayout.maximumDepth + 6 else {
            throw WorkspaceStore.Failure.invalid
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard fields.allKeys.count == 1 else { throw WorkspaceStore.Failure.invalid }
        if fields.contains(.pane) {
            self = .pane(try fields.decode(WorkspacePane.self, forKey: .pane))
        } else {
            let split = try fields.decode(Split.self, forKey: .split)
            self = .split(
                vertical: split.vertical, position: split.position, first: split.first, second: split.second)
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let pane): try fields.encode(pane, forKey: .pane)
        case .split(let vertical, let position, let first, let second):
            try fields.encode(
                Split(vertical: vertical, position: position, first: first, second: second), forKey: .split)
        }
    }
}

nonisolated struct WorkspaceTab: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var customTitle: String?
    var layout: WorkspaceLayout
}

nonisolated struct Workspace: Codable, Equatable, Sendable, Identifiable {
    struct Size: Codable, Equatable, Sendable {
        static let maximumDimension: Double = 16_384

        var width: Double
        var height: Double
    }

    var id = UUID()
    var name: String
    var size: Size
    var tabs: [WorkspaceTab]
    var selectedTabIndex: Int
    var panes: [WorkspacePane] { tabs.flatMap { $0.layout.panes } }

    static func isPlainText(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            $0.properties.generalCategory == .control || $0.properties.isBidiControl
                || $0.properties.generalCategory == .lineSeparator
                || $0.properties.generalCategory == .paragraphSeparator
        }
    }

    static func normalizedName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // Preserve joiners inside names (including emoji sequences), but
        // a name made only of spaces and invisible marks cannot identify
        // a window, even in accessibility labels.
        return trimmed.unicodeScalars.contains {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
        } ? trimmed : ""
    }

    /// Lowercasing alone misses equivalent names such as Straße and STRASSE.
    static func nameKey(_ name: String) -> String {
        name.folding(options: .caseInsensitive, locale: nil)
    }

    func checked() throws -> Self {
        guard name == Self.normalizedName(name), !name.isEmpty, name.utf8.count <= 512,
            Self.isPlainText(name),
            size.width.isFinite, size.width > 0, size.width <= Size.maximumDimension,
            size.height.isFinite, size.height > 0, size.height <= Size.maximumDimension,
            tabs.indices.contains(selectedTabIndex), tabs.count <= 64
        else { throw WorkspaceStore.Failure.invalid }
        var record = self
        var identities: Set<UUID> = [id]
        var count = 0
        for index in tabs.indices {
            let tab = tabs[index]
            guard identities.insert(tab.id).inserted else { throw WorkspaceStore.Failure.invalid }
            if let title = tab.customTitle, title.utf8.count > 1_024 || !Self.isPlainText(title) {
                throw WorkspaceStore.Failure.invalid
            }
            let checked = try tab.layout.checked()
            let panes = checked.panes
            count += panes.count
            guard count <= 128, panes.filter(\.isFocused).count == 1 else { throw WorkspaceStore.Failure.invalid }
            for pane in panes where !identities.insert(pane.id).inserted { throw WorkspaceStore.Failure.invalid }
            record.tabs[index].layout = checked
        }
        return record
    }
}
