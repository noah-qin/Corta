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

import Foundation
import CortaIPC
import os

/// Delivers touches and keys to a running emulator over gRPC.
///
/// One request is in flight at a time, because the emulator may handle
/// concurrent ones out of order; drag points that queue up meanwhile collapse
/// into the latest.
nonisolated final class AndroidEmulatorInput: @unchecked Sendable {
    static let shared = AndroidEmulatorInput()

    enum Event: Sendable, Equatable {
        /// `isDrag` marks a point between the down and the lift.
        case touch(x: Int, y: Int, pressed: Bool, isDrag: Bool)
        case key(String, AndroidEmulatorMessages.KeyAction)
        case text(String)
        case clipboard(String)
    }

    private struct Pending {
        let serial: String
        let event: Event
        var result: (@Sendable (Bool) -> Void)?
        let onUnavailable: (@Sendable () -> Void)?
    }

    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "android-input")
    private let queue = DispatchQueue(label: "dev.noahqin.Corta.android-input", qos: .userInteractive)
    private var pending: [Pending] = []
    private var connections: [String: AndroidGRPCConnection] = [:]
    private var inFlight: UInt64?
    private var requestCount: UInt64 = 0

    func send(serial: String, _ event: Event, onUnavailable: (@Sendable () -> Void)? = nil) {
        queue.async {
            self.enqueue(Pending(serial: serial, event: event, onUnavailable: onUnavailable))
            self.sendNext()
        }
    }

    func setClipboard(serial: String, text: String) async throws {
        let sent = await withCheckedContinuation { continuation in
            queue.async {
                self.enqueue(Pending(serial: serial, event: .clipboard(text),
                                     result: { continuation.resume(returning: $0) }, onUnavailable: nil))
                self.sendNext()
            }
        }
        guard sent else {
            throw CortaIPCError(code: "INPUT_UNAVAILABLE", message: "Android clipboard service unavailable.")
        }
    }

    func invalidate(serial: String) {
        queue.async {
            for item in self.pending where item.serial == serial { item.result?(false) }
            self.pending.removeAll { $0.serial == serial }
            self.connections.removeValue(forKey: serial)?.close()
        }
    }

    private func enqueue(_ item: Pending) {
        if case .touch(_, _, _, isDrag: true) = item.event, let last = pending.last,
            last.serial == item.serial, case .touch(_, _, _, isDrag: true) = last.event
        {
            pending[pending.count - 1] = item
        } else {
            pending.append(item)
        }
    }

    private func sendNext() {
        guard inFlight == nil, !pending.isEmpty else { return }
        let item = pending.removeFirst()
        guard let connection = connection(for: item.serial) else {
            item.result?(false)
            item.onUnavailable?()
            queue.async { self.sendNext() }
            return
        }

        let method: String
        let message: [UInt8]
        switch item.event {
        case .touch(let x, let y, let pressed, _):
            method = "sendTouch"
            message = AndroidEmulatorMessages.touch(x: x, y: y, pressed: pressed)
        case .key(let name, let action):
            method = "sendKey"
            message = AndroidEmulatorMessages.key(name, action: action)
        case .clipboard(let text):
            method = "setClipboard"
            message = AndroidEmulatorMessages.clipboard(text)
        case .text(let text):
            method = "sendKey"
            message = AndroidEmulatorMessages.text(text)
        }

        requestCount += 1
        let request = requestCount
        inFlight = request
        let serial = item.serial
        connection.call(method: method, message: message, onMessage: { _ in }, onClose: { [weak self] succeeded in
            guard let self else { return }
            self.queue.async {
                guard self.inFlight == request else { return }
                item.result?(succeeded)
                if !succeeded {
                    Self.logger.error("\(method, privacy: .public) failed for \(serial, privacy: .public)")
                    self.connections.removeValue(forKey: serial)?.close()
                }
                self.complete(request)
            }
        })
        queue.asyncAfter(deadline: .now() + .seconds(2)) { [weak self] in
            guard let self, self.inFlight == request else { return }
            item.result?(false)
            self.connections.removeValue(forKey: serial)?.close()
            self.complete(request)
        }
    }

    private func complete(_ request: UInt64) {
        guard inFlight == request else { return }
        inFlight = nil
        sendNext()
        if inFlight == nil, pending.isEmpty {
            queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.requestCount == request, self.inFlight == nil else { return }
                self.connections.values.forEach { $0.close() }
                self.connections.removeAll()
            }
        }
    }

    private func connection(for serial: String) -> AndroidGRPCConnection? {
        if let existing = connections[serial], existing.isOpen { return existing }
        connections[serial] = nil
        guard let endpoint = AndroidEmulatorDiscovery.endpoint(forSerial: serial),
            let connection = AndroidGRPCConnection(endpoint: endpoint)
        else { return nil }
        connections[serial] = connection
        return connection
    }
}
