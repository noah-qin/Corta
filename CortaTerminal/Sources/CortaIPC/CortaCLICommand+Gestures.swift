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
    static func parseSimTap(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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
                guard let raw = value(at: index + 1, in: arguments, flag: arg),
                      let num = Double(raw), num.isFinite, num >= 0 else {
                    return .failure(ParseError(message: "Invalid or missing number for '--x'.", usage: simHelpText))
                }
                x = num; index += 2
            case "--y":
                guard let raw = value(at: index + 1, in: arguments, flag: arg),
                      let num = Double(raw), num.isFinite, num >= 0 else {
                    return .failure(ParseError(message: "Invalid or missing number for '--y'.", usage: simHelpText))
                }
                y = num; index += 2
            case "--udid":
                guard udid == nil, let raw = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing or duplicate '--udid'.", usage: simHelpText))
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

    static func parseSimSwipe(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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
            case "--from-x", "--from-y", "--to-x", "--to-y", "--duration":
                guard let raw = value(at: index + 1, in: arguments, flag: arg),
                      let num = Double(raw), num.isFinite,
                      arg == "--duration" ? (0.05...5).contains(num) : num >= 0
                else {
                    let message = "Invalid or missing number for '\(arg)'."
                    return .failure(ParseError(message: message, usage: simHelpText))
                }
                switch arg {
                case "--from-x": fromX = num
                case "--from-y": fromY = num
                case "--to-x": toX = num
                case "--to-y": toY = num
                default: duration = num
                }
                index += 2
            case "--udid":
                guard udid == nil, let raw = value(at: index + 1, in: arguments, flag: arg) else {
                    return .failure(ParseError(message: "Missing or duplicate '--udid'.", usage: simHelpText))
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
        return .success(.simSwipe(fromX: fromX, fromY: fromY,
            toX: toX, toY: toY, duration: duration, udid: udid, json: json))
    }

    static func parseSimClose(_ arguments: [String]) -> Result<CortaCLICommand, ParseError> {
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

    static func value(at index: Int, in arguments: [String], flag: String) -> String? {
        guard index < arguments.count else { return nil }
        let candidate = arguments[index]
        guard !candidate.isEmpty, !candidate.hasPrefix("--") else { return nil }
        return candidate
    }
}
