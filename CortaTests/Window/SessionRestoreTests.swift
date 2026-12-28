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
import Foundation
import Testing

@testable import Corta

/// Restoring must never hand a directory to a local spawn unless it
/// names a local directory: state saved before OSC 7 reports were
/// host-filtered can still carry a remote machine's path, and a directory on
/// a volume that has gone away is just as unusable.
struct SessionRestoreTests {
    @Test("SSH restore is opt-in on both write and read", arguments: [false, true], [false, true])
    func sshDestinationPrivacy(saveSSH: Bool, loadSSH: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = SessionRestore(directory: root, storesSSHDestinations: saveSSH)
        let reader = SessionRestore(directory: root, storesSSHDestinations: loadSSH)
        let key = "fixture-user@fixture-host:25022 -i /fixture/key-file"
        let slot = WorkspaceSlot(id: UUID())
        let layout = PaneLayout.split(
            vertical: false, position: 0.3,
            first: .pane(directory: nil, presetName: "fixture-user@fixture-host:25022", remote: .target(key)),
            second: .pane(directory: nil, presetName: "old-alias", isFocused: true, remote: .launcher, workspace: slot))
        let frame = WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 560))
        writer.save([WindowState(frame: frame, layout: layout)])
        let raw = try String(contentsOf: writer.fileURL, encoding: .utf8)
        #expect(!raw.contains("presetName"))
        #expect(!raw.contains("old-alias"))
        for part in ["fixture-user", "fixture-host", ":25022", "key-file"] {
            #expect(raw.contains(part) == saveSSH)
        }
        let remote: PaneRemoteRestore = saveSSH && loadSSH ? .target(key) : .launcher
        let restored = try #require(reader.loadUnchecked().first)
        #expect(restored.layout == .split(
            vertical: false, position: 0.3,
            first: .pane(directory: nil, remote: remote),
            second: .pane(directory: nil, isFocused: true, remote: .launcher, workspace: slot)))

        // Turning window restoration off clears the file under either SSH policy.
        reader.clear()
        #expect(!FileManager.default.fileExists(atPath: writer.fileURL.path))
    }

    @Test("failed restore preserves the layout separately before clearing its marker")
    func failedRestoreIsArchived() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionRestore(directory: root)
        let saved = Data("original arrangement".utf8)
        try PrivateFile.write(saved, to: store.fileURL)
        store.beginRestore()
        #expect(store.decideRestore() == .skipAfterFailure)
        try store.setAsideFailedRestore()
        #expect(try PrivateFile.read(store.failedRestoreURL) == saved)
        #expect(!store.previousRestoreFailed)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("turning restore off removes a leftover mid-restore marker")
    func clearRemovesTheMarker() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionRestore(directory: root)
        store.beginRestore()
        store.clear()
        #expect(!store.previousRestoreFailed)
    }

    @Test("a state file that is a link is not followed, and is not written over")
    func newerStateCheckDoesNotFollowLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionRestore(directory: root)
        try PrivateFile.createDirectory(at: root)
        let target = root.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: store.fileURL, withDestinationURL: target)
        #expect(store.holdsNewerState())
    }

    @Test("a launch that could not read the arrangement resumes saving only once its state is known")
    @MainActor func layoutPersistenceResumesOnceKnown() {
        #expect(AppDelegate.layoutPersistenceResumption(after: nil) == .retry)
        #expect(AppDelegate.layoutPersistenceResumption(after: .nothingToRestore) == .resume)
        #expect(AppDelegate.layoutPersistenceResumption(after: .restore([])) == .setAsideThenResume)
        #expect(AppDelegate.layoutPersistenceResumption(after: .skipAfterFailure) == .setAsideThenResume)
    }

    @Test("a pane directory that exists locally is kept")
    func existingDirectoryIsKept() {
        let layout = PaneLayout.pane(directory: "/tmp")
        #expect(layout.droppingMissingDirectories() == layout)
        #expect(layout.droppingMissingDirectories().firstDirectory == "/tmp")
    }

    @Test("a pane directory that does not exist locally is dropped")
    func missingDirectoryIsDropped() {
        // What a remote host's OSC 7 report looks like by load time — the
        // host is gone, only the path remains.
        let layout = PaneLayout.pane(directory: "/remote/hosts/are/not/here")
        #expect(layout.droppingMissingDirectories() == .pane(directory: nil))
        #expect(layout.droppingMissingDirectories().firstDirectory == nil)
    }

    @Test("a nil directory stays nil")
    func nilDirectoryStaysNil() {
        let layout = PaneLayout.pane(directory: nil)
        #expect(layout.droppingMissingDirectories() == layout)
    }

    // MARK: - Preset identity and focus

    @Test("presetName and isFocused round-trip through validation and directory-dropping")
    func presetAndFocusSurviveRepair() {
        let layout = PaneLayout.pane(
            directory: "/tmp", presetName: "work", isFocused: true)
        let repaired = layout.validated().droppingMissingDirectories()
        #expect(repaired.firstPresetName == "work")
        guard case .pane(_, let presetName, let isFocused, _, _) = repaired else {
            Issue.record("expected a pane")
            return
        }
        #expect(presetName == "work")
        #expect(isFocused)
    }

    @Test("directory repair keeps a pending workspace choice and its pane id")
    func droppingDirectoryPreservesPendingWorkspace() {
        let slot = WorkspaceSlot(id: UUID(), pending: .manualRemote(fallbackDirectory: "/tmp"))
        let layout = PaneLayout.pane(directory: "/no/such/directory", workspace: slot)
        let repaired = layout.validated().droppingMissingDirectories().omittingSSHDestinations()
        #expect(repaired.firstDirectory == nil)
        #expect(repaired.firstWorkspaceSlot == slot)
    }

    @Test("a dropped directory keeps its preset name and focus flag")
    func droppingDirectoryPreservesPresetAndFocus() {
        let layout = PaneLayout.pane(
            directory: "/no/such/directory", presetName: "work", isFocused: true)
        guard case .pane(let directory, let presetName, let isFocused, _, _) =
            layout.droppingMissingDirectories()
        else {
            Issue.record("expected a pane")
            return
        }
        #expect(directory == nil)
        #expect(presetName == "work")
        #expect(isFocused)
    }

    @Test("repair keeps an unresolved workspace slot instead of turning it into a shell")
    func repairPreservesWorkspaceSlot() {
        let slot = WorkspaceSlot(
            id: UUID(), pending: .manualRemote(fallbackDirectory: "/tmp"), startsLocalShell: false)
        var layout = PaneLayout.pane(directory: "/tmp", workspace: slot)
        for _ in 0..<40 {
            layout = .split(
                vertical: true, position: 0.5, first: layout, second: .pane(directory: nil))
        }
        #expect(layout.validated().firstWorkspaceSlot?.pending == slot.pending)
        #expect(layout.validated().firstWorkspaceSlot?.id == slot.id)
    }

    @Test("old JSON with no presetName or isFocused decodes with honest defaults")
    func oldPaneJSONDecodesWithDefaults() throws {
        let json = Data(#"{"pane": {"directory": "/tmp"}}"#.utf8)
        let layout = try JSONDecoder().decode(PaneLayout.self, from: json)
        #expect(layout == .pane(directory: "/tmp", presetName: nil, isFocused: false))
    }

    @Test("filtering recurses through splits and keeps their shape")
    func splitsAreFiltered() {
        let layout = PaneLayout.split(
            vertical: true, position: 0.25,
            first: .pane(directory: "/tmp"),
            second: .split(
                vertical: false, position: 0.75,
                first: .pane(directory: "/no/such/directory"),
                second: .pane(directory: nil)))
        #expect(
            layout.droppingMissingDirectories()
                == .split(
                    vertical: true, position: 0.25,
                    first: .pane(directory: "/tmp"),
                    second: .split(
                        vertical: false, position: 0.75,
                        first: .pane(directory: nil),
                        second: .pane(directory: nil))))
    }
}

