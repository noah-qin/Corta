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

import Darwin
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
        let onMessage: @Sendable (ArraySlice<UInt8>) -> Void
        let onClose: @Sendable (Bool) -> Void
    }

    private static let maxMessageBytes = 32 * 1024 * 1024
    private static let receiveWindow: UInt32 = 16 * 1024 * 1024

    private let fileDescriptor: Int32
    private let auth: AndroidEmulatorAuth
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var calls: [UInt32: Call] = [:]
    private var nextStreamID: UInt32 = 1
    private var sendWindow = 65_535
    private var isClosed = false

    init?(endpoint: AndroidEmulatorEndpoint) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = endpoint.port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            return nil
        }
        self.fileDescriptor = fd
        guard let auth = AndroidEmulatorAuth.shared(
            jwksDirectory: endpoint.jwksDirectory, activeJWK: endpoint.activeJWK)
        else {
            Darwin.close(fd)
            return nil
        }
        self.auth = auth

        let hello = Self.connectionPreface()
        guard writeLock.withLock({ writeAll(hello) }) else {
            Darwin.close(fd)
            return nil
        }

        // The reader owns a descriptor of its own, so neither side can close
        // a number the other is still using.
        let reader = Darwin.fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard reader >= 0 else {
            Darwin.close(fd)
            return nil
        }
        let thread = Thread { [weak self] in Self.readLoop(fd: reader) { self } }
        thread.name = "dev.noahqin.Corta.android-grpc"
        thread.qualityOfService = .userInteractive
        thread.start()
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
        Darwin.close(fileDescriptor)
    }

    var isOpen: Bool {
        stateLock.withLock { !isClosed }
    }

    /// Starts a call. `onClose` runs exactly once, on the reader thread or,
    /// when the request could not be sent, on the caller's.
    @discardableResult
    func call(
        method: String,
        message: [UInt8],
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
                guard !isClosed, body.count <= min(sendWindow, 16_384) else { return nil }
                sendWindow -= body.count
                let identifier = nextStreamID
                nextStreamID += 2
                calls[identifier] = Call(onMessage: onMessage, onClose: onClose)
                return identifier
            }
            guard let reserved else { return nil }
            let request = HTTP2Frame.encode(
                .headers, flags: HTTP2Frame.endHeaders, stream: reserved,
                payload: HTTP2Frame.headerBlock(headers))
                + HTTP2Frame.encode(.data, flags: HTTP2Frame.endStream, stream: reserved, payload: body)
            _ = writeAll(request)
            return reserved
        }
        if streamID == nil { onClose(false) }
        return streamID
    }
}

nonisolated extension AndroidGRPCConnection {
    func cancel(_ streamID: UInt32) {
        guard stateLock.withLock({ calls.removeValue(forKey: streamID) }) != nil else { return }
        send(.rstStream, flags: 0, stream: streamID, payload: HTTP2Frame.bigEndian(8))
    }

    func close() {
        stateLock.withLock { isClosed = true }
        // Wakes the reader, which then fails whatever calls are open.
        _ = Darwin.shutdown(fileDescriptor, SHUT_RDWR)
    }

    private func send(_ kind: HTTP2Frame.Kind, flags: UInt8, stream: UInt32, payload: [UInt8]) {
        let frame = HTTP2Frame.encode(kind, flags: flags, stream: stream, payload: payload)
        writeLock.withLock { _ = writeAll(frame) }
    }

    private func writeAll(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            while written < raw.count {
                let count = Darwin.send(fileDescriptor, base + written, raw.count - written, 0)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 {
                    _ = Darwin.shutdown(fileDescriptor, SHUT_RDWR)
                    return false
                }
                written += count
            }
            return true
        }
    }

    // MARK: - Reading

    private static func readExactly(_ fd: Int32, count: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let received = buffer.withUnsafeMutableBytes { raw in
                raw.baseAddress.map { Darwin.recv(fd, $0 + filled, count - filled, 0) } ?? -1
            }
            if received < 0 && errno == EINTR { continue }
            if received <= 0 { return nil }
            filled += received
        }
        return buffer
    }

    private static func readLoop(fd: Int32, owner: () -> AndroidGRPCConnection?) {
        while let header = readExactly(fd, count: 9) {
            let length = Int(header[0]) << 16 | Int(header[1]) << 8 | Int(header[2])
            guard length <= 1 << 20 else { break }
            let stream = header[5...8].reduce(0) { $0 << 8 | UInt32($1) } & 0x7FFF_FFFF
            guard let payload = readExactly(fd, count: length),
                let connection = owner(),
                connection.handle(kind: header[3], flags: header[4], stream: stream, payload: payload)
            else { break }
        }
        owner()?.finishReading()
        Darwin.close(fd)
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
                send(.settings, flags: HTTP2Frame.ack, stream: 0, payload: [])
            }
        case .ping:
            if flags & HTTP2Frame.ack == 0 {
                send(.ping, flags: HTTP2Frame.ack, stream: 0, payload: payload)
            }
        case .goaway:
            return false
        case .windowUpdate:
            if stream == 0, payload.count == 4 {
                let increment = payload.reduce(0) { $0 << 8 | Int($1) } & 0x7FFF_FFFF
                stateLock.withLock { sendWindow = min(sendWindow + increment, 0x7FFF_FFFF) }
            }
        case nil:
            break
        }
        return true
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
