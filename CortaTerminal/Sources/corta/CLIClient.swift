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

// Self-contained copy of the CortaIPC v1 wire protocol, Unix domain socket
// client, and CLI parser so `corta` ships as a standalone Mach-O binary
// with zero `@rpath` framework dependencies (matching `corta-exec`).

enum CLIProtocol {
    static let version = 1
    static let responseLimit = 1024 * 1024
    static let socketVariable = "CORTA_SOCKET"
    static let tokenVariable = "CORTA_IPC_TOKEN"
    static let paneIDVariable = "CORTA_PANE_ID"
}

enum CLIAction: String, Codable, Sendable, Equatable {
    case simList = "sim.list"
    case simRun = "sim.run"
    case simScreenshot = "sim.screenshot"
    case simTap = "sim.tap"
    case simSwipe = "sim.swipe"
    case simClose = "sim.close"

    var clientTimeoutSeconds: Double {
        switch self {
        case .simRun: 120
        case .simScreenshot: 20
        case .simTap, .simSwipe: 15
        case .simList, .simClose: 10
        }
    }
}

struct CLIParams: Codable, Sendable, Equatable {
    var device: String?
    var udid: String?
    var app: String?
    var bundleId: String?
    var out: String?
    var platform: String?
    var shutdown: Bool?
    var x: Double?
    var y: Double?
    var fromX: Double?
    var fromY: Double?
    var toX: Double?
    var toY: Double?
    var duration: Double?
}

struct CLIRequest: Codable, Sendable, Equatable {
    var version: Int = CLIProtocol.version
    var token: String
    var paneId: String?
    var action: String
    var params: CLIParams?

    func encodeLine() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }
}

struct CLIDevice: Codable, Sendable, Equatable {
    var udid: String
    var name: String
    var runtime: String
    var state: String
    var platform: String
}

struct CLIData: Codable, Sendable, Equatable {
    var devices: [CLIDevice]?
    var udid: String?
    var deviceName: String?
    var runtime: String?
    var bundleId: String?
    var screenshot: String?
    var width: Int?
    var height: Int?
}

struct CLIError: Codable, Sendable, Equatable {
    var code: String
    var message: String
}

struct CLIResponse: Codable, Sendable, Equatable {
    var version: Int
    var ok: Bool
    var message: String?
    var data: CLIData?
    var error: CLIError?
}

enum CLISocket {
    enum SendError: Error, Sendable {
        case connectFailed(errno: Int32)
        case encodingFailed(String)
        case writeFailed
        case readFailed
        case invalidResponse(String)
    }