/// A restore reads a file the user can edit and a crash can truncate,
/// so the geometry and the tree shape it names are validated rather than
/// trusted, and a restore that dies is not tried a second time.
@MainActor
struct RestoreValidationTests {
    // MARK: - Geometry

    @Test("a saved frame that could not have come from a window is replaced")
    func unusableFramesAreReplaced() {
        #expect(WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 560)).isUsable)
        #expect(!WindowState.Frame(NSRect(x: 0, y: 0, width: 0, height: 0)).isUsable)
        // Set on the field, not through the rect: `CGRect.width` reports the
        // standardized (absolute) width, so a negative one never survives
        // the initialiser — but it can be typed straight into the JSON.
        var negative = WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 560))
        negative.width = -900
        #expect(!negative.isUsable)
        // 40 points high is a titlebar, not a terminal.
        #expect(!WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 40)).isUsable)
    }

    /// `NaN` is the case that matters: `min`/`max` propagate it silently, so
    /// a non-finite frame would survive the on-screen clamp untouched and
    /// reach `NSWindow.setFrame`.
    @Test("a non-finite frame does not survive the on-screen clamp")
    func nonFiniteFramesAreReplaced() {
        var frame = WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 560))
        frame.width = .nan
        #expect(!frame.isUsable)
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let result = frame.onScreen([])
        #expect(result.width.isFinite)
        #expect(result.height.isFinite)
        #expect(result.width >= WindowState.Frame.minimumSize.width)
        _ = screen
    }

    // MARK: - Tree shape

    @Test("a divider fraction outside the usable range is clamped")
    func dividerFractionsAreClamped() {
        let flush = PaneLayout.split(
            vertical: true, position: 0, first: .pane(directory: nil),
            second: .pane(directory: nil))
        guard case .split(_, let position, _, _) = flush.validated() else {
            Issue.record("expected a split")
            return
        }
        #expect(position == PaneLayout.dividerRange.lowerBound)

        let past = PaneLayout.split(
            vertical: false, position: 4, first: .pane(directory: nil),
            second: .pane(directory: nil))
        guard case .split(_, let clamped, _, _) = past.validated() else {
            Issue.record("expected a split")
            return
        }
        #expect(clamped == PaneLayout.dividerRange.upperBound)
    }

    @Test("a non-finite divider fraction becomes a centred split")
    func nonFiniteDividerIsCentred() {
        let layout = PaneLayout.split(
            vertical: true, position: .nan, first: .pane(directory: nil),
            second: .pane(directory: nil))
        guard case .split(_, let position, _, _) = layout.validated() else {
            Issue.record("expected a split")
            return
        }
        #expect(position == 0.5)
    }

    /// The cap is not about how many panes a person wants; it is about a
    /// truncated or hostile state file recursing every walk over the tree
    /// until the stack runs out.
    @Test("nesting past the depth cap collapses to a pane")
    func deepNestingCollapses() {
        var layout = PaneLayout.pane(directory: "/tmp")
        for _ in 0..<40 {
            layout = .split(
                vertical: true, position: 0.5, first: layout, second: .pane(directory: nil))
        }
        func depth(_ layout: PaneLayout) -> Int {
            switch layout {
            case .pane: return 0
            case .split(_, _, let first, let second): return 1 + max(depth(first), depth(second))
            }
        }
        #expect(depth(layout) == 40)
        #expect(depth(layout.validated()) == PaneLayout.maximumDepth)
    }

    @Test("a valid tree is returned unchanged")
    func validTreesAreUntouched() {
        let layout = PaneLayout.split(
            vertical: true, position: 0.5,
            first: .pane(directory: "/tmp"), second: .pane(directory: nil))
        #expect(layout.validated() == layout)
    }

    // MARK: - The crash marker

    /// A crash *during* a restore must not replay the layout that caused it;
    /// a crash at any other time must still find the arrangement waiting.
    /// One marker file separates the two — deleting the state file at launch
    /// would get the first property at the cost of the second.
    @Test("a restore that never finished is not tried again")
    func anInterruptedRestoreIsNotRetried() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-restore-\(UUID().uuidString)")
        let store = SessionRestore(directory: directory)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        #expect(!store.previousRestoreFailed)
        store.beginRestore()
        #expect(store.previousRestoreFailed)
        // A completed restore clears it, so the next launch restores again.
        store.endRestore()
        #expect(!store.previousRestoreFailed)
    }

    /// The arrangement survives a write and a read, so a crash after launch
    /// has something to come back to.
    @Test("the saved arrangement round-trips through the state file")
    func savedStateRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-restore-\(UUID().uuidString)")
        let store = SessionRestore(directory: directory)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let state = WindowState(
            frame: WindowState.Frame(NSRect(x: 100, y: 120, width: 900, height: 560)),
            layout: .split(
                vertical: true, position: 0.4,
                first: .pane(directory: "/tmp"), second: .pane(directory: nil)))
        store.save([state])
        #expect(store.load() == [state])
        store.clear()
        #expect(store.load().isEmpty)
    }

    // MARK: - Versioning

    @Test("a freshly constructed state carries the current version")
    func newStateCarriesCurrentVersion() {
        let state = WindowState(
            frame: WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 560)),
            layout: .pane(directory: nil))
        #expect(state.version == WindowState.currentVersion)
    }

    @Test("state saved with no version field reads as version 0")
    func missingVersionFieldReadsAsZero() throws {
        let json = Data(
            #"""
            {"frame": {"x": 0, "y": 0, "width": 900, "height": 560},
             "layout": {"pane": {"directory": null}}}
            """#.utf8)
        let state = try JSONDecoder().decode(WindowState.self, from: json)
        #expect(state.version == 0)
    }

    @Test("a window saved by a future, unrecognized version is skipped on load")
    func futureVersionIsSkippedNotCrashed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-restore-\(UUID().uuidString)")
        let store = SessionRestore(directory: directory)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = Data(
            #"""
            [{"version": 999, "frame": {"x": 0, "y": 0, "width": 900, "height": 560},
              "layout": {"pane": {"directory": null}}, "isSelectedTab": true}]
            """#.utf8)
        try json.write(to: store.fileURL)
        #expect(store.load().isEmpty)
    }

    // MARK: - Tab group

    @Test("tab group fields round-trip through the state file")
    func tabGroupFieldsRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-restore-\(UUID().uuidString)")
        let store = SessionRestore(directory: directory)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let state = WindowState(
            frame: WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 560)),
            layout: .pane(directory: nil), tabGroupID: "group-1", tabIndex: 1,
            isSelectedTab: false)
        store.save([state])
        let loaded = try #require(store.load().first)
        #expect(loaded.tabGroupID == "group-1")
        #expect(loaded.tabIndex == 1)
        #expect(!loaded.isSelectedTab)
    }

    @Test("state saved before tab grouping existed defaults to selected, ungrouped")
    func missingTabFieldsDefaultToSelectedUngrouped() throws {
        let json = Data(
            #"""
            {"frame": {"x": 0, "y": 0, "width": 900, "height": 560},
             "layout": {"pane": {"directory": null}}}
            """#.utf8)
        let state = try JSONDecoder().decode(WindowState.self, from: json)
        #expect(state.tabGroupID == nil)
        #expect(state.tabIndex == nil)
        #expect(state.isSelectedTab)
    }
}

/// The crash path, staged.
///
/// A test cannot kill the app mid-restore, but it does not need to: what a
/// crash leaves behind is a marker file next to the state, and that is the
/// input the next launch reads. Both halves are exercised here against a real
/// state directory — the launch after a crash *during* a restore, and the
/// launch after a crash at any other time, which must still find its windows.
@MainActor
@Suite(.serialized)
struct RestoreCrashRecoveryTests {
    private func withTemporaryStateDirectory(_ body: (SessionRestore) throws -> Void) rethrows {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-crash-\(UUID().uuidString)")
        let store = SessionRestore(directory: directory)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        try body(store)
    }

    private var state: WindowState {
        WindowState(
            frame: WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 560)),
            layout: .pane(directory: nil))
    }

    /// Windows a newer Corta saved are skipped on load; an older build's
    /// save must not then replace them with only its own.
    @Test func aNewerFormatsStateIsNotOverwritten() throws {
        try withTemporaryStateDirectory { store in
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            let newer = Data(
                #"[{"version": 99, "frame": {"x":0,"y":0,"width":900,"height":560}, "layout": {"pane": {}}}]"#.utf8)
            try newer.write(to: store.fileURL)
            #expect(store.load().isEmpty)
            #expect(store.holdsNewerState())
            store.save([state])
            #expect(try Data(contentsOf: store.fileURL) == newer)
        }
    }

    /// **A crash during a restore.** The marker is still there, so the layout
    /// that was being applied is the suspect and is not applied again.
    @Test func aLaunchAfterACrashDuringRestoreStartsFresh() throws {
        withTemporaryStateDirectory { store in
            store.save([state])
            store.beginRestore()  // and then the process dies here
            #expect(store.decideRestore() == .skipAfterFailure)
        }
    }

    /// **A crash at any other time.** No marker, and the debounced write left
    /// the arrangement on disk — which is the case the whole feature exists
    /// for and the one the old delete-at-launch made impossible.
    @Test func aLaunchAfterACrashElsewhereRestores() throws {
        withTemporaryStateDirectory { store in
            store.save([state])
            store.beginRestore()
            store.endRestore()  // the restore finished; later, a crash
            #expect(store.decideRestore() == .restore([state]))
        }
    }

    /// A clean first run.
    @Test func nothingSavedMeansNothingToRestore() throws {
        withTemporaryStateDirectory { store in
            #expect(store.decideRestore() == .nothingToRestore)
        }
    }

    /// The skip is once, not forever: the next launch after it restores
    /// normally, because the marker was cleared on the way past.
    @Test func theSkipHappensOnce() throws {
        withTemporaryStateDirectory { store in
            store.save([state])
            store.beginRestore()
            #expect(store.decideRestore() == .skipAfterFailure)
            // What the app does on that branch.
            store.clear()
            store.endRestore()
            #expect(store.decideRestore() == .nothingToRestore)

            store.save([state])
            #expect(store.decideRestore() == .restore([state]))
        }
    }
}
