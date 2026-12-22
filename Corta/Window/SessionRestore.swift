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

import AppKit

/// What a window was, in enough detail to open it again: the arrangement
/// (windows, splits, dividers, directories), never the contents. A
/// scrollback without its process is a screenshot pretending to be a
/// session.
nonisolated struct WindowState: Equatable, Sendable {
    /// Bumped when the saved shape changes beyond what `decodeIfPresent`
    /// absorbs. Absent in older data, hence the `0` default.
    ///
    /// 2 added `PaneLayout.pane`'s remote side (`#519`). A build that does not
    /// know it would restore a connection as a silent local shell, so these
    /// windows are skipped rather than restored wrongly; older state still
    /// decodes, because every new field is optional.
    static let currentVersion = 2

    var version: Int
    /// `TerminalTab.id`, so a tab's identity survives a relaunch; nil in
    /// older data mints a fresh one.
    var id: String?
    var frame: Frame
    var layout: PaneLayout
    /// `NSWindow.tabbingIdentifier`, to regroup tabs on restore.
    var tabGroupID: String?
    /// Position in the tab group, oldest first.
    var tabIndex: Int?
    /// Frontmost in its group; decodes `true` for untabbed or older data.
    var isSelectedTab: Bool
    var customTabTitle: String?

    init(
        frame: Frame, layout: PaneLayout, tabGroupID: String? = nil, tabIndex: Int? = nil,
        isSelectedTab: Bool = true
    ) {
        self.version = Self.currentVersion
        self.frame = frame
        self.layout = layout
        self.tabGroupID = tabGroupID
        self.tabIndex = tabIndex
        self.isSelectedTab = isSelectedTab
    }

    struct Frame: Codable, Equatable, Sendable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        init(_ rect: NSRect) {
            x = rect.origin.x
            y = rect.origin.y
            width = rect.width
            height = rect.height
        }

        var rect: NSRect { NSRect(x: x, y: y, width: width, height: height) }

        static let minimumSize = CGSize(width: 320, height: 200)
        static let defaultSize = CGSize(width: 900, height: 560)

        var isUsable: Bool {
            x.isFinite && y.isFinite && width.isFinite && height.isFinite
                && width >= Self.minimumSize.width && height >= Self.minimumSize.height
        }

        /// The saved rect moved and shrunk onto a display that exists now.
        /// Saved origins can name a point no display covers after an
        /// unplug, and AppKit doesn't correct a programmatic frame. Picks
        /// the screen overlapped most (else main), clamps to its
        /// `visibleFrame` (clear of menu bar and Dock), and checks for
        /// zero, negative or NaN sizes first, since `min`/`max` propagate
        /// NaN.
        func onScreen(
            _ screens: [NSScreen] = NSScreen.screens, preferredScreen: NSScreen? = nil,
            minimumSize: CGSize = WindowState.Frame.minimumSize
        ) -> NSRect {
            fitting(
                visibleFrames: screens.map(\.visibleFrame),
                preferredFrame: preferredScreen?.visibleFrame ?? (screens.isEmpty ? NSScreen.main?.visibleFrame : nil),
                minimumSize: minimumSize)
        }

        /// Geometry-only path for Dock and multi-display regression fixtures.
        func fitting(
            visibleFrames: [NSRect], preferredFrame: NSRect? = nil, minimumSize: CGSize = WindowState.Frame.minimumSize
        ) -> NSRect {
            let valid = x.isFinite && y.isFinite && width.isFinite && height.isFinite
                && width > 0 && height > 0 && width >= minimumSize.width && height >= minimumSize.height
            let saved = valid ? rect : NSRect(
                origin: x.isFinite && y.isFinite ? rect.origin : .zero,
                size: Self.defaultSize)
            let target = preferredFrame ?? visibleFrames.max(by: {
                $0.intersection(saved).area < $1.intersection(saved).area
            })
            guard let visible = target, !visible.isEmpty else { return saved }
            var result = saved
            result.size.width = min(result.width, visible.width)
            result.size.height = min(result.height, visible.height)
            result.origin.x = min(max(result.minX, visible.minX), visible.maxX - result.width)
            result.origin.y = min(max(result.minY, visible.minY), visible.maxY - result.height)
            return result
        }
    }
}

