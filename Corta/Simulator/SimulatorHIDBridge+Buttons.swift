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
    /// Sends a hardware button click (down, brief dwell, up) using the generic
    /// HID usage page / usage pair from Apple's device chrome metadata.
    func performKey(
        udid: String, page: UInt32, usage: UInt32,
        modifiers: NSEvent.ModifierFlags = []
    ) async throws {
        if page == 7, SimulatorDTUHIDClient.isRequired {
            try await performKeyboardStroke(udid: udid, usages: Self.keyboardModifiers(modifiers) + [usage])
            return
        }
        func set(_ page: UInt32, _ usage: UInt32, _ down: Bool) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                setHIDUsage(udid: udid, usagePage: page, usage: usage, down: down, onError: { message in
                    continuation.resume(throwing: CortaIPCError(code: "HID_UNAVAILABLE", message: message))
                }, onSuccess: { continuation.resume() })
            }
        }
        // Keep the entire chord on the original device, releasing every
        // pressed key even if capture ends or a later transition fails.
        var held: [(UInt32, UInt32)] = []
        do {
            for modifier in Self.keyboardModifiers(modifiers) {
                try Task.checkCancellation()
                try await set(7, modifier, true)
                held.append((7, modifier))
            }
            try Task.checkCancellation()
            try await set(page, usage, true)
            held.append((page, usage))
            try? await Task.sleep(for: .milliseconds(35))
            while let key = held.last {
                try await set(key.0, key.1, false)
                held.removeLast()
            }
        } catch {
            for key in held.reversed() { try? await set(key.0, key.1, false) }
            throw error
        }
    }

    /// Keep both edges on one work item. A busy touch queue or a delayed
    /// task resumption between down and up could otherwise trigger auto-repeat.
    private func performKeyboardStroke(udid: String, usages: [UInt32]) async throws {
        let cancelled = Mutex(false)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                buttonQueue.async {
                    do {
                        try Self.sendKeyboardStroke(usages) { usage, down in
                            if down, cancelled.withLock({ $0 }) { throw CancellationError() }
                            try SimulatorDTUHIDClient.shared.setButton(
                                udid: udid, usagePage: 7, usage: usage, down: down
                            ) {
                                if down, cancelled.withLock({ $0 }) { throw CancellationError() }
                            }
                        }
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    static func sendKeyboardStroke(_ usages: [UInt32], set: (UInt32, Bool) throws -> Void) throws {
        var held: [UInt32] = []
        do {
            for usage in usages {
                try set(usage, true)
                held.append(usage)
            }
            Thread.sleep(forTimeInterval: 0.035)
            while let usage = held.last {
                try set(usage, false)
                held.removeLast()
            }
        } catch {
            for usage in held.reversed() { try? set(usage, false) }
            throw error
        }
    }

    static func keyboardModifiers(_ flags: NSEvent.ModifierFlags) -> [UInt32] {
        var usages: [UInt32] = []
        if flags.contains(.control) { usages.append(0xe0) }
        if flags.contains(.shift) { usages.append(0xe1) }
        if flags.contains(.option) { usages.append(0xe2) }
        if flags.contains(.command) { usages.append(0xe3) }
        return usages
    }

    func pressHIDUsage(
        udid: String,
        usagePage: UInt32,
        usage: UInt32,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let key = udid.uppercased()
        let queue = SimulatorDTUHIDClient.isRequired ? buttonQueue : touchQueue
        queue.async { [weak self] in
            guard let self else { return }
            if SimulatorDTUHIDClient.isRequired {
                do {
                    try SimulatorDTUHIDClient.shared.setButton(
                        udid: key, usagePage: usagePage, usage: usage, down: true)
                    Thread.sleep(forTimeInterval: 0.025)
                    try SimulatorDTUHIDClient.shared.setButton(
                        udid: key, usagePage: usagePage, usage: usage, down: false)
                } catch {
                    let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    Self.logger.error("pressHIDUsage failed for \(key, privacy: .public): \(message, privacy: .public)")
                    onError?(message)
                }
                return
            }
            self.setHIDUsage(udid: key, usagePage: usagePage, usage: usage, down: true, onError: onError)
            Thread.sleep(forTimeInterval: 0.025)
            self.setHIDUsage(udid: key, usagePage: usagePage, usage: usage, down: false, onError: onError)
        }
    }

    /// Holds or releases a hardware button so the shell control can track
    /// mouse-down / mouse-up, including long-press.
    func setHIDUsage(
        udid: String,
        usagePage: UInt32,
        usage: UInt32,
        down: Bool,
        onError: (@Sendable (String) -> Void)? = nil,
        onSuccess: (@Sendable () -> Void)? = nil
    ) {
        let key = udid.uppercased()
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                if SimulatorDTUHIDClient.isRequired {
                    try SimulatorDTUHIDClient.shared.setButton(
                        udid: key, usagePage: usagePage, usage: usage, down: down)
                    onSuccess?()
                    return
                }
                let (symbols, client) = try self.ensureClient(for: key)
                guard let message = Self.makeHIDButtonMessage(
                    symbols: symbols, usagePage: usagePage, usage: usage, operation: down ? 1 : 2)
                else {
                    throw CortaIPCError(
                        code: "HID_EVENT_FAILED",
                        message: "Cannot build button \(down ? "down" : "up") event (\(usagePage), \(usage)).")
                }
                symbols.sendIMP(client, symbols.sendSel, message, true, self.sendQueue) { [weak self] error in
                    if let error {
                        Self.logger.error(
                            """
                            HID button \(down ? "down" : "up", privacy: .public)\
                             failed \(key, privacy: .public): \(error.localizedDescription, privacy: .public)
                            """)
                        self?.invalidate(udid: key)
                        onError?(error.localizedDescription)
                    } else {
                        onSuccess?()
                    }
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("setHIDUsage failed for \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Sends a hardware button click (down, brief dwell, up) on the FIFO touch queue.
    func pressButton(
        udid: String,
        button: HardwareButton,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let pair: (UInt32, UInt32) = switch button {
        case .home: (12, 64)
        case .lock: (12, 48)
        case .volumeUp: (12, 233)
        case .volumeDown: (12, 234)
        }
        pressHIDUsage(udid: udid, usagePage: pair.0, usage: pair.1, onError: onError)
    }

    private static func makeHIDButtonMessage(
        symbols: LoadedSymbols,
        usagePage: UInt32,
        usage: UInt32,
        operation: UInt32
    ) -> UnsafeMutableRawPointer? {
        if usagePage == 12 && usage == 48 {
            return symbols.makeButton?(0x1, operation, hardwareButtonTarget)
        }
        if usagePage == 12 && usage == 64 {
            return symbols.makeButton?(0x0, operation, hardwareButtonTarget)
        }
        if let makeArbitrary = symbols.makeHIDArbitrary {
            return makeArbitrary(hardwareButtonTarget, usagePage, usage, operation)
        }
        if usagePage == 12 && usage == 233 {
            return symbols.makeButton?(0x2, operation, hardwareButtonTarget)
        }
        if usagePage == 12 && usage == 234 {
            return symbols.makeButton?(0x3, operation, hardwareButtonTarget)
        }
        return nil
    }
}
