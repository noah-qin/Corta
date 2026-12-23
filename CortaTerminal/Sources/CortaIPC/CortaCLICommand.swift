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

/// Pure argument parser for the bundled `corta` CLI executable.
public enum CortaCLICommand: Equatable, Sendable {
    case help
    case version
    case simHelp
    case simList(bootedOnly: Bool, platform: String?, json: Bool)
    case simRun(device: String?, udid: String?, platform: String?, app: String?, bundleId: String?, json: Bool)
    case simScreenshot(out: String?, udid: String?, json: Bool)
    case simTap(x: Double, y: Double, udid: String?, json: Bool)
    case simSwipe(fromX: Double, fromY: Double, toX: Double, toY: Double, duration: Double?, udid: String?, json: Bool)
    case simClose(shutdown: Bool, json: Bool)

    public struct ParseError: Error, Equatable, Sendable {
        public let message: String
        public let usage: String

        public init(message: String, usage: String) {
            self.message = message
            self.usage = usage
        }
    }

    public static let versionString = "corta 1"

    public static let rootHelp = """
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

    public static let simHelpText = """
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

    public static func parse(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
        guard let first = arguments.first else {
            return .success(.help)
        }
        switch first {
        case "--help", "-h", "help":
            return .success(.help)
        case "--version", "-v":
            return .success(.version)
        case "sim":
            return parseSim(Array(arguments.dropFirst()))
        default:
            return .failure(ParseError(message: "Unknown command '\(first)'.", usage: rootHelp))
        }
    }

    private static func parseSim(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
        guard let subcommand = arguments.first else {
            return .success(.simHelp)
        }
        let rest = Array(arguments.dropFirst())
        switch subcommand {
        case "--help", "-h", "help":
            return .success(.simHelp)
        case "list":
            return parseSimList(rest)
        case "run":
            return parseSimRun(rest)
        case "screenshot":
            return parseSimScreenshot(rest)
        case "tap":
            return parseSimTap(rest)
        case "swipe":
            return parseSimSwipe(rest)
        case "close":
            return parseSimClose(rest)
        default:
            return .failure(ParseError(message: "Unknown sim subcommand '\(subcommand)'.", usage: simHelpText))
        }
    }

    private static func parseSimList(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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
                guard let value = value(at: index + 1, in: arguments, flag: arg)?.lowercased(),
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

    private static func parseSimRun(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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
            case "--help", "-h":
                return .success(.simHelp)
            case "--json":
                json = true
                index += 1
            case "--platform":
                guard let value = value(at: index + 1, in: arguments, flag: arg)?.lowercased(),
                    ["ios", "android"].contains(value)
                else {
                    return .failure(ParseError(
                        message: "Invalid value for '--platform'. Expected 'ios' or 'android'.",
                        usage: simHelpText))
                }
                platform = value
                index += 2
            case "--device":
                guard let value = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing value for '--device'.", usage: simHelpText))
                }
                device = value
                index += 2
            case "--udid":
                guard let value = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing value for '--udid'.", usage: simHelpText))
                }
                udid = value
                index += 2
            case "--app":
                guard let value = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing value for '--app'.", usage: simHelpText))
                }
                app = value
                index += 2
            case "--bundle-id":
                guard let value = value(at: index + 1, in: arguments, flag: arg) else {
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

    private static func parseSimScreenshot(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
        var out: String?
        var udid: String?
        var json = false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--help", "-h":
                return .success(.simHelp)
            case "--json":
                json = true
                index += 1
            case "--out":
                guard let value = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing value for '--out'.", usage: simHelpText))
                }
                out = value
                index += 2
            case "--udid":
                guard let value = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing value for '--udid'.", usage: simHelpText))
                }
                udid = value
                index += 2
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim screenshot'.", usage: simHelpText))
            }
        }
        return .success(.simScreenshot(out: out, udid: udid, json: json))
    }

    private static func parseSimTap(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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
                guard let raw = value(at: index + 1, in: arguments, flag: arg), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--x'.", usage: simHelpText))
                }
                x = num; index += 2
            case "--y":
                guard let raw = value(at: index + 1, in: arguments, flag: arg), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--y'.", usage: simHelpText))
                }
                y = num; index += 2
            case "--udid":
                guard let raw = value(at: index + 1, in: arguments, flag: arg) else {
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

    private static func parseSimSwipe(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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
                guard let raw = value(at: index + 1, in: arguments, flag: arg), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--from-x'.", usage: simHelpText))
                }
                fromX = num; index += 2
            case "--from-y":
                guard let raw = value(at: index + 1, in: arguments, flag: arg), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--from-y'.", usage: simHelpText))
                }
                fromY = num; index += 2
            case "--to-x":
                guard let raw = value(at: index + 1, in: arguments, flag: arg), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--to-x'.", usage: simHelpText))
                }
                toX = num; index += 2
            case "--to-y":
                guard let raw = value(at: index + 1, in: arguments, flag: arg), let num = Double(raw) else {
                    return .failure(ParseError(message: "Invalid or missing number for '--to-y'.", usage: simHelpText))
                }
                toY = num; index += 2
            case "--duration":
                guard let raw = value(at: index + 1, in: arguments, flag: arg), let num = Double(raw), num > 0 else {
                    return .failure(ParseError(message: "Invalid or missing number for '--duration'.", usage: simHelpText))
                }
                duration = num; index += 2
            case "--udid":
                guard let raw = value(at: index + 1, in: arguments, flag: arg) else {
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

    private static func parseSimClose(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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

    private static func value(at index: Int, in arguments: [String], flag: String) -> String? {
        guard index < arguments.count else { return nil }
        let candidate = arguments[index]
        guard !candidate.isEmpty else { return nil }
        return candidate
    }
}

/// Terminal column-width calculation used to verify aligned CLI tables.
public enum CortaCLITableLayout {
    public static func displayWidth(_ text: String) -> Int {
        text.reduce(0) { $0 + characterDisplayWidth($1) }
    }

    public static func pad(_ text: String, to targetWidth: Int) -> String {
        let current = displayWidth(text)
        guard current < targetWidth else { return text }
        return text + String(repeating: " ", count: targetWidth - current)
    }

    private static func characterDisplayWidth(_ char: Character) -> Int {
        guard let first = char.unicodeScalars.first else { return 0 }
        let scalars = char.unicodeScalars
        if scalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x200D }) { return 2 }
        let v = first.value
        if v == 0 || (0x0300...0x036F).contains(v) || (0xFE00...0xFE0F).contains(v)
            || (0x200B...0x200F).contains(v) || (0x202A...0x202E).contains(v)
        {
            return 0
        }
        if (0x1100...0x115F).contains(v)
            || (0x2E80...0x303E).contains(v)
            || (0x3040...0x33FF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x4E00...0x9FFF).contains(v)
            || (0xA000...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE19).contains(v)
            || (0xFE30...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F300...0x1FAFF).contains(v)
            || (0x20000...0x3FFFD).contains(v)
        {
            return 2
        }
        return 1
    }
}
