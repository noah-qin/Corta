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
import Observation

/// The shortcut always returns to an existing ordinary terminal. No
/// floating panel, startup shell, saved activation history or new window.
@MainActor
final class TerminalRecall: NSObject {
    struct WindowSnapshot: Equatable, Sendable {
        let id: Int
        let isPrivate: Bool
        let busyForMerge: Bool
    }

    enum Availability: Equatable, Sendable {
        case unconfigured
        case invalidShortcut
        case registrationFailed
        case noRecallableWindow
        case temporarilyUnavailable
        case ready
    }

    enum RecallDecision<ID: Equatable>: Equatable {
        case returnToPrevious
        case recall(ID)
        case unavailable(Availability)
    }

    @MainActor @Observable
    final class State {
        var availability: Availability = .unconfigured
    }

    static let shared = TerminalRecall()
    let state = State()
    private lazy var hotKey = RecallHotKey { [weak self] in self?.toggle() }
    private weak var recent: NSWindow?
    private weak var recalled: NSWindow?
    private var previous: NSRunningApplication?
    private var observing = false
    var registered: Shortcut? { hotKey.shortcut }
    var availability: Availability { state.availability }

    func start() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sync), name: ConfigurationStore.didChange, object: nil)
        center.addObserver(self, selector: #selector(noteKeyWindow(_:)), name: NSWindow.didBecomeKeyNotification,
                           object: nil)
        center.addObserver(self, selector: #selector(noteWindowStateChanged), name: NSWindow.willCloseNotification,
                           object: nil)
        center.addObserver(self, selector: #selector(noteWindowStateChanged), name: WorkspaceCoordinator.didChange,
                           object: nil)
        center.addObserver(self, selector: #selector(clearReturn), name: NSApplication.didResignActiveNotification,
                           object: nil)
        sync()
    }

    /// Recording the same key after an OS conflict clears does not change the
    /// configuration, so there may be no change notification to retry it.
    @objc func sync() {
        guard observing else { return }
        let configuration = ConfigurationStore.shared.configuration
        var requested = configuration.recallHotKey
        if let key = requested, Self.conflicts(key, in: configuration) || AppDelegate.hasFixedMenuShortcut(key) {
            requested = nil
        }
        if requested != registered {
            clearReturn()
            hotKey.register(requested)
        }
        refreshAvailability()
    }

    @objc private func noteWindowStateChanged() {
        Task { @MainActor [weak self] in self?.refreshAvailability() }
    }

    func refreshAvailability() {
        let configuration = ConfigurationStore.shared.configuration
        let configured = configuration.recallHotKey
        let conflicts = configured.map {
            Self.conflicts($0, in: configuration) || AppDelegate.hasFixedMenuShortcut($0)
        } ?? false
        let registrable = configured.map { RecallHotKey.isRegistrable($0) } ?? true
        let app = NSApp.delegate as? AppDelegate
        let snapshots = (app?.terminalWindowControllers ?? []).enumerated().map { index, controller in
            WindowSnapshot(id: index, isPrivate: controller.isPrivate, busyForMerge: controller.busyForMerge)
        }
        state.availability = Self.evaluateAvailability(
            .init(
                configured: configured, registered: registered,
                conflicts: conflicts, registrable: registrable,
                windows: snapshots,
                isTerminating: app?.isTerminating == true,
                isAskingToTerminate: app?.isAskingToTerminate == true,
                hasModalWindow: NSApp.modalWindow != nil))
    }

    struct AvailabilityInput: Equatable, Sendable {
        let configured: Shortcut?
        let registered: Shortcut?
        let conflicts: Bool
        let registrable: Bool
        let windows: [WindowSnapshot]
        let isTerminating: Bool
        let isAskingToTerminate: Bool
        let hasModalWindow: Bool
    }

    /// Private windows are filtered out before every check so "only private
    /// windows" and "no windows" produce the exact same state and feedback.
    nonisolated static func evaluateAvailability(_ input: AvailabilityInput) -> Availability {
        guard let configured = input.configured else { return .unconfigured }
        guard input.registrable && !input.conflicts else { return .invalidShortcut }
        guard input.registered == configured else { return .registrationFailed }
        let ordinary = input.windows.filter { !$0.isPrivate }
        guard !ordinary.isEmpty else { return .noRecallableWindow }
        let eligible = ordinary.filter { !$0.busyForMerge }
        guard !input.isTerminating, !input.isAskingToTerminate, !input.hasModalWindow, !eligible.isEmpty else {
            return .temporarilyUnavailable
        }
        return .ready
    }

    struct RecallCandidate<ID: Equatable>: Equatable {
        let id: ID
        let isPrivate: Bool
        let busyForMerge: Bool
    }

    struct DecisionInput<ID: Equatable> {
        let active: Bool
        let key: ID?
        let recalled: ID?
        let hasPrevious: Bool
        let recent: ID?
        let frontToBack: [ID]
        let windows: [RecallCandidate<ID>]
        let isTerminating: Bool
        let isAskingToTerminate: Bool
        let hasModalWindow: Bool
    }

    /// Pure recall routing decision. Never selects a private window as fallback.
    nonisolated static func decide<ID: Equatable>(_ input: DecisionInput<ID>) -> RecallDecision<ID> {
        let ordinary = input.windows.filter { !$0.isPrivate }
        guard !ordinary.isEmpty else { return .unavailable(.noRecallableWindow) }
        let candidates = ordinary.filter { !$0.busyForMerge }.map(\.id)
        guard !input.isTerminating, !input.isAskingToTerminate, !input.hasModalWindow, !candidates.isEmpty else {
            return .unavailable(.temporarilyUnavailable)
        }
        if input.hasPrevious,
           canReturn(active: input.active, key: input.key, recalled: input.recalled, candidates: candidates)
        {
            return .returnToPrevious
        }
        guard let target = choose(recent: input.recent, frontToBack: input.frontToBack, candidates: candidates) else {
            return .unavailable(.noRecallableWindow)
        }
        return .recall(target)
    }

    static func conflicts(_ shortcut: Shortcut, in configuration: Configuration) -> Bool {
        // Tab cycling is a view key equivalent and has no menu item.
        if shortcut.key == "\t",
            shortcut.modifiers == .control || shortcut.modifiers == [.control, .shift] { return true }
        return TerminalCommand.allCases.contains { configuration.keybindings[$0] == shortcut }
            || configuration.keybindings.sequences.values.contains { $0.prefix == shortcut || $0.suffix == shortcut }
    }

    @objc private func noteKeyWindow(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window !== recalled { clearReturn() }
        if Self.isEligible(window) { recent = window }
        refreshAvailability()
    }

    @objc private func clearReturn() {
        previous = nil
        recalled = nil
    }

    private static func isEligible(_ window: NSWindow) -> Bool {
        guard let controller = window.windowController as? TerminalWindowController else { return false }
        return !controller.isPrivate && !controller.busyForMerge
    }

    private func toggle() {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let windows: [RecallCandidate<NSWindow>] =
            app.terminalWindowControllers.compactMap { controller in
                guard let window = controller.window else { return nil }
                return RecallCandidate(
                    id: window, isPrivate: controller.isPrivate, busyForMerge: controller.busyForMerge)
            }
        let decision = Self.decide(
            .init(
                active: NSApp.isActive, key: NSApp.keyWindow, recalled: recalled,
                hasPrevious: previous.map { !$0.isTerminated } ?? false,
                recent: recent, frontToBack: NSApp.orderedWindows,
                windows: windows,
                isTerminating: app.isTerminating,
                isAskingToTerminate: app.isAskingToTerminate,
                hasModalWindow: NSApp.modalWindow != nil))
        refreshAvailability()
        switch decision {
        case .returnToPrevious:
            guard let previous else { return }
            clearReturn()
            NSApp.yieldActivation(to: previous)
            _ = previous.activate(from: .current, options: [])
        case .recall(let target):
            clearReturn()
            let front = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
            if target.isMiniaturized { target.deminiaturize(nil) }
            NSApp.activate()
            target.makeKeyAndOrderFront(nil)
            if let front, front != .current, front.activationPolicy == .regular {
                previous = front
                recalled = target
            }
            if let split = target.terminalSplit, let pane = split.focusedPane {
                split.takeFocus(pane)
            }
        case .unavailable:
            break
        }
    }

    static func canReturn<T: Equatable>(active: Bool, key: T?, recalled: T?, candidates: [T]) -> Bool {
        guard active, let recalled else { return false }
        return key == recalled && candidates.contains(recalled)
    }

    /// Native ordering omits minimized windows. Never resurrect a window
    /// that has gone away, even if AppKit still retains it.
    static func choose<T: Equatable>(recent: T?, frontToBack: [T], candidates: [T]) -> T? {
        if let recent, candidates.contains(recent) { return recent }
        return frontToBack.first(where: candidates.contains) ?? candidates.last
    }
}
