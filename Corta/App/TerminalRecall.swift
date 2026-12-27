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

/// The shortcut always returns to an existing ordinary terminal. No
/// floating panel, startup shell, saved activation history or new window.
@MainActor
final class TerminalRecall: NSObject {
    static let shared = TerminalRecall()
    private lazy var hotKey = RecallHotKey { [weak self] in self?.toggle() }
    private weak var recent: NSWindow?
    private weak var recalled: NSWindow?
    private var previous: NSRunningApplication?
    private var observing = false
    var registered: Shortcut? { hotKey.shortcut }

    func start() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sync), name: ConfigurationStore.didChange, object: nil)
        center.addObserver(self, selector: #selector(noteKeyWindow(_:)), name: NSWindow.didBecomeKeyNotification,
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
        guard requested != registered else { return }
        clearReturn()
        hotKey.register(requested)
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
        guard let app = NSApp.delegate as? AppDelegate, !app.isTerminating, !app.isAskingToTerminate,
            NSApp.modalWindow == nil else { return }
        let candidates = app.terminalWindowControllers.compactMap(\.window).filter { Self.isEligible($0) }
        if let previous, !previous.isTerminated,
            Self.canReturn(active: NSApp.isActive, key: NSApp.keyWindow, recalled: recalled, candidates: candidates)
        {
            clearReturn()
            NSApp.yieldActivation(to: previous)
            _ = previous.activate(from: .current, options: [])
            return
        }
        guard let target = Self.choose(recent: recent, frontToBack: NSApp.orderedWindows, candidates: candidates)
        else { return }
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