    static func send(
        request: CLIRequest,
        to socketPath: String,
        timeoutSeconds: Double
    ) -> Result<CLIResponse, SendError> {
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
            limit: CLIProtocol.responseLimit,
            timeoutSeconds: timeoutSeconds
        ) else {
            return .failure(.readFailed)
        }
        do {
            let response = try JSONDecoder().decode(CLIResponse.self, from: line)
            return .success(response)
        } catch {
            return .failure(.invalidResponse(error.localizedDescription))
        }
    }

    private static func socketAddress(_ path: String) -> sockaddr_un? {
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

    private static func readLine(from descriptor: Int32, limit: Int, timeoutSeconds: Double) -> Data? {
        let clock = SuspendingClock()
        let deadline = clock.now + .milliseconds(Int64(max(0, timeoutSeconds * 1000)))
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let remainingMs = milliseconds(deadline - clock.now)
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
            if readCount == 0 { return nil }

            if let newlineIndex = buffer[..<readCount].firstIndex(of: 0x0A) {
                guard result.count + newlineIndex <= limit else { return nil }
                result.append(contentsOf: buffer[..<newlineIndex])
                return result
            }
            guard result.count + readCount <= limit else { return nil }
            result.append(contentsOf: buffer[..<readCount])
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32, timeoutSeconds: Double) -> Bool {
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

    private static func milliseconds(_ duration: Duration) -> Int64 {
        let components = duration.components
        return components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
    }
}

enum CLICommand: Equatable, Sendable {
    case help
    case version
    case simHelp
    case simList(bootedOnly: Bool, platform: String?, json: Bool)
    case simRun(device: String?, udid: String?, platform: String?, app: String?, bundleId: String?, json: Bool)
    case simScreenshot(out: String?, udid: String?, json: Bool)
    case simTap(x: Double, y: Double, udid: String?, json: Bool)
    case simSwipe(fromX: Double, fromY: Double, toX: Double, toY: Double, duration: Double?, udid: String?, json: Bool)
    case simClose(shutdown: Bool, json: Bool)

    struct ParseError: Error, Equatable, Sendable {
        let message: String
        let usage: String
    }

    static let versionString = "corta 1"

    static let rootHelp = """
        usage: corta sim <command> [options]

        Control Corta's built-in iOS Simulator & Android Emulator sidebar from inside a Corta terminal.

        Commands:
          sim list          List available iOS Simulator and Android Emulator devices
          sim run           Open the sidebar, boot a simulator/emulator, and optionally install/launch an app
          sim screenshot    Capture the simulator screen as a PNG file
          sim tap           Tap at normalized (0...1) or pixel coordinates
          sim swipe         Swipe between normalized (0...1) or pixel coordinates
          sim close         Close the simulator sidebar (optionally shut down the device)

        Run 'corta sim --help' for command options.
        """

    static let simHelpText = """
        usage: corta sim <command> [options]

        Commands:
          list [--booted] [--platform ios|android|all] [--json]
              List available iOS Simulator and Android Emulator devices.

          run [--device <name>] [--udid <udid>] [--platform ios|android] [--app <path>] [--bundle-id <id>] [--json]
              Open Corta's simulator sidebar, boot the selected device, and
              optionally install and launch a .app bundle (iOS) or .apk (Android).

          screenshot [--out <path>] [--udid <udid>] [--json]
              Capture the current simulator screen to a PNG file. When --out is
              omitted, Corta writes to a unique file inside its private temporary
              directory (cleaned up when disabled or when Corta quits).

          tap --x <num> --y <num> [--udid <udid>] [--json]
              Send a tap gesture to the active simulator (0...1 normalized or pixels).

          swipe --from-x <num> --from-y <num> --to-x <num> --to-y <num> [--duration <sec>] [--udid <udid>] [--json]
              Send a swipe gesture to the active simulator (0...1 normalized or pixels).

          close [--shutdown] [--json]
              Close the simulator sidebar. Pass --shutdown to also shut down the
              active simulator device.

        Environment:
          CORTA_SOCKET      Local Unix domain socket path (set automatically by Corta)
          CORTA_IPC_TOKEN   Per-run authentication token (set automatically by Corta)
          CORTA_PANE_ID     Target terminal pane identifier (set automatically by Corta)
        """

    static func parse(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        guard let first = arguments.first else {
            return .success(.help)
        }
        switch first {
        case "--help", "-h", "help": return .success(.help)
        case "--version", "-v": return .success(.version)
        case "sim": return parseSim(Array(arguments.dropFirst()))
        default:
            return .failure(ParseError(message: "Unknown command '\(first)'.", usage: rootHelp))
        }
    }

    private static func parseSim(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        guard let subcommand = arguments.first else {
            return .success(.simHelp)
        }
        let rest = Array(arguments.dropFirst())
        switch subcommand {
        case "--help", "-h", "help": return .success(.simHelp)
        case "list": return parseSimList(rest)
        case "run": return parseSimRun(rest)
        case "screenshot": return parseSimScreenshot(rest)
        case "tap": return parseSimTap(rest)
        case "swipe": return parseSimSwipe(rest)
        case "close": return parseSimClose(rest)
        default:
            return .failure(ParseError(message: "Unknown sim subcommand '\(subcommand)'.", usage: simHelpText))
        }
    }

    private static func parseSimList(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        var bootedOnly = false
        var platform: String?
        var json = false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--booted":
                bootedOnly = true
                index += 1
            case "--json":
                json = true
                index += 1
            case "--platform":
                guard let value = value(at: index + 1, in: arguments)?.lowercased(),
                    ["ios", "android", "all"].contains(value)
                else {
                    return .failure(ParseError(
                        message: "Invalid value for '--platform'. Expected 'ios', 'android', or 'all'.",
                        usage: simHelpText))
                }
                platform = value
                index += 2
            case "--help", "-h":
                return .success(.simHelp)
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim list'.", usage: simHelpText))
            }
        }
        return .success(.simList(bootedOnly: bootedOnly, platform: platform, json: json))
    }

    private static func parseSimRun(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        var device: String?
        var udid: String?
        var platform: String?
        var app: String?
        var bundleId: String?
        var json = false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--help", "-h": return .success(.simHelp)
            case "--json":
                json = true
                index += 1
            case "--platform":
                guard let value = value(at: index + 1, in: arguments)?.lowercased(),
                    ["ios", "android"].contains(value)
                else {
                    return .failure(ParseError(
                        message: "Invalid value for '--platform'. Expected 'ios' or 'android'.",
                        usage: simHelpText))
                }
                platform = value
                index += 2
            case "--device":
                guard let value = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--device'.", usage: simHelpText))
                }
                device = value
                index += 2
            case "--udid":
                guard let value = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--udid'.", usage: simHelpText))
                }
                udid = value
                index += 2
            case "--app":
                guard let value = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--app'.", usage: simHelpText))
                }
                app = value
                index += 2
            case "--bundle-id":
                guard let value = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--bundle-id'.", usage: simHelpText))
                }
                bundleId = value
                index += 2
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim run'.", usage: simHelpText))
            }
        }
        return .success(.simRun(device: device, udid: udid, platform: platform, app: app, bundleId: bundleId, json: json))
    }

    private static func parseSimScreenshot(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        var out: String?
        var udid: String?
        var json = false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--help", "-h": return .success(.simHelp)
            case "--json":
                json = true
                index += 1
            case "--out":
                guard let value = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--out'.", usage: simHelpText))
                }
                out = value
                index += 2
            case "--udid":
                guard let value = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--udid'.", usage: simHelpText))
                }
                udid = value
                index += 2
            default:
                return .failure(
                    ParseError(message: "Unknown option '\(arg)' for 'sim screenshot'.", usage: simHelpText))
            }
        }
        return .success(.simScreenshot(out: out, udid: udid, json: json))
    }

    private static func parseSimTap(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        var x: Double?
        var y: Double?
        var udid: String?
        var json = false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--help", "-h": return .success(.simHelp)
            case "--json": json = true; index += 1
            case "--x":
                guard let raw = value(at: index + 1, in: arguments), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--x'.", usage: simHelpText))
                }
                x = num; index += 2
            case "--y":
                guard let raw = value(at: index + 1, in: arguments), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--y'.", usage: simHelpText))
                }
                y = num; index += 2
            case "--udid":
                guard let raw = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--udid'.", usage: simHelpText))
                }
                udid = raw; index += 2
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim tap'.", usage: simHelpText))
            }
        }
        guard let x, let y else {
            return .failure(ParseError(message: "'sim tap' requires both '--x' and '--y'.", usage: simHelpText))
        }
        return .success(.simTap(x: x, y: y, udid: udid, json: json))
    }

    private static func parseSimSwipe(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        var fromX: Double?
        var fromY: Double?
        var toX: Double?
        var toY: Double?
        var duration: Double?
        var udid: String?
        var json = false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--help", "-h": return .success(.simHelp)
            case "--json": json = true; index += 1
            case "--from-x":
                guard let raw = value(at: index + 1, in: arguments), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--from-x'.", usage: simHelpText))
                }
                fromX = num; index += 2
            case "--from-y":
                guard let raw = value(at: index + 1, in: arguments), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--from-y'.", usage: simHelpText))
                }
                fromY = num; index += 2
            case "--to-x":
                guard let raw = value(at: index + 1, in: arguments), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--to-x'.", usage: simHelpText))
                }
                toX = num; index += 2
            case "--to-y":
                guard let raw = value(at: index + 1, in: arguments), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--to-y'.", usage: simHelpText))
                }
                toY = num; index += 2
            case "--duration":
                guard let raw = value(at: index + 1, in: arguments), let num = Double(raw), num > 0 else {
                    return .failure(ParseError(message: "Invalid or missing number for '--duration'.", usage: simHelpText))
                }
                duration = num; index += 2
            case "--udid":
                guard let raw = value(at: index + 1, in: arguments) else {
                    return .failure(ParseError(message: "Missing value for '--udid'.", usage: simHelpText))
                }
                udid = raw; index += 2
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim swipe'.", usage: simHelpText))
            }
        }
        guard let fromX, let fromY, let toX, let toY else {
            return .failure(ParseError(
                message: "'sim swipe' requires '--from-x', '--from-y', '--to-x', and '--to-y'.",
                usage: simHelpText))
        }
        return .success(.simSwipe(fromX: fromX, fromY: fromY, toX: toX, toY: toY, duration: duration, udid: udid, json: json))
    }

    private static func parseSimClose(_ arguments: [String]) -> Result<CLICommand, ParseError> {
        var shutdown = false
        var json = false
        for arg in arguments {
            switch arg {
            case "--help", "-h": return .success(.simHelp)
            case "--shutdown": shutdown = true
            case "--json": json = true
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim close'.", usage: simHelpText))
            }
        }
        return .success(.simClose(shutdown: shutdown, json: json))
    }

    private static func value(at index: Int, in arguments: [String]) -> String? {
        guard index < arguments.count else { return nil }
        let candidate = arguments[index]
        guard !candidate.isEmpty else { return nil }
        return candidate
    }
}

