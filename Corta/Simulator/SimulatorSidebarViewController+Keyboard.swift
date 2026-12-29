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

    func setKeyboardCapture(_ enabled: Bool) {
        if let monitor = keyboardEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyboardEventMonitor = nil
        }
        if let monitor = mouseOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            mouseOutsideMonitor = nil
        }
        guard enabled, model.isActiveBooted else {
            if model.isCapturingKeyboard {
                model.isCapturingKeyboard = false
            }
            return
        }
        model.isCapturingKeyboard = true
        lastModifierFlags = NSEvent.modifierFlags
        installKeyboardMonitor()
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

    private func installKeyboardMonitor() {
        let routing = SimulatorKeyboardRouting()
        keyboardEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged]
        ) { [weak self] event in
            guard let self,
                self.model.isCapturingKeyboard,
                self.model.isActiveBooted,
                !self.model.isLeavingNativeDisplay,
                let udid = self.model.device?.udid,
                let window = self.view.window, event.window === window,
                routing.shouldCapture(event, responder: window.firstResponder,
                    panelOpen: window.attachedSheet != nil || self.model.isShowingInspector
                        || self.model.isShowingApps || self.model.isShowingTextInput
                        || self.model.isShowingDevicePicker)
            else {
                return event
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
            if self.model.isAndroid {
                if event.type == .keyDown, event.modifierFlags.intersection([.control,
                   .command, .option, .shift]) == .command,
                    event.charactersIgnoringModifiers?.lowercased() == "v",
                    let text = NSPasteboard.general.string(forType: .string) {
                    self.model.onText?(text)
                    return nil
                }
                if !event.modifierFlags.isDisjoint(with: [.command, .option]) {
                    return event
                }
            }
            return self.sendCapturedKey(event, udid: udid)
        }
    }

    private func sendCapturedKey(_ event: NSEvent, udid: String) -> NSEvent? {
        switch event.type {
        case .keyDown:
            if AndroidEmulatorManager.isAndroidUDID(udid) {
                AndroidEmulatorManager.sendMacKeyEvent(
                    udid: udid,
                    keyCode: event.keyCode,
                    characters: event.characters,
                    modifiers: event.modifierFlags,
                    unmodified: event.charactersIgnoringModifiers)
                return nil
            }
            SimulatorHIDBridge.shared.sendKeyEvent(udid: udid, event: event) { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.model.hidError = message
                }
            }
            return nil
        case .keyUp:
            if AndroidEmulatorManager.isAndroidUDID(udid) {
                return nil
            }
            SimulatorHIDBridge.shared.sendKeyEvent(udid: udid, event: event) { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.model.hidError = message
                }
            }
            return nil
        case .flagsChanged:
            if AndroidEmulatorManager.isAndroidUDID(udid) {
                self.lastModifierFlags = event.modifierFlags
                return nil
            }
            let nextFlags = event.modifierFlags
            SimulatorHIDBridge.shared.sendModifierChange(
                udid: udid,
                previousFlags: self.lastModifierFlags,
                currentFlags: nextFlags
            ) { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.model.hidError = message
                }
            }
            self.lastModifierFlags = nextFlags
            return nil
        default:
            return event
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
        if panelOpen || responder is NSTextView || responder is NSTextField || WorkspaceKeys.isComposing(responder) {
            if event.type == .keyDown { localKeys.insert(event.keyCode) }
            return false
        }
        return true
    }
}
