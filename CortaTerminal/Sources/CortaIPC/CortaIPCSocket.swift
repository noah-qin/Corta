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

/// POSIX Unix domain socket helpers shared between Corta's IPC server and
/// the lightweight `corta` CLI executable.
public enum CortaIPCSocket {
    /// Builds a Darwin `sockaddr_un` for `path`, or `nil` when `path` is empty
    /// or does not fit inside `sun_path` (104 bytes on macOS including NUL).
    public static func socketAddress(_ path: String) -> sockaddr_un? {
        let bytes = Array(path.utf8)
        var address = sockaddr_un()
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            return nil
        }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        return address
    }

    /// Reads one newline-terminated line (excluding the trailing `\n`) up to
    /// `limit` bytes before `timeoutSeconds` elapses on `SuspendingClock`.
    /// Returns `nil` on EOF before newline, timeout, I/O error, or overflow.
    public static func readLine(from descriptor: Int32, limit: Int, timeoutSeconds: Double) -> Data? {
        let clock = SuspendingClock()
        let deadline = clock.now + .milliseconds(Int64(max(0, timeoutSeconds * 1000)))
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let remaining = deadline - clock.now
            let remainingMs = milliseconds(remaining)
            guard remainingMs > 0 else { return nil }

            var pollFD = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let polled = Darwin.poll(&pollFD, 1, Int32(min(remainingMs, Int64(Int32.max))))
            if polled < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if polled == 0 { return nil }

            let available = min(buffer.count, max(1, limit + 1 - result.count))
            let readCount = buffer.withUnsafeMutableBytes { pointer in
                Darwin.read(descriptor, pointer.baseAddress, available)
            }
            if readCount < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return nil
            }
            if readCount == 0 {
                return nil
            }
            if let newlineIndex = buffer[..<readCount].firstIndex(of: 0x0A) {
                guard result.count + newlineIndex <= limit else { return nil }
                result.append(contentsOf: buffer[..<newlineIndex])
                return result
            }
            guard result.count + readCount <= limit else { return nil }
            result.append(contentsOf: buffer[..<readCount])
        }
    }

    /// Writes all bytes of `data` before `timeoutSeconds` elapses on
    /// `SuspendingClock`. Caller should enable `SO_NOSIGPIPE` on the socket.
    @discardableResult
    public static func writeAll(_ data: Data, to descriptor: Int32, timeoutSeconds: Double) -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now + .milliseconds(Int64(max(0, timeoutSeconds * 1000)))
        let bytes = Array(data)
        var offset = 0

        while offset < bytes.count {
            let remainingMs = milliseconds(deadline - clock.now)
            guard remainingMs > 0 else { return false }

            var pollFD = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            let polled = Darwin.poll(&pollFD, 1, Int32(min(remainingMs, Int64(Int32.max))))
            if polled < 0 {
                if errno == EINTR { continue }
                return false
            }
            if polled == 0 { return false }

            let written = bytes.withUnsafeBytes { pointer -> Int in
                guard let base = pointer.baseAddress else { return -1 }
                return Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
            }
            if written < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return false
            }
            if written == 0 { return false }
            offset += written
        }
        return true
    }

    /// Connects to a Unix domain socket at `path`, sets `FD_CLOEXEC` and
    /// `SO_NOSIGPIPE`, sends one request line and reads one response line.
    public static func send(
        request: CortaIPCRequest,
        to socketPath: String,
        timeoutSeconds: Double
    ) -> Result<CortaIPCResponse, SendError> {
        guard var address = socketAddress(socketPath) else {
            return .failure(.connectFailed(errno: ENAMETOOLONG))
        }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            return .failure(.connectFailed(errno: errno))
        }
        defer { Darwin.close(descriptor) }

        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            return .failure(.connectFailed(errno: errno))
        }

        let payload: Data
        do {
            payload = try request.encodeLine()
        } catch {
            return .failure(.encodingFailed(error.localizedDescription))
        }
        guard writeAll(payload, to: descriptor, timeoutSeconds: 5) else {
            return .failure(.writeFailed)
        }
        guard let line = readLine(
            from: descriptor,
            limit: CortaIPCProtocol.responseLimit,
            timeoutSeconds: timeoutSeconds
        ) else {
            return .failure(.readFailed)
        }
        do {
            let response = try JSONDecoder().decode(CortaIPCResponse.self, from: line)
            return .success(response)
        } catch {
            return .failure(.invalidResponse(error.localizedDescription))
        }
    }

    public enum SendError: Error, Sendable, Equatable {
        case connectFailed(errno: Int32)
        case encodingFailed(String)
        case writeFailed
        case readFailed
        case invalidResponse(String)
    }

    /// Constant-time string comparison for IPC bearer tokens.
    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let maxCount = max(a.count, b.count)
        var diff: UInt8 = a.count == b.count ? 0 : 1
        for index in 0..<maxCount {
            let lhsByte = index < a.count ? a[index] : 0
            let rhsByte = index < b.count ? b[index] : 0
            diff |= lhsByte ^ rhsByte
        }
        return diff == 0
    }

    private static func milliseconds(_ duration: Duration) -> Int64 {
        let components = duration.components
        let secs = components.seconds * 1000
        let attosMs = components.attoseconds / 1_000_000_000_000_000
        return secs + attosMs
    }
}