nonisolated extension WindowState: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, id, frame, layout, tabGroupID, tabIndex, isSelectedTab, customTabTitle
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 0
        id = try container.decodeIfPresent(String.self, forKey: .id)
        customTabTitle = try container.decodeIfPresent(String.self, forKey: .customTabTitle)
        frame = try container.decode(Frame.self, forKey: .frame)
        layout = try container.decode(PaneLayout.self, forKey: .layout)
        tabGroupID = try container.decodeIfPresent(String.self, forKey: .tabGroupID)
        tabIndex = try container.decodeIfPresent(Int.self, forKey: .tabIndex)
        isSelectedTab = try container.decodeIfPresent(Bool.self, forKey: .isSelectedTab) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encodeIfPresent(customTabTitle, forKey: .customTabTitle)
        try container.encode(frame, forKey: .frame)
        try container.encode(layout, forKey: .layout)
        try container.encodeIfPresent(tabGroupID, forKey: .tabGroupID)
        try container.encodeIfPresent(tabIndex, forKey: .tabIndex)
        try container.encode(isSelectedTab, forKey: .isSelectedTab)
    }
}

extension NSRect {
    /// Zero for the null rect a non-overlapping `intersection` returns.
    fileprivate nonisolated var area: CGFloat {
        isNull || isEmpty ? 0 : width * height
    }
}

/// What a saved pane recorded of a session that was not a plain local shell
/// (`#519`). Nothing here comes from the screen: a target is the connect
/// sheet's own destination — the value Recent Hosts keeps — and `launcher`
/// records only that a remote launcher was in front, so a restored local
/// shell can say it was remote. A hand-typed `ssh` keeps no destination,
/// because its only host text is child output (`SECURITY.md` §2).
nonisolated enum PaneRemoteRestore: Equatable, Sendable {
    /// `SSHTarget.key` the connect sheet opened the pane with.
    case target(String)
    /// A remote launcher was in front; there is no destination to keep.
    case launcher
}

nonisolated extension PaneRemoteRestore: Codable {
    private enum CodingKeys: String, CodingKey {
        case target, launcher
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A target this build cannot read (an older or hand-edited file) is
        // still the fact of a remote launcher: the note is right, and no
        // destination is trusted that ssh could not be given.
        if let key = try container.decodeIfPresent(String.self, forKey: .target),
            SSHTarget(key: key) != nil
        {
            self = .target(key)
        } else {
            self = .launcher
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .target(let key): try container.encode(key, forKey: .target)
        case .launcher: try container.encode(true, forKey: .launcher)
        }
    }
}

/// What a restored pane does before spawning, from the saved remote side
/// (`#519`). Pure, so the decision is tested without a window.
nonisolated enum RestoredRemoteAction: Equatable {
    /// Nothing saved, or a Reconnect: spawn what the pane was saved with.
    case spawn
    /// A connect-sheet destination: show the ended panel, run nothing.
    case connectionPanel(SSHTarget)
    /// A hand-typed launcher: a local shell, and a note that it was remote.
    case spawnWithRemoteNote

    /// - Parameter strictRespawn: Reconnect reuses the saved command; it is
    ///   never the restored panel again.
    static func forRestore(_ remote: PaneRemoteRestore?, strictRespawn: Bool) -> Self {
        guard !strictRespawn, let remote else { return .spawn }
        switch remote {
        case .target(let key):
            // The target was validated when it was saved and again when it was
            // read; one this build still cannot read keeps the fact of the
            // launcher rather than becoming a silent shell.
            return SSHTarget(key: key).map(Self.connectionPanel) ?? .spawnWithRemoteNote
        case .launcher:
            return .spawnWithRemoteNote
        }
    }
}