enum CLITableFormatter {
    private static let maxDeviceWidth = 40

    static func formatDevices(_ devices: [CLIDevice], bootedOnly: Bool, color: Bool) -> String {
        let filtered = bootedOnly ? devices.filter { $0.state == "Booted" } : devices
        guard !filtered.isEmpty else {
            return bootedOnly
                ? "No booted simulator or emulator devices."
                : "No available simulator or emulator devices found."
        }

        let displayNames = filtered.map { truncate($0.name, maxWidth: maxDeviceWidth) }
        let platformLabels = filtered.map { $0.platform == "android" ? "Android" : "iOS" }
        let platformWidth = max(displayWidth("PLATFORM"), platformLabels.map(displayWidth).max() ?? 0)
        let nameWidth = max(displayWidth("DEVICE"), displayNames.map(displayWidth).max() ?? 0)
        let runtimeWidth = max(displayWidth("RUNTIME"), filtered.map { displayWidth($0.runtime) }.max() ?? 0)
        let stateLabels = filtered.map { device -> String in
            if color {
                return device.state == "Booted" ? "● Booted" : "○ \(device.state)"
            }
            return device.state
        }
        let stateWidth = max(displayWidth("STATE"), stateLabels.map(displayWidth).max() ?? 0)

        let dim = color ? "\u{1B}[2m" : ""
        let bold = color ? "\u{1B}[1m" : ""
        let green = color ? "\u{1B}[32m" : ""
        let reset = color ? "\u{1B}[0m" : ""

        var lines: [String] = []
        let header = [
            pad("PLATFORM", to: platformWidth),
            pad("DEVICE", to: nameWidth),
            pad("RUNTIME", to: runtimeWidth),
            pad("STATE", to: stateWidth),
            "UDID",
        ].joined(separator: "  ")
        lines.append("\(dim)\(bold)\(header)\(reset)")

        for index in filtered.indices {
            let device = filtered[index]
            let platformCell = pad(platformLabels[index], to: platformWidth)
            let nameCell = pad(displayNames[index], to: nameWidth)
            let runtimeCell = pad(device.runtime, to: runtimeWidth)
            let plainState = pad(stateLabels[index], to: stateWidth)
            let styledState: String
            if color {
                styledState = device.state == "Booted"
                    ? "\(green)\(plainState)\(reset)"
                    : "\(dim)\(plainState)\(reset)"
            } else {
                styledState = plainState
            }
            let udidCell = color ? "\(dim)\(device.udid)\(reset)" : device.udid
            lines.append("\(platformCell)  \(nameCell)  \(runtimeCell)  \(styledState)  \(udidCell)")
        }

        if color {
            let bootedCount = devices.filter { $0.state == "Booted" }.count
            let summary = bootedOnly
                ? "\(filtered.count) booted"
                : "\(filtered.count) devices (\(bootedCount) booted)"
            lines.append("")
            lines.append("\(dim)\(summary)\(reset)")
        }
        return lines.joined(separator: "\n")
    }

