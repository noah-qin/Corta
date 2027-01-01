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
import Synchronization

/// Delivers touches and keys to a running emulator over gRPC.
///
/// Gestures and held button transitions share an ordered stream. Captured
/// strokes and clipboard writes wait for an individual acknowledgement.
nonisolated final class AndroidEmulatorInput: @unchecked Sendable {
    static let shared = AndroidEmulatorInput()

    enum Event: Sendable, Equatable {
        /// `isDrag` marks a point between the down and the lift.
        case touch(x: Int, y: Int, pressed: Bool, isDrag: Bool)
        case key(String, AndroidEmulatorMessages.KeyAction)
        case text(String)
        case clipboard(String)
        case contacts([UInt8], release: [UInt8]? = nil)
        case mouse(x: Int, y: Int, buttons: Int)
        case wheel(dx: Int, dy: Int)

        var streamPayload: [UInt8]? {
            typealias Message = AndroidEmulatorMessages
            switch self {
            case .touch(let x, let y, let pressed, _):
                return Message.field(2, bytes: Message.touch(x: x, y: y, pressed: pressed))
            case .contacts(let bytes, _): return Message.field(2, bytes: bytes)
            case .mouse(let x, let y, let buttons):
                return Message.field(3, bytes: Self.mousePayload(x, y, buttons))
            case .wheel(let dx, let dy):
                let wheel = Message.field(1, varint: UInt64(bitPattern: Int64(dx)))
                    + Message.field(2, varint: UInt64(bitPattern: Int64(dy)))
                return Message.field(6, bytes: wheel)
            case .key(let name, let action): return Message.field(1, bytes: Message.key(name, action: action))
            case .text(let text): return Message.field(1, bytes: Message.text(text))
            case .clipboard: return nil
            }
        }
    }

    private enum Delivery: Sendable {
        case accepted, unavailable, failed
    }

    private final class InputRequest: Sendable {
        let cancelled = Mutex(false)
    }

    private struct Pending {
        let serial: String
        var event: Event
        var remaining: ArraySlice<Event> = []
        var result: (@Sendable (Delivery) -> Void)?
        let onUnavailable: (@Sendable () -> Void)?
        var request: InputRequest?
    }

    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "android-input")
    private let queue = DispatchQueue(label: "dev.noahqin.Corta.android-input", qos: .userInteractive)
    private var pending: [Pending] = []
    private var connections: [String: AndroidGRPCConnection] = [:]
    private var held: [String: HeldInput] = [:]
    private var legacy: Set<String>
    private var inFlight: UInt64?
    private var requestCount: UInt64 = 0
    private var idle: DispatchSourceTimer?

    init(legacy: Set<String> = []) {
        self.legacy = legacy
    }

    func send(serial: String, _ event: Event, onUnavailable: (@Sendable () -> Void)? = nil) {
        queue.async {
            self.enqueue(Pending(serial: serial, event: event, onUnavailable: onUnavailable))
            self.sendNext()
        }
    }

    func invalidate(serial: String) {
        queue.async {
            for item in self.pending where item.serial == serial { item.result?(.failed) }
            self.pending.removeAll { $0.serial == serial }
            let state = self.held.removeValue(forKey: serial)
            if self.legacy.remove(serial) != nil, let state, let client = self.connections.removeValue(forKey: serial) {
                self.releaseLegacy(state, connection: client)
            } else {
                self.connections.removeValue(forKey: serial)?.finishInput(releasing: state?.releases ?? [])
            }
        }
    }

    private func releaseLegacy(_ state: HeldInput, connection: AndroidGRPCConnection) {
        let releases = state.releaseEvents
        guard !releases.isEmpty else { connection.close(); return }
        let group = DispatchGroup()
        for event in releases {
            guard let request = event.unaryRequest else { continue }
            group.enter()
            connection.call(method: request.0, message: request.1, onMessage: { _ in }, onClose: { _ in group.leave() })
        }
        group.notify(queue: queue) { connection.close() }
        queue.asyncAfter(deadline: .now() + 2) { [weak connection] in connection?.close() }
    }

    private func enqueue(_ item: Pending) {
        if item.request == nil, case .touch(_, _, _, isDrag: true) = item.event, let last = pending.last,
            last.request == nil, last.serial == item.serial, case .touch(_, _, _, isDrag: true) = last.event
        {
            pending[pending.count - 1] = item
        } else {
            pending.append(item)
        }
    }

    private func sendNext() {
        guard inFlight == nil, !pending.isEmpty else { return }
        let item = pending.removeFirst()
        if item.request?.cancelled.withLock({ $0 }) == true {
            item.result?(.failed)
            queue.async { self.sendNext() }
            return
        }
        SimulatorFrameTrace.event("send \(ProcessInfo.processInfo.systemUptime)")
        guard let connection = connection(for: item.serial) else {
            item.result?(.unavailable)
            item.onUnavailable?()
            queue.async { self.sendNext() }
            return
        }

        if item.request == nil, !legacy.contains(item.serial), let bytes = item.event.streamPayload {
            let serial = item.serial
            let accepted = connection.input(bytes) { [weak self, weak connection] in
                self?.queue.async { [weak self, weak connection] in
                    guard let self, let connection, self.connections[serial] === connection else { return }
                    if connection.isOpen {
                        self.legacy.insert(serial)
                        self.recover(serial, after: connection)
                        connection.close()
                    } else {
                        self.recover(serial, after: connection)
                    }
                }
            }
            if accepted {
                held[serial, default: HeldInput()].record(item.event)
            } else {
                // Flow control cannot lose a finger-up. End the old session
                // and send only outstanding releases to the same emulator.
                recover(serial, after: connection)
                connection.close()
                item.onUnavailable?()
            }
            requestCount &+= 1
            inFlight = requestCount
            complete(requestCount)
            return
        }
        sendUnary(item, connection: connection)
    }

    private func sendUnary(_ item: Pending, connection: AndroidGRPCConnection) {
        guard let (method, message) = item.event.unaryRequest else {
            item.result?(.unavailable)
            item.onUnavailable?()
            queue.async { self.sendNext() }
            return
        }
        requestCount += 1
        let request = requestCount
        inFlight = request
        let serial = item.serial
        held[serial, default: HeldInput()].sending(item.event)
        connection.call(method: method, message: message, onMessage: { _ in }, onClose: { [weak self] succeeded in
            guard let self else { return }
            self.queue.async {
                guard self.inFlight == request else { return }
                // invalidate may already have balanced this input. A late
                // response must not recreate held state on a new connection.
                guard self.connections[serial] === connection else {
                    item.result?(.failed)
                    self.complete(request)
                    return
                }
                if succeeded {
                    self.held[serial, default: HeldInput()].record(item.event)
                    if self.sendNextKey(after: item, connection: connection) { return }
                    item.result?(.accepted)
                } else {
                    item.result?(.failed)
                    Self.logger.error("\(method, privacy: .public) failed for \(serial, privacy: .public)")
                    self.recover(serial, after: connection)
                    connection.close()
                }
                self.complete(request)
            }
        })
        scheduleTimeout(for: item, request: request, connection: connection)
    }

    /// Finish a chord on the same connection before accepting any other
    /// input. If capture ended mid-chord, release only modifiers already down.
    private func sendNextKey(after item: Pending, connection: AndroidGRPCConnection) -> Bool {
        var next = item
        while let event = next.remaining.popFirst() {
            if next.request?.cancelled.withLock({ $0 }) == true,
                held[item.serial]?.releaseEvents.contains(event) != true { continue }
            next.event = event
            sendUnary(next, connection: connection)
            return true
        }
        return false
    }

    private func scheduleTimeout(for item: Pending, request: UInt64, connection: AndroidGRPCConnection) {
        let serial = item.serial
        queue.asyncAfter(deadline: .now() + .seconds(2)) { [weak self] in
            guard let self, self.inFlight == request else { return }
            item.result?(.failed)
            if self.connections[serial] === connection {
                self.recover(serial, after: connection)
                connection.close()
            }
            self.complete(request)
        }
    }

    private func complete(_ request: UInt64) {
        guard inFlight == request else { return }
        inFlight = nil
        if !pending.isEmpty {
            queue.async { self.sendNext() }
            return
        }
        if idle == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in
                guard let self, self.inFlight == nil, self.pending.isEmpty else { return }
                for serial in Array(self.connections.keys) where self.held[serial]?.isEmpty != false {
                    self.connections.removeValue(forKey: serial)?.close()
                    self.held[serial] = nil
                }
            }
            timer.resume()
            idle = timer
        }
        idle?.schedule(deadline: .now() + 10)
    }

    private func recover(_ serial: String, after previous: AndroidGRPCConnection) {
        connections[serial] = nil
        guard let state = held.removeValue(forKey: serial), !state.isEmpty,
              AndroidEmulatorDiscovery.endpoint(forSerial: serial) == previous.endpoint,
              let replacement = AndroidGRPCConnection(endpoint: previous.endpoint) else { return }
        // Never replay a click or typed text. Release only the slots this
        // client held, and only on the same emulator instance.
        if legacy.contains(serial) { releaseLegacy(state, connection: replacement); return }
        connections[serial] = replacement
        for payload in state.releases { _ = replacement.input(payload, onRejected: {}) }
        idle?.schedule(deadline: .now() + 10)
    }

    private func connection(for serial: String) -> AndroidGRPCConnection? {
        if let existing = connections[serial] {
            if existing.isOpen { return existing }
            recover(serial, after: existing)
            if let replacement = connections[serial] { return replacement }
        }
        guard let endpoint = AndroidEmulatorDiscovery.endpoint(forSerial: serial),
            let connection = AndroidGRPCConnection(endpoint: endpoint)
        else { return nil }
        connections[serial] = connection
        return connection
    }
}

