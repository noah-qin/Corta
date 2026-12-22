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
import CortaPOSIX
import Synchronization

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
    /// 3 retains the outer pane/split shape. Older builds can decode the
    /// array, skip these windows, and preserve a file carrying new intent.
    static let currentVersion = 3
    /// Only a pending guarded or pathless local start needs v4. A v3
    /// reader skips that tab and retains the original state file.
    static let mappingVersion = 4

    private static func requiredVersion(_ layout: PaneLayout) -> Int {
        layout.requiresMappingFormat ? mappingVersion : currentVersion
    }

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
    var workspaceID: UUID?
    var workspaceTabID: UUID?
    var workspaceImport: Bool?

    init(
        frame: Frame, layout: PaneLayout, tabGroupID: String? = nil, tabIndex: Int? = nil,
        isSelectedTab: Bool = true
    ) {
        self.version = Self.requiredVersion(layout)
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
        case workspaceID, workspaceTabID, workspaceImport
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 0
        id = try container.decodeIfPresent(String.self, forKey: .id)
        customTabTitle = try container.decodeIfPresent(String.self, forKey: .customTabTitle)
        frame = try container.decode(Frame.self, forKey: .frame)
        layout = try container.decode(PaneLayout.self, forKey: .layout)
        if version < Self.mappingVersion, layout.requiresMappingFormat { throw WorkspaceStore.Failure.invalid }
        if version >= 3 {
            workspaceID = try container.decodeIfPresent(UUID.self, forKey: .workspaceID)
            workspaceTabID = try container.decodeIfPresent(UUID.self, forKey: .workspaceTabID)
            workspaceImport = try container.decodeIfPresent(Bool.self, forKey: .workspaceImport)
        } else {
            layout = layout.withoutWorkspace
        }
        tabGroupID = try container.decodeIfPresent(String.self, forKey: .tabGroupID)
        tabIndex = try container.decodeIfPresent(Int.self, forKey: .tabIndex)
        isSelectedTab = try container.decodeIfPresent(Bool.self, forKey: .isSelectedTab) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.requiredVersion(layout), forKey: .version)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encodeIfPresent(workspaceID, forKey: .workspaceID)
        try container.encodeIfPresent(workspaceTabID, forKey: .workspaceTabID)
        try container.encodeIfPresent(workspaceImport, forKey: .workspaceImport)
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
                return .pane(directory: firstDirectory, remote: first.firstRemote, workspace: firstWorkspaceSlot)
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
    var unreadRestoreURL: URL { directory.appendingPathComponent("state.unread.json") }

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
        let archive = try? JSONDecoder().decode(RestoreArchive.self, from: data)
        return forPersistence((archive?.states ?? []).map { saved in
            var state = saved
            state.layout = saved.layout.validated()
            return state
        })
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

    private struct FileStamp: Equatable, Sendable {
        var device: dev_t
        var inode: ino_t
        var modifiedSeconds: Int
        var modifiedNanos: Int
        var size: off_t

        static func read(at path: String) -> Self? {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Self(
                device: info.st_dev, inode: info.st_ino,
                modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanos: info.st_mtimespec.tv_nsec,
                size: info.st_size)
        }
    }

    private static let lastWrittenStamps = Mutex<[String: FileStamp]>([:])

    private var hasUnchangedOwnWrite: Bool {
        guard let expected = Self.lastWrittenStamps.withLock({ $0[fileURL.path] }),
            let current = FileStamp.read(at: fileURL.path)
        else { return false }
        return expected == current
    }

    private func recordOwnWrite() {
        let stamp = FileStamp.read(at: fileURL.path)
        Self.lastWrittenStamps.withLock { $0[fileURL.path] = stamp }
    }

    func save(_ states: [WindowState]) {
        let url = fileURL
        // Windows saved by a newer Corta are skipped on load; written over,
        // they would be gone when the newer build runs again. Skip the full
        // read/decode when the file on disk matches our own last write.
        if !hasUnchangedOwnWrite, holdsNewerState() { return }
        do {
            let data = try JSONEncoder().encode(forPersistence(states))
            guard data.count <= Self.maximumStateBytes else { return }
            // Owner-only, as `recent-hosts.json`: directories say where you work.
            try PrivateFile.write(data, to: url)
            recordOwnWrite()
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
        let data: Data?
        do {
            data = try PrivateFile.readBounded(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch {
            return true
        }
        guard let data else { return false }
        guard let archive = try? JSONDecoder().decode(RestoreArchive.self, from: data) else { return true }
        return archive.hasUnsupportedState
    }

    /// Restore turned off: the arrangement and the mid-restore marker both
    /// go — a marker left behind made the next launch with restore on skip
    /// an arrangement that never failed. A failed restore's set-aside copy
    /// stays, for recovery by hand.
    func clear() {
        _ = Self.lastWrittenStamps.withLock { $0.removeValue(forKey: fileURL.path) }
        try? FileManager.default.removeItem(at: fileURL)
        endRestore()
    }

    /// Keep the most recent failed arrangement for manual recovery. The
    /// marker is cleared only after moving the layout out of the restore path.
    func setAsideFailedRestore() throws {
        _ = Self.lastWrittenStamps.withLock { $0.removeValue(forKey: fileURL.path) }
        if rename(fileURL.path, failedRestoreURL.path) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        endRestore()
    }

    /// Keep a file this build could not read in full, then rewrite the live
    /// file with the windows it could restore so later saves are not frozen.
    /// Reads and decodes once, and guards the replace against concurrent writers.
    func preserveUnreadState() throws {
        let data: Data
        do {
            data = try PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch let error as POSIXError where error.code == .ENOENT {
            return
        }
        let decoded = try? JSONDecoder().decode(RestoreArchive.self, from: data)
        guard decoded == nil || decoded?.hasUnsupportedState == true else { return }
        let readable = forPersistence((decoded?.states ?? []).map { saved in
            var state = saved
            state.layout = saved.layout.validated()
            return state
        })
        let encoded = try JSONEncoder().encode(readable)
        guard encoded.count <= Self.maximumStateBytes else { return }
        try PrivateFile.createDirectory(at: directory)
        let lockURL = directory.appendingPathComponent(".state.lock")
        let lockFD = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { return }
        defer { close(lockFD) }
        _ = makeOwnerOnly(descriptor: lockFD)
        var locked: Int32
        repeat { locked = flock(lockFD, LOCK_EX | LOCK_NB) } while locked < 0 && errno == EINTR
        guard locked == 0 else { return }
        defer { flock(lockFD, LOCK_UN) }
        guard (try? PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)) == data else { return }
        try PrivateFile.write(data, to: unreadRestoreURL)
        try PrivateFile.replace(at: fileURL, with: encoded, shouldCommit: {
            (try? PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)) == data
        }) { makeOwnerOnly(descriptor: $0) }
        recordOwnWrite()
    }
}