/// The split tree as a value, mirroring `SplitTree`.
nonisolated indirect enum PaneLayout: Equatable, Sendable {
    /// A pane: its last OSC 7 directory (always local; remote reports become
    /// `RemoteContext`), its preset, whether it had focus, and what it knew of
    /// a remote session (`PaneRemoteRestore`, `#519`).
    case pane(
        directory: String?, presetName: String? = nil, isFocused: Bool = false,
        remote: PaneRemoteRestore? = nil, workspace: WorkspaceSlot? = nil)
    /// - Parameter position: the divider as a fraction, so proportions hold
    ///   on another display or window size.
    case split(vertical: Bool, position: Double, first: PaneLayout, second: PaneLayout)

    func omittingSSHDestinations() -> PaneLayout {
        switch self {
        case .pane(let directory, let preset, let focused, .target, let slot):
            return .pane(directory: directory, presetName: preset, isFocused: focused, remote: .launcher,
                         workspace: slot)
        case .pane:
            return self
        case .split(let vertical, let position, let first, let second):
            return .split(
                vertical: vertical, position: position,
                first: first.omittingSSHDestinations(), second: second.omittingSSHDestinations())
        }
    }

    /// The first pane in tree order: the root pane, created before the layout
    /// is applied.
    var firstDirectory: String? {
        switch self {
        case .pane(let directory, _, _, _, _): return directory
        case .split(_, _, let first, _): return first.firstDirectory
        }
    }

    /// As `firstDirectory`, for the preset.
    var firstPresetName: String? {
        switch self {
        case .pane(_, let presetName, _, _, _): return presetName
        case .split(_, _, let first, _): return first.firstPresetName
        }
    }

    /// As `firstDirectory`, for the saved remote side.
    var firstRemote: PaneRemoteRestore? {
        switch self {
        case .pane(_, _, _, let remote, _): return remote
        case .split(_, _, let first, _): return first.firstRemote
        }
    }

    /// Outside this a pane can't hold a prompt; such a value is corruption.
    static let dividerRange: ClosedRange<Double> = 0.05...0.95

    /// The deepest tree restored (4096 panes). A hostile or truncated file
    /// nested thousands deep would exhaust the stack in the recursive decode
    /// and walks; below the cap the deeper half becomes a pane.
    static let maximumDepth = 12

    /// Repairs impossible geometry: clamps dividers (non-finite centres) and
    /// collapses nesting past `maximumDepth`. Repaired, not rejected: one bad
    /// divider is still the user's arrangement.
    func validated(depth: Int = 0) -> PaneLayout {
        switch self {
        case .pane:
            return self
        case .split(let vertical, let position, let first, let second):
            guard depth < Self.maximumDepth else {
                return .pane(
                    directory: firstDirectory, remote: first.firstRemote,
                    workspace: first.firstWorkspaceSlot)
            }
            let clamped =
                position.isFinite
                ? min(max(position, Self.dividerRange.lowerBound), Self.dividerRange.upperBound)
                : 0.5
            return .split(
                vertical: vertical, position: clamped,
                first: first.validated(depth: depth + 1),
                second: second.validated(depth: depth + 1))
        }
    }

    /// Drops directories that don't exist locally (a remote path from before
    /// host filtering, an unmounted volume) to nil, which restores home.
    func droppingMissingDirectories(
        isDirectory: (String) -> Bool = PathProbe.isDirectory
    ) -> PaneLayout {
        switch self {
        case .pane(let directory, let presetName, let isFocused, let remote, let slot):
            if let directory, !isDirectory(directory) {
                return .pane(
                    directory: nil, presetName: presetName, isFocused: isFocused,
                    remote: remote, workspace: slot)
            }
            return self
        case .split(let vertical, let position, let first, let second):
            return .split(
                vertical: vertical, position: position,
                first: first.droppingMissingDirectories(isDirectory: isDirectory),
                second: second.droppingMissingDirectories(isDirectory: isDirectory))
        }
    }

    /// Every directory the layout names.
    var directories: [String] {
        switch self {
        case .pane(let directory, _, _, _, _): return directory.map { [$0] } ?? []
        case .split(_, _, let first, let second): return first.directories + second.directories
        }
    }

    /// WindowState v2 cannot carry a workspace slot. Saving one would restore
    /// the pane as an ordinary shell in home; leave it out until `#680`.
    var containsWorkspaceSlot: Bool {
        switch self {
        case .pane(_, _, _, _, let workspace): workspace != nil
        case .split(_, _, let first, let second):
            first.containsWorkspaceSlot || second.containsWorkspaceSlot
        }
    }
}

