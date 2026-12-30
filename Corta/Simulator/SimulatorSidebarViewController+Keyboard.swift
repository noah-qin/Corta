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
import CortaIPC
import IOSurface
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

extension SimulatorSidebarViewController {
    func inputText(_ text: String) {
        guard let target = model.actionTarget else { return }
        Task { [weak self] in
            do {
                try await SimulatorAutomation.input(text, udid: target.udid) { [weak self] in
                    guard self?.model.actionTarget == target else { throw CancellationError() }
                }
            } catch {
                guard self?.model.actionTarget == target else { return }
                self?.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
        }
    }

    @objc private func captureWindowResigned(_ notification: Notification) {
        setKeyboardCapture(false)
    }

    private func endKeyboardSession() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let id = keyboardInput?.modifierDevice, !lastModifierFlags.isEmpty {
            SimulatorHIDBridge.shared.sendModifierChange(
                udid: id, previousFlags: lastModifierFlags, currentFlags: [])
        }
        lastModifierFlags = []
        keyboardDelivery?.cancel()
        keyboardDelivery = nil
        keyboardInput?.detach()
        keyboardInput = nil
        if let monitor = keyboardEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyboardEventMonitor = nil
        }
        if let monitor = mouseOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            mouseOutsideMonitor = nil
        }
    }

    func setKeyboardCapture(_ enabled: Bool) {
        endKeyboardSession()
        guard enabled, let target = model.actionTarget, let window = view.window,
            !WorkspaceKeys.isComposing(window.firstResponder), window.attachedSheet == nil else {
            if model.isCapturingKeyboard {
                model.isCapturingKeyboard = false
            }
            return
        }
        let editor = SimulatorKeyboardInput.make()
        editor.previousResponder = window.firstResponder
        view.addSubview(editor)
        guard window.makeFirstResponder(editor), window.firstResponder === editor else {
            editor.removeFromSuperview()
            model.isCapturingKeyboard = false
            return
        }
        keyboardInput = editor
        editor.onCommit = { [weak self] text in
            self?.deliverText(text, target: target)
        }
        model.isCapturingKeyboard = true
        editor.modifierDevice = target.isAndroid ? nil : target.udid
        NotificationCenter.default.addObserver(
            self, selector: #selector(captureWindowResigned), name: NSWindow.didResignKeyNotification, object: window)
        installKeyboardMonitor(target: target)
        mouseOutsideMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown]
        ) { [weak self] event in
            guard let self,
                self.model.isCapturingKeyboard,
                event.window === self.view.window
            else { return event }
            let location = self.view.convert(event.locationInWindow, from: nil)
            if !self.view.bounds.contains(location) {
                self.setKeyboardCapture(false)
            }
            return event
        }
        showToast(L10n.text("simulator.sidebar.captureKeyboardActive"))
    }

    /// Keep consecutive commits ordered, including a slow guest clipboard round trip.
    private func deliverText(_ text: String, target: SimulatorActionTarget) {
        guard model.actionTarget == target, let editor = keyboardInput else { return }
        enqueueKeystroke(target: target) { [weak self, weak editor] in
            guard let editor else { return }
            do {
                if target.isAndroid, text.utf8.count == 1, AndroidEmulatorManager.printableASCII(text) == text {
                    let key = AndroidEmulatorManager.capturedKey(keyCode: 0, characters: text, modifiers: [])
                    await self?.sendAndroidKey(key, target: target)
                } else {
                    try await SimulatorAutomation.input(text, udid: target.udid) { [weak self, weak editor] in
                        guard let editor, self?.keyboardInput === editor, self?.model.actionTarget == target else {
                            throw CancellationError()
                        }
                    }
                }
            } catch {
                guard self?.keyboardInput === editor, self?.model.actionTarget == target else { return }
                self?.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
        }
    }

    /// Keep one cancellable worker per capture. Cancelling only the last
    /// queued key would leave a previous paste or fallback running.
    func enqueueKeystroke(target: SimulatorActionTarget, action: @escaping @MainActor () async -> Void) {
        guard let editor = keyboardInput, model.actionTarget == target else { return }
        editor.keystrokes.append(action)
        guard keyboardDelivery == nil else { return }
        keyboardDelivery = Task { [weak self, weak editor] in
            guard let editor else { return }
            defer {
                if self?.keyboardInput === editor {
                    self?.keyboardDelivery = nil
                    if self?.model.actionTarget != target { self?.setKeyboardCapture(false) }
                }
            }
            while !editor.keystrokes.isEmpty, !Task.isCancelled, self?.keyboardInput === editor,
                self?.model.actionTarget == target {
                let next = editor.keystrokes.removeFirst()
                await next()
            }
        }
    }

    private func installKeyboardMonitor(target: SimulatorActionTarget) {
        let routing = SimulatorKeyboardRouting()
        keyboardEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged]
        ) { [weak self] event in
            guard let self,
                self.model.isCapturingKeyboard,
                !self.model.isLeavingNativeDisplay,
                let editor = self.keyboardInput,
                let window = self.view.window, event.window === window,
                routing.shouldCapture(event, responder: window.firstResponder,
                    panelOpen: window.attachedSheet != nil || self.model.isShowingInspector
                        || self.model.isShowingApps || self.model.isShowingTextInput
                        || self.model.isShowingDevicePicker)
            else {
                return event
            }
            guard self.model.actionTarget == target else {
                self.setKeyboardCapture(false)
                return nil
            }
            if event.type == .keyDown,
                event.modifierFlags.contains(.command),
                event.charactersIgnoringModifiers?.lowercased() == "q"
            {
                return event
            }
            if event.type == .keyDown, event.keyCode == 53, event.modifierFlags.contains(.control) {
                self.setKeyboardCapture(false)
                return nil
            }
            if window.firstResponder !== editor && !window.makeFirstResponder(editor) {
                self.setKeyboardCapture(false)
                return nil
            }
            if editor.interpret(event) { return nil }
            if self.model.isAndroid && !event.modifierFlags.isDisjoint(with: [.command, .option]) {
                guard event.type == .keyDown, event.modifierFlags.intersection([.control,
                    .command, .option, .shift]) == .command,
                    event.charactersIgnoringModifiers?.lowercased() == "v",
                    let text = NSPasteboard.general.string(forType: .string) else { return event }
                self.deliverText(text, target: target)
                return nil
            }
            self.enqueueKeystroke(target: target) { [weak self] in
                await self?.sendCapturedKey(event, target: target)
            }
            return nil
        }
    }

    private func sendAndroidKey(_ key: AndroidEmulatorManager.CapturedKey?, target: SimulatorActionTarget) async {
        guard let key, let editor = keyboardInput else { return }
        do {
            guard let serial = target.androidSerial else {
                throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
            }
            try await key.send(serial: serial) { [weak self, weak editor] in
                guard let editor, self?.keyboardInput === editor, self?.model.actionTarget == target else {
                    throw CancellationError()
                }
            }
        } catch {
            guard keyboardInput === editor, model.actionTarget == target else { return }
            model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
        }
    }

    private func sendCapturedKey(_ event: NSEvent, target: SimulatorActionTarget) async {
        if target.isAndroid {
            if event.type == .keyDown {
                let key = AndroidEmulatorManager.capturedKey(
                    keyCode: event.keyCode, characters: event.characters,
                    modifiers: event.modifierFlags, unmodified: event.charactersIgnoringModifiers)
                await sendAndroidKey(key, target: target)
            }
            return
        }
        // Keep text and editing keys on one keyboard connection. A legacy
        // client can compete with the DTU channel for the same device.
        if SimulatorDTUHIDClient.isRequired {
            guard let usage = SimulatorKeyboardInput.keyboardUsage(for: event) else { return }
            let editor = keyboardInput
            do {
                try await SimulatorHIDBridge.shared.performKey(
                    udid: target.udid, page: 7, usage: usage, modifiers: event.modifierFlags)
            } catch {
                guard keyboardInput === editor, model.actionTarget == target else { return }
                model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
            return
        }
        let report: @Sendable (String) -> Void = { [weak self] message in
            Task { @MainActor [weak self] in
                guard self?.model.actionTarget == target else { return }
                self?.model.hidError = message
            }
        }
        switch event.type {
        case .keyDown, .keyUp:
            SimulatorHIDBridge.shared.sendKeyEvent(udid: target.udid, event: event, onError: report)
        case .flagsChanged:
            SimulatorHIDBridge.shared.sendModifierChange(
                udid: target.udid, previousFlags: lastModifierFlags, currentFlags: event.modifierFlags, onError: report)
            lastModifierFlags = event.modifierFlags
        default: break
        }
    }
}

/// A candidate can disappear on key-down. Keep its repeats and release
/// with the local editor even after the marked text or panel disappears.
@MainActor
final class SimulatorKeyboardRouting {
    private var localKeys = Set<UInt16>()

    func shouldCapture(_ event: NSEvent, responder: NSResponder?, panelOpen: Bool) -> Bool {
        if event.type == .keyUp, localKeys.remove(event.keyCode) != nil { return false }
        if event.type == .keyDown {
            if event.isARepeat, localKeys.contains(event.keyCode) { return false }
            if !event.isARepeat { localKeys.remove(event.keyCode) }
        }
        if !panelOpen, responder is SimulatorKeyboardInput { return true }
        if panelOpen || responder is NSTextView || responder is NSTextField || WorkspaceKeys.isComposing(responder) {
            if event.type == .keyDown { localKeys.insert(event.keyCode) }
            return false
        }
        return true
    }
}
