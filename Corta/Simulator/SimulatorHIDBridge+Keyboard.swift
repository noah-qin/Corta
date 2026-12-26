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
import CoreGraphics
import CortaIPC
import Darwin
import Foundation
import ObjectiveC
import os
import Synchronization

nonisolated extension SimulatorHIDBridge {
    /// Returns the on-disk CoreSimulator data directory for `udid`.
    func deviceDataDirectoryURL(for udid: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(udid.uppercased())", isDirectory: true)
    }

    /// Forwards a macOS `.keyDown` or `.keyUp` `NSEvent` into the booted simulator.
    func sendKeyEvent(
        udid: String,
        event: NSEvent,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let key = udid.uppercased()
        let box = SendableEventBox(event: event)
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                let (symbols, client) = try self.ensureClient(for: key)
                guard let makeKeyboardEvent = symbols.makeKeyboardEvent else {
                    throw CortaIPCError(
                        code: "HID_UNAVAILABLE",
                        message: "SimulatorKit does not export IndigoHIDMessageForKeyboardNSEvent.")
                }
                guard let msg = makeKeyboardEvent(box.event) else { return }
                symbols.sendIMP(client, symbols.sendSel, msg, true, self.sendQueue) { [weak self] error in
                    if let error {
                        Self.logger.error(
                            "Keyboard error \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        self?.invalidate(udid: key)
                        onError?(error.localizedDescription)
                    }
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("sendKeyEvent failed for \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Forwards modifier key state transitions (`CapsLock`, `Shift`, `Control`,
    /// `Option`, `Command`) into the booted simulator.
    func sendModifierChange(
        udid: String,
        previousFlags: NSEvent.ModifierFlags,
        currentFlags: NSEvent.ModifierFlags,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let mappings: [(NSEvent.ModifierFlags, UInt32)] = [
            (.capsLock, 16),
            (.shift, 17),
            (.control, 18),
            (.option, 19),
            (.command, 20),
        ]
        var transitions: [(bit: UInt32, isDown: Bool)] = []
        for (flag, bit) in mappings {
            let wasDown = previousFlags.contains(flag)
            let isDown = currentFlags.contains(flag)
            if wasDown != isDown {
                transitions.append((bit: bit, isDown: isDown))
            }
        }
        guard !transitions.isEmpty else { return }

        let key = udid.uppercased()
        touchQueue.async { [weak self, transitions] in
            guard let self else { return }
            do {
                let (symbols, client) = try self.ensureClient(for: key)
                guard let makeModifierBit = symbols.makeModifierBit else { return }
                for transition in transitions {
                    guard let msg = makeModifierBit(transition.bit, transition.isDown ? 1 : 0) else { continue }
                    symbols.sendIMP(client, symbols.sendSel, msg, true, self.sendQueue) { [weak self] error in
                        if let error {
                            Self.logger.error(
                                """
                                Modifier error \(key, privacy: .public)\
                                : \(error.localizedDescription, privacy: .public)
                                """)
                            self?.invalidate(udid: key)
                            onError?(error.localizedDescription)
                        }
                    }
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("Modifier error \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Posts a Darwin notification inside the booted simulator via `CoreSimulator`.
    func postDarwinNotification(
        udid: String,
        name: String,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let key = udid.uppercased()
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                let device = try self.resolvedDevice(for: key)
                let postSel = NSSelectorFromString("postDarwinNotification:error:")
                guard device.responds(to: postSel) else {
                    throw CortaIPCError(
                        code: "HID_UNAVAILABLE",
                        message: "SimDevice does not support postDarwinNotification:error:.")
                }
                let postIMP = unsafeBitCast(
                    class_getMethodImplementation(type(of: device), postSel),
                    to: PostDarwinIMP.self)
                var error: NSError?
                let ok = postIMP(device, postSel, name as NSString, &error)
                if !ok {
                    let message = error?.localizedDescription ?? "Failed to post \(name)."
                    Self.logger.error(
                        """
                        Notify(\(name, privacy: .public)\
                        ) failed \(key, privacy: .public): \(message, privacy: .public)
                        """)
                    onError?(message)
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error(
                    "Notify(\(name, privacy: .public)) failed \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Triggers a simulated shake gesture via `com.apple.UIKit.SimulatorShake`.
    func shake(udid: String, onError: (@Sendable (String) -> Void)? = nil) {
        postDarwinNotification(udid: udid, name: "com.apple.UIKit.SimulatorShake", onError: onError)
    }
}