nonisolated extension PaneLayout: Codable {
    private enum CodingKeys: String, CodingKey {
        case pane, split
    }

    /// Matches the JSON Swift's synthesis used to produce, so older state
    /// still decodes; newer keys are optional.
    private struct PanePayload: Codable {
        var directory: String?
        var presetName: String?
        var isFocused: Bool?
        /// Absent before `#519`, and in state a newer build wrote; both
        /// restore as they always did.
        var remote: PaneRemoteRestore?
    }

    private struct SplitPayload: Codable {
        var vertical: Bool
        var position: Double
        var first: PaneLayout
        var second: PaneLayout
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let pane = try container.decodeIfPresent(PanePayload.self, forKey: .pane) {
            self = .pane(
                directory: pane.directory, presetName: pane.presetName,
                isFocused: pane.isFocused ?? false, remote: pane.remote)
        } else {
            let split = try container.decode(SplitPayload.self, forKey: .split)
            self = .split(
                vertical: split.vertical, position: split.position, first: split.first,
                second: split.second)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let directory, let presetName, let isFocused, let remote, _):
            try container.encode(
                PanePayload(
                    directory: directory, presetName: presetName, isFocused: isFocused,
                    remote: remote),
                forKey: .pane)
        case .split(let vertical, let position, let first, let second):
            try container.encode(
                SplitPayload(vertical: vertical, position: position, first: first, second: second),
                forKey: .split)
        }
    }
}

