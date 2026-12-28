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

import Network
import Foundation

/// HTTP/2 framing (RFC 9113) for the little a cleartext gRPC client needs.
nonisolated enum HTTP2Frame {
    static let preface = Array("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)

    enum Kind: UInt8 {
        case data = 0, headers = 1, rstStream = 3, settings = 4, ping = 6, goaway = 7,
            windowUpdate = 8
    }

    static let endStream: UInt8 = 0x1
    static let ack: UInt8 = 0x1
    static let endHeaders: UInt8 = 0x4
    static let padded: UInt8 = 0x8

    static func encode(_ kind: Kind, flags: UInt8, stream: UInt32, payload: [UInt8]) -> [UInt8] {
        var frame: [UInt8] = [
            UInt8((payload.count >> 16) & 0xFF), UInt8((payload.count >> 8) & 0xFF),
            UInt8(payload.count & 0xFF), kind.rawValue, flags,
        ]
        frame += bigEndian(stream & 0x7FFF_FFFF)
        frame += payload
        return frame
    }

    static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    /// HPACK literal header fields without indexing and without Huffman
    /// coding (RFC 7541 §6.2.2), which needs no dynamic table.
    static func headerBlock(_ fields: [(String, String)]) -> [UInt8] {
        var block: [UInt8] = []
        for (name, value) in fields {
            block.append(0)
            appendString(name, to: &block)
            appendString(value, to: &block)
        }
        return block
    }

    private static func appendString(_ string: String, to block: inout [UInt8]) {
        let bytes = Array(string.utf8)
        var length = bytes.count
        if length < 127 {
            block.append(UInt8(length))
        } else {
            block.append(127)
            length -= 127
            while length >= 128 {
                block.append(UInt8(length & 0x7F) | 0x80)
                length >>= 7
            }
            block.append(UInt8(length))
        }
        block += bytes
    }
}

/// A persistent gRPC connection to an emulator on the loopback interface.
///
/// Response headers are not decoded: a call succeeded when the server sent at
/// least one message before ending the stream, which is true of every unary
/// reply and every stream this client uses, and false of a rejected call.
nonisolated final class AndroidGRPCConnection: @unchecked Sendable {
    private struct Call {
        var buffer: [UInt8] = []
        var receivedMessage = false
        var window = 65_535
        let onMessage: @Sendable (ArraySlice<UInt8>) -> Void
        var onClose: @Sendable (Bool) -> Void
    }

    private static let maxMessageBytes = 32 * 1024 * 1024
    private static let receiveWindow: UInt32 = 16 * 1024 * 1024

    let endpoint: AndroidEmulatorEndpoint
    private let transport: NWConnection
    private let networkQueue = DispatchQueue(label: "dev.noahqin.Corta.emulator.network", qos: .userInteractive)
    private var received = Data()
    private var inputStream: UInt32?
    private var initialWindow = 65_535
    private let auth: AndroidEmulatorAuth
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var calls: [UInt32: Call] = [:]
    private var nextStreamID: UInt32 = 1
    private var sendWindow = 65_535
    private var isClosed = false

    init?(endpoint: AndroidEmulatorEndpoint) {
        guard let port = NWEndpoint.Port(rawValue: endpoint.port),
            let auth = AndroidEmulatorAuth.shared(
                jwksDirectory: endpoint.jwksDirectory, activeJWK: endpoint.activeJWK)
        else { return nil }
        self.endpoint = endpoint
        self.auth = auth
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 3
        transport = NWConnection(host: .ipv4(.loopback), port: port, using: NWParameters(tls: nil, tcp: tcp))
        transport.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting, .cancelled: self?.close()
            default: break
            }
        }
        transport.start(queue: networkQueue)
        writeAll(Self.connectionPreface())
        receive()
    }

    private static func connectionPreface() -> [UInt8] {
        var settings: [UInt8] = []
        for (identifier, value) in [(UInt16(1), UInt32(0)), (2, 0), (4, Self.receiveWindow)] {
            settings += [UInt8(identifier >> 8), UInt8(identifier & 0xFF)]
            settings += HTTP2Frame.bigEndian(value)
        }
        return HTTP2Frame.preface
            + HTTP2Frame.encode(.settings, flags: 0, stream: 0, payload: settings)
            + HTTP2Frame.encode(
                .windowUpdate, flags: 0, stream: 0,
                payload: HTTP2Frame.bigEndian(Self.receiveWindow - 65_535))
    }

    deinit {
        close()
    }

    var isOpen: Bool {
        stateLock.withLock { !isClosed }
    }

    /// Starts a call. `onClose` runs on the network queue or,
    /// when the request could not be sent, on the caller's.
    @discardableResult
    func call(
        method: String,
        message: [UInt8],
        clientStreaming: Bool = false,
        onMessage: @escaping @Sendable (ArraySlice<UInt8>) -> Void,
        onClose: @escaping @Sendable (Bool) -> Void
    ) -> UInt32? {
        guard method.allSatisfy(\.isLetter) else {
            onClose(false)
            return nil
        }
        let path = "/android.emulation.control.EmulatorController/\(method)"
        var headers = [
            (":method", "POST"),
            (":scheme", "http"),
            (":path", path),
            (":authority", "127.0.0.1"),
            ("content-type", "application/grpc"),
            ("te", "trailers"),
        ]
        guard let authorization = auth.bearer(for: path) else {
            onClose(false)
            return nil
        }
        headers.append(("authorization", authorization))
        let body = [0] + HTTP2Frame.bigEndian(UInt32(message.count)) + message

        let streamID: UInt32? = writeLock.withLock {
            let reserved = stateLock.withLock { () -> UInt32? in
                guard !isClosed, body.count <= min(sendWindow, initialWindow, 16_384) else { return nil }
                sendWindow -= body.count
                let identifier = nextStreamID
                nextStreamID += 2
                calls[identifier] = Call(window: initialWindow - body.count, onMessage: onMessage, onClose: onClose)
                return identifier
            }
            guard let reserved else { return nil }
            let request = HTTP2Frame.encode(
                .headers, flags: HTTP2Frame.endHeaders, stream: reserved,
                payload: HTTP2Frame.headerBlock(headers))
                + HTTP2Frame.encode(.data, flags: clientStreaming ? 0 : HTTP2Frame.endStream,
                                    stream: reserved, payload: body)
            writeAll(request, input: method == "streamInputEvent")
            return reserved
        }
        if streamID == nil { onClose(false) }
        return streamID
    }
}