nonisolated extension AndroidEmulatorInput.Event {
    static func mousePayload(_ x: Int, _ y: Int, _ buttons: Int) -> [UInt8] {
        typealias Message = AndroidEmulatorMessages
        return Message.field(1, varint: UInt64(max(x, 0))) + Message.field(2, varint: UInt64(max(y, 0)))
            + Message.field(3, varint: UInt64(buttons & 7))
    }

    var unaryRequest: (String, [UInt8])? {
        typealias Message = AndroidEmulatorMessages
        switch self {
        case .touch(let x, let y, let pressed, _):
            return ("sendTouch", Message.touch(x: x, y: y, pressed: pressed))
        case .contacts(let bytes, _): return ("sendTouch", bytes)
        case .mouse(let x, let y, let buttons): return ("sendMouse", Self.mousePayload(x, y, buttons))
        case .key(let name, let action): return ("sendKey", Message.key(name, action: action))
        case .text(let text): return ("sendKey", Message.text(text))
        case .clipboard(let text): return ("setClipboard", Message.clipboard(text))
        case .wheel: return nil
        }
    }
}

nonisolated extension AndroidEmulatorInput {
    func setClipboard(serial: String, text: String) async throws {
        guard try await submit(serial: serial, events: [.clipboard(text)]) else {
            throw CortaIPCError(code: "INPUT_UNAVAILABLE", message: "Android clipboard service unavailable.")
        }
    }

    /// False means no request was sent. A timeout or disconnect can happen
    /// after the guest acted, so a caller must never replay it through ADB.
    func submit(serial: String, events: [Event]) async throws -> Bool {
        guard let event = events.first else { return false }
        let request = InputRequest()
        let result: Delivery = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !request.cancelled.withLock({ $0 }) else {
                        continuation.resume(returning: .failed)
                        return
                    }
                    self.enqueue(Pending(serial: serial, event: event, remaining: events.dropFirst(),
                        result: { continuation.resume(returning: $0) }, onUnavailable: nil, request: request))
                    self.sendNext()
                }
            }
        } onCancel: {
            request.cancelled.withLock { $0 = true }
            self.queue.async {
                // An in-flight write still owns the queue until its acknowledgement.
                if let index = self.pending.firstIndex(where: { $0.request === request }) {
                    self.pending.remove(at: index).result?(.failed)
                }
            }
        }
        try Task.checkCancellation()
        switch result {
        case .accepted: return true
        case .unavailable: return false
        case .failed:
            throw CortaIPCError(code: "INPUT_UNAVAILABLE", message: "Android did not confirm input.")
        }
    }
}