/// Reads and writes the saved arrangement in Application Support, not the
/// config file: it is state, not settings, and would churn the file on
/// every move. `restore-windows = false` stops reads and writes alike.
nonisolated struct SessionRestore: Sendable {
    /// Where the state lives: Application Support for the app, a temporary
    /// directory for a test.
    let directory: URL
    var storesSSHDestinations = false

    /// Capture the privacy choice before sending the store to a worker queue.
    @MainActor static var standard: SessionRestore {
        SessionRestore(
            directory: AppPaths.applicationSupportDirectory,
            storesSSHDestinations: ConfigurationStore.shared.configuration.restoreSSHDestinations)
    }

    var fileURL: URL { directory.appendingPathComponent("state.json") }
    var failedRestoreURL: URL { directory.appendingPathComponent("state.failed-restore.json") }

    /// How long a launch waits for the saved directories to answer; one that
    /// has not is restored as the home directory.
    static let directoryCheckTimeout: DispatchTimeInterval = .seconds(1)

    /// The saved windows, oldest first. A malformed file counts as none:
    /// better a fresh window than a terminal that won't launch.
    func load() -> [WindowState] {
        let current = loadUnchecked()
        // All at once and bounded, but the caller waits for them: a launch goes
        // through `PathProbe.directories(among:timeout:then:)` instead.
        let existing = PathProbe.directories(
            among: current.flatMap { $0.layout.validated().directories },
            timeout: Self.directoryCheckTimeout)
        return Self.droppingMissingDirectories(current, existing: existing)
    }

    /// The saved windows of a format this build reads, their directories not
    /// yet checked. The file is Corta's own, in Application Support.
    func loadUnchecked() -> [WindowState] {
        (try? readLayout()) ?? []
    }

    private func readLayout() throws -> [WindowState] {
        let data: Data
        do {
            data = try PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch let error as POSIXError where error.code == .ENOENT {
            return []
        }
        guard let states = try? JSONDecoder().decode([WindowState].self, from: data) else { return [] }
        // Skip windows from a newer format rather than guess.
        return forPersistence(states.filter { $0.version <= WindowState.currentVersion })
    }

    private func forPersistence(_ states: [WindowState]) -> [WindowState] {
        guard !storesSSHDestinations else { return states }
        return states.map { saved in
            var state = saved
            state.layout = saved.layout.omittingSSHDestinations()
            return state
        }
    }

    /// Each window with what `existing` did not confirm replaced by home.
    nonisolated static func droppingMissingDirectories(
        _ states: [WindowState], existing: Set<String>
    ) -> [WindowState] {
        states.map { saved in
            var state = saved
            state.layout = saved.layout.validated().droppingMissingDirectories {
                existing.contains($0)
            }
            return state
        }
    }

    // MARK: - Surviving a crash

    /// Present only while a restore is applied. A crash during restore leaves
    /// it, and the next launch starts fresh; a crash at any other time leaves
    /// the debounced state to restore from.
    var markerURL: URL { directory.appendingPathComponent("restore-in-progress") }

    /// The previous launch died mid-restore; that layout is not retried.
    var previousRestoreFailed: Bool {
        FileManager.default.fileExists(atPath: markerURL.path)
    }

    func beginRestore() {
        try? PrivateFile.write(Data(), to: markerURL)
    }

    func endRestore() {
        try? FileManager.default.removeItem(at: markerURL)
    }

    /// What a launch does with the saved arrangement; separate from
    /// `AppDelegate` so a leftover marker can be tested as a file.
    enum RestoreDecision: Equatable, Sendable {
        case skipAfterFailure
        case nothingToRestore
        case restore([WindowState])
    }

    func decideRestore(loading load: (() -> [WindowState])? = nil) -> RestoreDecision {
        if previousRestoreFailed { return .skipAfterFailure }
        let states = load?() ?? self.load()
        return states.isEmpty ? .nothingToRestore : .restore(states)
    }

    func readRestoreDecision() throws -> RestoreDecision {
        if previousRestoreFailed { return .skipAfterFailure }
        let states = try readLayout()
        return states.isEmpty ? .nothingToRestore : .restore(states)
    }

    func save(_ states: [WindowState]) {
        let url = fileURL
        // Windows saved by a newer Corta are skipped on load; written over,
        // they would be gone when the newer build runs again.
        guard !holdsNewerState() else { return }
        do {
            let data = try JSONEncoder().encode(forPersistence(states))
            // Owner-only, as `recent-hosts.json`: directories say where you work.
            try PrivateFile.write(data, to: url)
        } catch {
            // Losing the arrangement is not worth interrupting a quit for.
        }
    }

    /// The largest arrangement read: windows, tabs and splits as JSON are
    /// kilobytes.
    static let maximumStateBytes = 8 << 20

    /// The file on disk has a window from a newer format. Read as the layout
    /// is — no link followed, bounded in time and size — and a file that
    /// cannot be read counts as one: it is not written over unseen.
    func holdsNewerState() -> Bool {
        struct VersionProbe: Decodable { var version: Int? }
        let data: Data?
        do {
            data = try PrivateFile.readBounded(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch {
            return true
        }
        guard let data, let probes = try? JSONDecoder().decode([VersionProbe].self, from: data)
        else { return false }
        return probes.contains { ($0.version ?? 0) > WindowState.currentVersion }
    }

    /// Restore turned off: the arrangement and the mid-restore marker both
    /// go — a marker left behind made the next launch with restore on skip
    /// an arrangement that never failed. A failed restore's set-aside copy
    /// stays, for recovery by hand.
    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        endRestore()
    }

    /// Keep the most recent failed arrangement for manual recovery. The
    /// marker is cleared only after moving the layout out of the restore path.
    func setAsideFailedRestore() throws {
        if rename(fileURL.path, failedRestoreURL.path) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        endRestore()
    }
}
