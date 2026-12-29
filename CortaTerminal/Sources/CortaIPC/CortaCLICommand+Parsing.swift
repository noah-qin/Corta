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

extension CortaCLICommand {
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
        if let index = rest.firstIndex(where: { ["--expect-udid", "--selection-epoch"].contains($0) }) {
            return parseSelectionGuard(subcommand, arguments: rest, index: index)
        }
        if ["tap", "swipe", "close"].contains(subcommand),
            let index = rest.firstIndex(of: subcommand == "close" ? "--udid" : "--units")
        {
            guard rest.indices.contains(index + 1), !rest[index + 1].hasPrefix("--") else {
                return .failure(ParseError(message: "Missing option value.", usage: simHelpText))
            }
            let value = rest[index + 1]
            var remaining = rest
            remaining.removeSubrange(index...index + 1)
            guard !remaining.contains(rest[index]), !value.isEmpty,
                subcommand == "close" || ["px", "normalized"].contains(value)
            else { return .failure(ParseError(message: "Invalid option value.", usage: simHelpText)) }
            return parseSim([subcommand] + remaining).flatMap { command in
                applying(value, to: command)
            }
        }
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
            if let action = CortaIPCAction(rawValue: "sim." + subcommand) {
                return parseOperation(action, rest)
            }
            return .failure(ParseError(message: "Unknown sim subcommand '\(subcommand)'.", usage: simHelpText))
        }
    }

    private static func parseSelectionGuard(
        _ subcommand: String, arguments: [String], index: Int
    ) -> Result<CortaCLICommand, ParseError> {
        var rest = arguments
        let option = rest[index]
        let error = ParseError(message: "Invalid selection guard.", usage: simHelpText)
        guard rest.indices.contains(index + 1), !rest[index + 1].hasPrefix("--"), !rest[index + 1].isEmpty else {
            return .failure(error)
        }
        let value = rest[index + 1]
        rest.removeSubrange(index...index + 1)
        guard !rest.contains(option) else { return .failure(error) }
        return parseSim([subcommand] + rest).flatMap { command in
            guard case let .operation(action, original, json) = command.asOperation else { return .failure(error) }
            var params = original
            if option == "--expect-udid" {
                params.expectedUDID = value
            } else if let epoch = UInt64(value) {
                params.selectionEpoch = epoch
            } else {
                return .failure(error)
            }
            return .success(.operation(action, params, json: json))
        }
    }

    private var asOperation: Self {
        switch self {
        case let .simRun(name, id, platform, app, bundle, json):
            .operation(.simRun, .init(device: name, udid: id, app: app, bundleId: bundle,
                                      platform: platform), json: json)
        case let .simScreenshot(path, id, json):
            .operation(.simScreenshot, .init(udid: id, out: path), json: json)
        case let .simTap(x, y, id, json):
            .operation(.simTap, .init(udid: id, x: x, y: y), json: json)
        case let .simSwipe(x, y, endX, endY, duration, id, json):
            .operation(.simSwipe, .init(udid: id, fromX: x, fromY: y, toX: endX, toY: endY, duration: duration),
                       json: json)
        case let .simClose(shutdown, json):
            .operation(.simClose, .init(shutdown: shutdown), json: json)
        default: self
        }
    }

    private static func applying(_ value: String, to command: Self) -> Result<Self, ParseError> {
        let action: CortaIPCAction
        var params: CortaIPCParams
        let json: Bool
        switch command {
        case let .simTap(x, y, udid, wantsJSON):
            action = .simTap
            params = CortaIPCParams(udid: udid, x: x, y: y)
            json = wantsJSON
        case let .simSwipe(x, y, endX, endY, duration, udid, wantsJSON):
            action = .simSwipe
            params = CortaIPCParams(
                udid: udid, fromX: x, fromY: y, toX: endX, toY: endY, duration: duration)
            json = wantsJSON
        case let .simClose(shutdown, wantsJSON):
            return .success(.operation(.simClose, CortaIPCParams(udid: value, shutdown: shutdown),
                json: wantsJSON))
        default: return .success(command)
        }
        params.units = value
        return .success(.operation(action, params, json: json))
    }

    private static func parseOperation(_ action: CortaIPCAction, _ arguments: [String]) -> Result<Self, ParseError> {
        let usageError = ParseError(message: "Invalid arguments for \(action.rawValue).", usage: simHelpText)
        var params = CortaIPCParams()
        var json = false
        var args = arguments[...]
        let queries: [CortaIPCAction] = [.simFind, .simAssert, .simWait]
        var seen = Set<String>()
        while let arg = args.popFirst() {
            guard seen.insert(arg).inserted else { return .failure(usageError) }
            if arg == "--help" || arg == "-h" { return .success(.simHelp) }
            if arg == "--json" { json = true; continue }
            if !arg.hasPrefix("--") {
                guard params.operation == nil else { return .failure(usageError) }
                params.operation = arg
                continue
            }
            guard let value = args.popFirst(), !value.hasPrefix("--"), !value.isEmpty else {
                return .failure(usageError)
            }
            switch arg {
            case "--udid": params.udid = value
            case "--x", "--y":
                guard action == .simPinch, let number = Double(value), (0.1...0.9).contains(number) else {
                    return .failure(usageError)
                }
                if arg == "--x" { params.x = number } else { params.y = number }
            case "--bundle-id" where action == .simLaunch || action == .simWait: params.bundleId = value
            case "--text" where queries.contains(action): params.text = value
            case "--id" where queries.contains(action): params.selector = value
            case "--out" where action == .simRecord: params.out = value
            case "--timeout" where action == .simWait:
                guard let number = Double(value), (1...120).contains(number) else { return .failure(usageError) }
                params.timeout = number
            default: return .failure(usageError)
            }
        }
        return validatedOperation(action, params, json: json, usageError: usageError)
    }

    private static func validatedOperation(
        _ action: CortaIPCAction, _ params: CortaIPCParams, json: Bool, usageError: ParseError
    ) -> Result<Self, ParseError> {
        var params = params
        let value = params.operation ?? ""
        switch action {
        case .simText:
            guard !value.isEmpty, value.utf8.count <= 4096 else { return .failure(usageError) }
            params.text = value
            params.operation = nil
        case .simKey:
            guard ["enter", "delete", "tab", "escape", "left", "right", "up", "down"].contains(value) else {
                return .failure(usageError)
            }
            params.key = value
            params.operation = nil
        case .simPinch:
            guard ["in", "out"].contains(value), (params.x == nil) == (params.y == nil) else {
                return .failure(usageError)
            }
        case .simHinge:
            guard let angle = Int(value), (0...180).contains(angle) else { return .failure(usageError) }
        case .simRotate:
            guard ["left", "right"].contains(value) else { return .failure(usageError) }
        case .simRecord:
            guard ["start", "stop", "status", "retry"].contains(value),
                params.out == nil || ["start", "retry"].contains(value) else { return .failure(usageError) }
        default:
            guard params.operation == nil, action != .simLaunch || params.bundleId != nil,
                ![.simFind, .simAssert].contains(action) || params.text != nil || params.selector != nil
            else { return .failure(usageError) }
        }
        return .success(.operation(action, params, json: json))
    }
}

extension CortaCLICommand {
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
        var seen = Set<String>()
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            guard arg == "--json" || seen.insert(arg).inserted else {
                return .failure(ParseError(message: "Duplicate option '\(arg)'.", usage: simHelpText))
            }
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
            case "--device", "--udid", "--app", "--bundle-id":
                guard let value = value(at: index + 1, in: arguments, flag: arg) else {
                    let message = "Missing value for '\(arg)'."
                    return .failure(ParseError(message: message, usage: simHelpText))
                }
                switch arg {
                case "--device": device = value
                case "--udid": udid = value
                case "--app": app = value
                default: bundleId = value
                }
                index += 2
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim run'.", usage: simHelpText))
            }
        }
        return .success(.simRun(device: device,
            udid: udid, platform: platform, app: app, bundleId: bundleId, json: json))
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
                guard udid == nil, let value = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing or duplicate '--udid'.", usage: simHelpText))
                }
                udid = value
                index += 2
            default:
                return .failure(ParseError(message: "Unknown option '\(arg)' for 'sim screenshot'.",
                    usage: simHelpText))
            }
        }
        return .success(.simScreenshot(out: out, udid: udid, json: json))
    }
}
