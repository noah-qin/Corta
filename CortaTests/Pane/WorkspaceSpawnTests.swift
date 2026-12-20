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
import CortaTerminal
import Foundation
import Synchronization
import Testing

@testable import Corta

@MainActor
@Suite(.serialized)
struct WorkspaceSpawnTests {
    let size = TerminalSize(rows: 20, columns: 80)

    @Test(arguments: [EACCES, ENOENT, ENOTDIR, ETIMEDOUT])
    func unavailableDirectoryDoesNotTryAnyShell(code: Int32) {
        var attempts = [String]()
        #expect(throws: PTYError.spawnFailed(code: code)) {
            try PaneSpawn.start(
                size: size, directory: "/fixture", scrollbackLimit: 100,
                strictDirectory: true, probe: { _ in code },
                beforeSpawn: { attempts.append($0.directory) })
        }
        #expect(attempts.isEmpty)
    }

    @Test func slowProbeDoesNotDelayItsSibling() async throws {
        let release = DispatchSemaphore(value: 0)
        let entered = Mutex(false)
        defer { release.signal() }
        let size = size
        let slow = Task.detached {
            try PaneSpawn.start(
                size: size, directory: "/fixture", scrollbackLimit: 100,
                directoryCheckTimeout: .milliseconds(300), strictDirectory: true,
                probe: { _ in
                    entered.withLock { $0 = true }
                    _ = release.wait(timeout: .now() + 10)
                    return 0
                })
        }
        let deadline = SuspendingClock.now + .seconds(5)
        while !entered.withLock({ $0 }), SuspendingClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(entered.withLock { $0 })
        let result = await PaneSpawn.startRestored(
            size: size, directory: "/tmp", directoryChecked: false, configuration: Configuration(),
            preset: nil, strictDirectory: true)
        let started = try #require(result).get()
        defer { started.discard() }
        #expect(started.session.pty.confirmedWorkingDirectory("/tmp") == "/tmp")
        await #expect(throws: PTYError.spawnFailed(code: ETIMEDOUT)) { try await slow.value }
    }

    @Test func checkedDirectoryRemovedBeforeSpawnHasNoOtherRung() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFile.createDirectory(at: directory)
        #expect(PaneSpawn.directoryError(directory.path) == 0)
        try FileManager.default.removeItem(at: directory)
        var attempts = [String]()
        #expect(throws: PTYError.spawnFailed(code: ENOENT)) {
            try PaneSpawn.start(
                size: size, directory: directory.path, directoryChecked: true,
                scrollbackLimit: 100, configuredShell: "/bin/sh", strictDirectory: true,
                beforeSpawn: { attempts.append($0.directory) })
        }
        #expect(Set(attempts) == [directory.path])
        #expect(throws: PTYError.spawnFailed(code: EINVAL)) {
            try PaneSpawn.start(size: size, directory: nil, scrollbackLimit: 100, strictDirectory: true)
        }
        #expect(throws: PTYError.spawnFailed(code: EINVAL)) {
            try PaneSpawn.start(
                size: size, directory: "/tmp", scrollbackLimit: 100,
                preset: Preset(name: "never"), strictDirectory: true)
        }
    }

    @Test func directoryErrorReportsMissingFileAndPermission() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(PaneSpawn.directoryError(missing.path) == ENOENT)
        let file = missing.appendingPathExtension("file")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(PaneSpawn.directoryError(file.path) == ENOTDIR)
        let locked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFile.createDirectory(at: locked)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: locked)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        // Root can still search a mode-000 directory; the refusal is for the
        // owner the app normally runs as.
        guard getuid() != 0 else { return }
        #expect(PaneSpawn.directoryError(locked.path) == EACCES)
        var attempts = [String]()
        #expect(throws: PTYError.spawnFailed(code: EACCES)) {
            try PaneSpawn.start(
                size: size, directory: locked.path, scrollbackLimit: 100, strictDirectory: true,
                beforeSpawn: { attempts.append($0.directory) })
        }
        #expect(attempts.isEmpty)
    }

    @Test func binaryFallbackUsesTheSameDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFile.createDirectory(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        var attempts = [String]()
        let started = try PaneSpawn.start(
            size: size, directory: directory.path, scrollbackLimit: 100,
            configuredShell: "/no/such/shell", strictDirectory: true,
            beforeSpawn: { attempts.append($0.directory) })
        defer { started.discard() }
        #expect(started.executable == "/bin/zsh")
        #expect(started.arguments == ["-l"])
        #expect(attempts == [directory.path, directory.path])
        #expect(started.session.pty.confirmedWorkingDirectory(directory.path) == directory.path)
    }

    @Test(arguments: [true, false])
    func workspaceSlotsDoNotInheritDirectoryOrPreset(localFirst: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFile.createDirectory(at: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = WorkspaceLayout.pane(.init(isFocused: true, start: .localDirectory(folder.path)))
        let cards = WorkspaceLayout.split(
            vertical: false, position: 0.5,
            first: .pane(.init(isFocused: false, start: .manualRemote(fallbackDirectory: folder.path))),
            second: .pane(.init(isFocused: false, start: .manualPreset(fallbackDirectory: nil))))
        let template = WorkspaceLayout.split(
            vertical: true, position: 0.5, first: localFirst ? local : cards, second: localFirst ? cards : local)
        var sentinel = Preset(name: "never")
        sentinel.shell = "/usr/bin/false"
        let state = WindowState(
            frame: .init(NSRect(x: 0, y: 0, width: 980, height: 680)), layout: template.manualLayout)
        let controller = TerminalWindowController(setup: .init(
            restore: state, directoriesChecked: true, deferRestoredShellSpawn: true,
            preset: sentinel, workingDirectory: "/"))
        defer {
            for tab in controller.tabs { tab.split.teardown() }
            controller.window?.close()
        }
        controller.showWindow(nil)
        let split = try #require(controller.selectedTab?.split)
        split.applyPendingRestore()
        #expect(split.panes.count == 3)
        let saved = try #require(controller.restorableStates.first)
        #expect(saved.layout.firstWorkspaceSlot?.id == state.layout.firstWorkspaceSlot?.id)
        #expect(saved.layout.firstWorkspaceSlot?.startsLocalShell == false)
        for pane in split.panes {
            #expect(pane.preset == nil)
            #expect(pane.inheritedWorkingDirectory != "/")
            #expect(pane.workspacePaneID != nil)
            if let start = pane.pendingWorkspaceStart {
                #expect(pane.session == nil && pane.launchedCommand == nil)
                #expect(pane.inheritedWorkingDirectory == nil)
                if start.kind != .local { #expect(!pane.startsWorkspaceShell) }
            }
        }
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement),
          arguments: [true, false])
    func isolatedRootAndSplitChild(localFirst: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFile.createDirectory(at: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = WorkspaceLayout.pane(.init(isFocused: true, start: .localDirectory(folder.path)))
        let cards = WorkspaceLayout.split(
            vertical: false, position: 0.5,
            first: .pane(.init(isFocused: false, start: .manualRemote(fallbackDirectory: folder.path))),
            second: .pane(.init(isFocused: false, start: .manualPreset(fallbackDirectory: nil))))
        let template = WorkspaceLayout.split(
            vertical: true, position: 0.5, first: localFirst ? local : cards, second: localFirst ? cards : local)
        var sentinel = Preset(name: "never")
        sentinel.shell = "/usr/bin/false"
        let state = WindowState(
            frame: .init(NSRect(x: 0, y: 0, width: 980, height: 680)), layout: template.manualLayout)
        let controller = TerminalWindowController(setup: .init(
            restore: state, directoriesChecked: true, deferRestoredShellSpawn: true,
            preset: sentinel, workingDirectory: "/"))
        defer {
            for tab in controller.tabs { tab.split.teardown() }
            controller.window?.close()
        }
        controller.showWindow(nil)
        let split = try #require(controller.selectedTab?.split)
        split.applyPendingRestore()
        let pane = try #require(split.focusedPane)
        let deadline = SuspendingClock.now + .seconds(10)
        while pane.session == nil, SuspendingClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(split.panes.count == 3)
        #expect(pane.session?.pty.confirmedWorkingDirectory(folder.path) == folder.path)
        #expect(pane.launchedCommand?.arguments == ["-l"])
        #expect(pane.preset == nil)
        #expect(pane.pendingWorkspaceStart == nil)
        for card in split.panes where card !== pane {
            #expect(card.session == nil && card.launchedCommand == nil)
            #expect(card.pendingWorkspaceStart != nil)
            #expect(card.inheritedWorkingDirectory == nil && card.preset == nil)
        }
    }
}