    static func displayWidth(_ text: String) -> Int {
        text.reduce(0) { $0 + characterDisplayWidth($1) }
    }

    private static func truncate(_ text: String, maxWidth: Int) -> String {
        guard displayWidth(text) > maxWidth else { return text }
        var result = ""
        var width = 0
        for char in text {
            let w = characterDisplayWidth(char)
            if width + w > maxWidth - 1 { break }
            result.append(char)
            width += w
        }
        return result + "…"
    }

    private static func pad(_ text: String, to targetWidth: Int) -> String {
        let current = displayWidth(text)
        guard current < targetWidth else { return text }
        return text + String(repeating: " ", count: targetWidth - current)
    }

    private static func characterDisplayWidth(_ char: Character) -> Int {
        guard let first = char.unicodeScalars.first else { return 0 }
        let scalars = char.unicodeScalars
        // Emoji presentation sequences occupy 2 terminal columns.
        if scalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x200D }) {
            return 2
        }
        let v = first.value
        if v == 0 || (0x0300...0x036F).contains(v) || (0xFE00...0xFE0F).contains(v)
            || (0x200B...0x200F).contains(v) || (0x202A...0x202E).contains(v)
        {
            return 0
        }
        if isWideScalar(v) { return 2 }
        return 1
    }

    private static func isWideScalar(_ v: UInt32) -> Bool {
        (0x1100...0x115F).contains(v)       // Hangul Jamo
            || (0x2E80...0x303E).contains(v) // CJK Radicals, Kangxi, Symbols
            || (0x3040...0x33FF).contains(v) // Kana, Bopomofo, Hangul Compat, CJK
            || (0x3400...0x4DBF).contains(v) // CJK Extension A
            || (0x4E00...0x9FFF).contains(v) // CJK Unified Ideographs
            || (0xA000...0xA4CF).contains(v) // Yi
            || (0xAC00...0xD7A3).contains(v) // Hangul Syllables
            || (0xF900...0xFAFF).contains(v) // CJK Compatibility Ideographs
            || (0xFE10...0xFE19).contains(v) // Vertical forms
            || (0xFE30...0xFE6F).contains(v) // CJK Compatibility Forms
            || (0xFF00...0xFF60).contains(v) // Fullwidth Forms
            || (0xFFE0...0xFFE6).contains(v) // Fullwidth Signs
            || (0x1F300...0x1FAFF).contains(v) // Emoji
            || (0x20000...0x3FFFD).contains(v) // CJK Extensions B–I
    }
}