nonisolated extension AndroidGRPCConnection {
    /// Both HTTP/2 credits apply to each DATA frame. Never rotate a live
    /// touch stream based on cumulative bytes sent.
    func input(_ event: [UInt8], onRejected: @escaping @Sendable () -> Void) -> Bool {
        let body = [0] + HTTP2Frame.bigEndian(UInt32(event.count)) + event
        guard body.count <= 16_384 else { return false }
        if let id = inputStream, stateLock.withLock({ calls[id] != nil }) {
            guard stateLock.withLock({
                guard !isClosed, let credit = calls[id]?.window, body.count <= min(sendWindow, credit)
                else { return false }
                sendWindow -= body.count
                calls[id]?.window -= body.count
                return true
            }) else { return false }
            send(.data, flags: 0, stream: id, payload: body, input: true)
            return true
        }
        inputStream = call(method: "streamInputEvent", message: event, clientStreaming: true,
                           onMessage: { _ in }, onClose: { success in
                               if !success { onRejected() }
                           })
        return inputStream != nil
    }

    func finishInput(releasing payloads: [[UInt8]]) {
        guard isOpen, inputStream != nil else { close(); return }
        for payload in payloads { _ = input(payload, onRejected: {}) }
        guard let stream = inputStream else { close(); return }
        // NWConnection.contentProcessed only acknowledges a local write.
        // Wait for gRPC to consume every lift and acknowledge the stream.
        let active = stateLock.withLock {
            guard calls[stream] != nil else { return false }
            calls[stream]?.onClose = { [self] _ in close() }
            return true
        }
        guard active else { close(); return }
        send(.data, flags: HTTP2Frame.endStream, stream: stream, payload: [])
        networkQueue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.close() }
    }

    func cancel(_ streamID: UInt32) {
        guard stateLock.withLock({ calls.removeValue(forKey: streamID) }) != nil else { return }
        send(.rstStream, flags: 0, stream: streamID, payload: HTTP2Frame.bigEndian(8))
    }

    func close() {
        transport.cancel()
        finishReading()
    }

    private func send(
        _ kind: HTTP2Frame.Kind, flags: UInt8, stream: UInt32, payload: [UInt8], input: Bool = false
    ) {
        let frame = HTTP2Frame.encode(kind, flags: flags, stream: stream, payload: payload)
        writeLock.withLock { writeAll(frame, input: input) }
    }

    private func writeAll(_ bytes: [UInt8], input: Bool = false) {
        let started = SimulatorFrameTrace.enabled ? ProcessInfo.processInfo.systemUptime : 0
        transport.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            if input, error == nil {
                SimulatorFrameTrace.event("transport \(started) \(ProcessInfo.processInfo.systemUptime)")
            }
            if error != nil { self?.close() }
        })
    }

    private func receive() {
        transport.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, end, error in
            guard let self, self.isOpen else { return }
            if let data, !self.consume(data) { self.close(); return }
            if end || error != nil { self.close() } else { self.receive() }
        }
    }

    /// NWConnection can deliver a partial frame or several complete ones.
    private func consume(_ data: Data) -> Bool {
        received.append(data)
        while received.count >= 9 {
            let header = Array(received.prefix(9))
            let length = Int(header[0]) << 16 | Int(header[1]) << 8 | Int(header[2])
            guard length <= 1 << 20 else { return false }
            guard received.count >= length + 9 else { return true }
            let stream = header[5...8].reduce(0) { $0 << 8 | UInt32($1) } & 0x7FFF_FFFF
            let payload = Array(received.dropFirst(9).prefix(length))
            received.removeFirst(length + 9)
            guard handle(kind: header[3], flags: header[4], stream: stream, payload: payload) else { return false }
        }
        return true
    }

    private func handle(kind: UInt8, flags: UInt8, stream: UInt32, payload: [UInt8]) -> Bool {
        switch HTTP2Frame.Kind(rawValue: kind) {
        case .data:
            return receiveData(flags: flags, stream: stream, payload: payload)
        case .headers:
            if flags & HTTP2Frame.endStream != 0 { finish(stream, failed: false) }
        case .rstStream:
            finish(stream, failed: true)
        case .settings:
            if flags & HTTP2Frame.ack == 0 {
                guard stream == 0, payload.count.isMultiple(of: 6) else { return false }
                for i in stride(from: 0, to: payload.count, by: 6) where payload[i] == 0 && payload[i + 1] == 4 {
                    let window = payload[(i + 2)..<(i + 6)].reduce(0) { $0 << 8 | Int($1) }
                    guard window <= 0x7FFF_FFFF else { return false }
                    stateLock.withLock {
                        let delta = window - initialWindow
                        for id in Array(calls.keys) { calls[id]?.window += delta }
                        initialWindow = window
                    }
                }
                send(.settings, flags: HTTP2Frame.ack, stream: 0, payload: [])
            }
        case .ping:
            if flags & HTTP2Frame.ack == 0 {
                send(.ping, flags: HTTP2Frame.ack, stream: 0, payload: payload)
            }
        case .goaway:
            return false
        case .windowUpdate:
            return updateWindow(stream: stream, payload: payload)
        case nil:
            break
        }
        return true
    }

    private func updateWindow(stream: UInt32, payload: [UInt8]) -> Bool {
        guard payload.count == 4 else { return false }
        let increment = payload.reduce(0) { $0 << 8 | Int($1) } & 0x7FFF_FFFF
        guard increment > 0 else { return false }
        return stateLock.withLock {
            if stream == 0 {
                guard sendWindow <= 0x7FFF_FFFF - increment else { return false }
                sendWindow += increment
            } else if let credit = calls[stream]?.window {
                guard credit <= 0x7FFF_FFFF - increment else { return false }
                calls[stream]?.window += increment
            }
            return true
        }
    }

    private func receiveData(flags: UInt8, stream: UInt32, payload: [UInt8]) -> Bool {
        replenishWindow(payload: payload, flags: flags, stream: stream)
        var body = payload[...]
        if flags & HTTP2Frame.padded != 0 {
            guard let padding = body.first, Int(padding) < body.count else { return false }
            body = body.dropFirst().dropLast(Int(padding))
        }

        var messages: [[UInt8]] = []
        var onMessage: (@Sendable (ArraySlice<UInt8>) -> Void)?
        var oversized = false
        stateLock.withLock {
            guard var call = calls[stream] else { return }
            call.buffer += body
            while call.buffer.count >= 5 {
                let length = call.buffer[1..<5].reduce(0) { $0 << 8 | Int($1) }
                guard length <= Self.maxMessageBytes else {
                    oversized = true
                    break
                }
                guard call.buffer.count >= 5 + length else { break }
                messages.append(Array(call.buffer[5..<(5 + length)]))
                call.buffer.removeFirst(5 + length)
                call.receivedMessage = true
            }
            onMessage = call.onMessage
            calls[stream] = call
        }
        if oversized { return false }
        for message in messages { onMessage?(message[...]) }
        if flags & HTTP2Frame.endStream != 0 { finish(stream, failed: false) }
        return true
    }

    private func replenishWindow(payload: [UInt8], flags: UInt8, stream: UInt32) {
        if !payload.isEmpty {
            let increment = HTTP2Frame.bigEndian(UInt32(payload.count))
            send(.windowUpdate, flags: 0, stream: 0, payload: increment)
            if flags & HTTP2Frame.endStream == 0 {
                send(.windowUpdate, flags: 0, stream: stream, payload: increment)
            }
        }
    }

    private func finish(_ stream: UInt32, failed: Bool) {
        guard let call = stateLock.withLock({ calls.removeValue(forKey: stream) }) else { return }
        call.onClose(!failed && call.receivedMessage)
    }

    private func finishReading() {
        let abandoned = stateLock.withLock { () -> [Call] in
            isClosed = true
            defer { calls.removeAll() }
            return Array(calls.values)
        }
        for call in abandoned { call.onClose(false) }
    }
}
