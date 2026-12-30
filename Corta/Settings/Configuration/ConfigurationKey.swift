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

/// One scalar line of the config file, `name = value`, declared once: how a
/// value reads into a `Configuration` and how the configuration writes it
/// back. `Configuration.parse` and `serialized` both walk
/// `Configuration.scalarSections`, so a key's name, parsing and spelling
/// cannot drift apart.
nonisolated struct ConfigurationKey: Sendable {
    let name: String
    /// False when the value does not parse: the line then survives verbatim
    /// for the user to fix (`Configuration.serialized(preserving:)`).
    let read: @Sendable (inout Configuration, String) -> Bool
    let write: @Sendable (Configuration) -> String

    typealias Path<Value> = WritableKeyPath<Configuration, Value> & Sendable

    static func flag(_ name: String, _ path: Path<Bool>) -> Self {
        Self(
            name: name,
            read: { configuration, value in
                guard let parsed = parseBool(value) else { return false }
                configuration[keyPath: path] = parsed
                return true
            },
            write: { String($0[keyPath: path]) })
    }

    static func choice<Value: RawRepresentable & Sendable>(_ name: String, _ path: Path<Value>) -> Self
    where Value.RawValue == String {
        Self(
            name: name,
            read: { configuration, value in
                guard let parsed = Value(rawValue: value) else { return false }
                configuration[keyPath: path] = parsed
                return true
            },
            write: { $0[keyPath: path].rawValue })
    }

    /// A parseable out-of-range value is clamped and rewritten canonically:
    /// every unbounded input needs a cap (`SECURITY.md` §3).
    static func integer(_ name: String, _ path: Path<Int>, in range: ClosedRange<Int>) -> Self {
        Self(
            name: name,
            read: { configuration, value in
                guard let parsed = Int(value) else { return false }
                configuration[keyPath: path] = range.clamped(parsed)
                return true
            },
            write: { String($0[keyPath: path]) })
    }

    static func number(_ name: String, _ path: Path<Double>, in range: ClosedRange<Double>) -> Self {
        Self(
            name: name,
            read: { configuration, value in
                guard let parsed = Double(value) else { return false }
                configuration[keyPath: path] = range.clamped(parsed)
                return true
            },
            write: { number($0[keyPath: path]) })
    }

    /// A `#rrggbb` (or any spelling `Theme.color` takes), written back
    /// canonically; empty means "the default".
    static func color(_ name: String, _ path: Path<String>) -> Self {
        Self(
            name: name,
            read: { configuration, value in
                guard let color = value.isEmpty ? "" : Theme.color(value).map(Theme.hex) else { return false }
                configuration[keyPath: path] = color
                return true
            },
            write: { $0[keyPath: path] })
    }

    static func parseBool(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }

    /// A whole number without its `.0`, as a person writes it.
    static func number(_ value: Double) -> String {
        Int(exactly: value).map(String.init) ?? String(value)
    }
}

nonisolated extension Configuration {
    static let fontSizeRange: ClosedRange<Double> = 10...24
    static let lineSpacingRange: ClosedRange<Double> = 1.0...1.4
    /// The settings page's step, and the grid the file's value snaps to.
    static let lineSpacingStep = 0.02

    /// Clamped and on the 0.02 grid. 59 / 50 is 1.18 exactly as written;
    /// 59 * 0.02 is 1.1800000000000002.
    static func snappedLineSpacing(_ value: Double) -> Double {
        let spacing = lineSpacingRange.clamped(value)
        let scale = 1 / lineSpacingStep
        let lower = (spacing * scale).rounded(.down)
        // Compare in the input scale: 1.17 / 0.02 falls just below 58.5.
        // A parsed midpoint rounds up, while its nextDown still rounds down.
        let midpoint = (lower + 0.5) / scale
        return (spacing < midpoint ? lower : lower + 1) / scale
    }
    static let columnsRange = 20...500
    static let rowsRange = 5...300
    static let scrollbackLinesRange = 0...100_000
    static let commandHistoryLimitRange = 0...10_000
    /// The settings page's bound. The file itself takes any value from 1.
    static let notificationThresholdRange: ClosedRange<Double> = 1...86_400

    /// The scalar keys in the order `serialized` writes them, under the
    /// comment that heads each group.
    static let scalarSections: [(heading: String, keys: [ConfigurationKey])] = [
        ("# Appearance", [
            ConfigurationKey(
                name: "theme",
                // Resolved at use: a custom theme may be defined further down.
                read: { configuration, value in
                    guard let choice = Configuration.themeChoice(value) else { return false }
                    configuration.theme = choice.light
                    configuration.darkTheme = choice.dark
                    return true
                },
                write: { $0.themeChoice }),
            .choice("app-language", \.appLanguage),
            .choice("appearance", \.appearance),
            .choice("input-source-indicator", \.inputSourceIndicator),
            .choice("input-source-indicator-position", \.inputSourceIndicatorPosition),
            .color("input-source-direct-color", \.inputSourceDirectColor),
            .color("input-source-ime-color", \.inputSourceIMEColor),
            .flag("status-bar", \.statusBar),
            ConfigurationKey(
                name: "status-items",
                read: { configuration, value in
                    let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    let items = names.compactMap(SystemMetrics.Item.init(rawValue:))
                    guard items.count == names.count else { return false }
                    configuration.statusItems = Set(items)
                    return true
                },
                write: { configuration in
                    SystemMetrics.Item.allCases.filter { configuration.statusItems.contains($0) }
                        .map(\.rawValue).joined(separator: ",")
                }),
            ConfigurationKey(
                name: "status-network-interface",
                read: { configuration, value in
                    guard !value.isEmpty, value.count < 32,
                        value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
                    else { return false }
                    configuration.statusNetworkInterface = value
                    return true
                },
                write: { $0.statusNetworkInterface }),
            .choice("cursor-shape", \.cursorShape),
            .flag("cursor-blink", \.cursorBlink),
            ConfigurationKey(
                name: "font-family",
                // Kept as written: whether the family is installed and fits
                // the grid is decided where the font is built (D12), so a
                // family installed after this read still takes.
                read: { configuration, value in
                    configuration.fontFamily = value.isEmpty ? Configuration.systemFontFamily : value
                    return true
                },
                write: { $0.fontFamily }),
            ConfigurationKey(
                name: "font-family-cjk",
                // Kept as written, like `font-family`: one not installed, or
                // with no CJK, is skipped where the cascade is built.
                read: { configuration, value in
                    configuration.cjkFontFamily = value.isEmpty ? Configuration.automaticCJKFontFamily : value
                    return true
                },
                write: { $0.cjkFontFamily }),
            // The ⌘+/⌘− clamp, in whole points.
            ConfigurationKey(
                name: "font-size",
                read: { configuration, value in
                    guard let parsed = Double(value) else { return false }
                    configuration.fontSize = fontSizeRange.clamped(parsed.rounded())
                    return true
                },
                write: { ConfigurationKey.number($0.fontSize) }),
            .choice("font-weight", \.fontWeight),
            ConfigurationKey(
                name: "line-spacing",
                read: { configuration, value in
                    guard let parsed = Double(value) else { return false }
                    configuration.lineSpacing = snappedLineSpacing(parsed)
                    return true
                },
                write: { ConfigurationKey.number($0.lineSpacing) }),
            .flag("font-fallback", \.fontFallback),
            .choice("emoji-rendering", \.emojiRendering),
        ]),
        ("# Terminal", [
            .integer("columns", \.columns, in: columnsRange),
            .integer("rows", \.rows, in: rowsRange),
            .integer("scrollback-lines", \.scrollbackLines, in: scrollbackLinesRange),
            .choice("ambiguous-width", \.ambiguousWidth),
            .integer("command-history-limit", \.commandHistoryLimit, in: commandHistoryLimitRange),
            .choice("bell", \.bell),
            .flag("copy-on-select", \.copyOnSelect),
            .flag("copy-on-select-local-only", \.copyOnSelectLocalOnly),
            ConfigurationKey(
                name: "server-environments",
                read: { config, value in
                    guard let rules = ServerEnvironments(value) else { return false }
                    config.serverEnvironments = rules
                    return true
                },
                write: { $0.serverEnvironments.serialized }),
            .choice("paste-warning", \.pasteWarning),
            .choice("link-activation", \.linkActivation),
            .choice("mouse-override-modifier", \.mouseOverrideModifier),
            .flag("option-as-meta", \.optionAsMeta),
            .choice("left-option", \.leftOption),
            .choice("right-option", \.rightOption),
            .recallHotKey,
            .flag("search-case-sensitive", \.searchCaseSensitive),
            .flag("search-regex", \.searchRegex),
            ConfigurationKey(
                name: "open-file-command",
                // Validated when set, not at click time. A bare name would
                // resolve through a `PATH` the user's shell controls, not Corta.
                read: { configuration, value in
                    guard Configuration.isUsableOpenFileCommand(value) else { return false }
                    configuration.openFileCommand = value
                    return true
                },
                write: { $0.openFileCommand }),
            .flag("allow-clipboard-write", \.allowClipboardWrite),
            .flag("directory-history", \.directoryHistory),
            .flag("directory-completion", \.directoryCompletion),
            .flag("history-suggestions", \.historySuggestions),
            .flag("command-status-marks", \.commandStatusMarks),
            .flag("restore-windows", \.restoreWindows),
            .flag("restore-ssh-destinations", \.restoreSSHDestinations),
            .flag("confirm-close", \.confirmClose),
            .flag("auto-balance-panes", \.autoBalancePanes),
            .flag("focus-follows-mouse", \.focusFollowsMouse),
            .flag("best-fit-split", \.bestFitSplit),
            .flag("update-auto-check", \.updateAutoCheck),
            .flag("suggest-applications-folder", \.suggestApplicationsFolder),
            .flag("secure-keyboard-entry", \.secureKeyboardEntry),
            .choice("android-performance", \.androidPerformance),
            .flag("simulator-cli", \.simulatorCLI),
            .flag("simulator-cli-capture", \.simulatorCLICapture),
            .flag("simulator-cli-input", \.simulatorCLIInput),
            .flag("simulator-cli-install", \.simulatorCLIInstall),
            .flag("simulator-cli-shutdown", \.simulatorCLIShutdown),
        ]),

        ("# Notifications", [
            .flag("notify-from-programs", \.notifyFromPrograms),
            .flag("agent-status", \.agentStatus),
            ConfigurationKey(name: "agent-processes", read: { configuration, value in
                guard let names = Configuration.normalizedAgentProcesses(value) else { return false }
                configuration.agentProcesses = names
                return true
            }, write: { $0.agentProcesses }),
            .flag("notify-on-long-task", \.notifyOnLongTask),
            .number("notification-threshold", \.notificationThreshold, in: 1...Double.greatestFiniteMagnitude),
        ]),
    ]

    static let scalarKeys: [String: ConfigurationKey] = Dictionary(
        uniqueKeysWithValues: scalarSections.flatMap(\.keys).map { ($0.name, $0) })
}

nonisolated extension ClosedRange {
    /// `value`, or the bound nearest it when it falls outside.
    func clamped(_ value: Bound) -> Bound {
        Swift.min(upperBound, Swift.max(lowerBound, value))
    }
}

nonisolated extension Configuration {
    /// Before 1.8 every generated file wrote out the then-enabled default.
    /// The 1.8 writer always emits restore-ssh-destinations, including when
    /// false. A current save or a hand-written config can explicitly opt in.
    struct ProgramNotificationMigration {
        let generated: Bool
        private var hasRestoreSSHDestinations = false
        private var wroteEnabledDefault = false

        init(generated: Bool) { self.generated = generated }

        var shouldDisable: Bool { generated && !hasRestoreSSHDestinations && wroteEnabledDefault }

        mutating func observe(key: String, line: Substring) {
            switch key {
            case "restore-ssh-destinations": hasRestoreSSHDestinations = true
            case "notify-from-programs": wroteEnabledDefault = line == "notify-from-programs = true"
            default: break
            }
        }
    }

    static let agentProcessCountLimit = 32
    static let agentProcessNameByteLimit = 80
    /// macOS `proc_name` copies at most `2 * MAXCOMLEN` (32) UTF-8 bytes.
    static let macOSProcessNameByteLimit = 32

    enum AgentProcessesValidation: Equatable, Sendable {
        case valid(normalized: String, namesExceedingMacOSLimit: [String])
        case invalid

        var saveStatusMessage: String? {
            switch self {
            case .invalid:
                L10n.text("settings.status.agentProcesses")
            case .valid(_, let longNames) where !longNames.isEmpty:
                L10n.format("settings.status.agentProcessesLong", longNames.joined(separator: ", "))
            case .valid:
                nil
            }
        }
    }

    /// `agent-processes` in its stored spelling, or nil if it breaks the rule:
    /// at most 32 names of 80 bytes, none empty, no path, no control characters.
    static func normalizedAgentProcesses(_ value: String) -> String? {
        let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard names.count <= agentProcessCountLimit, names.allSatisfy({ name in
            !name.isEmpty && name.utf8.count <= agentProcessNameByteLimit && !name.contains("/")
                && !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        }) else { return nil }
        let normalized = names.joined(separator: ",")
        return commentStart(in: normalized) == nil ? normalized : nil
    }

    /// Validates without truncating and flags entries whose UTF-8 length
    /// exceeds macOS's 32-byte `proc_name` reporting limit.
    static func validateAgentProcesses(_ value: String) -> AgentProcessesValidation {
        guard let normalized = normalizedAgentProcesses(value) else { return .invalid }
        let longNames = normalized.split(separator: ",").map(String.init).filter {
            $0.utf8.count > macOSProcessNameByteLimit
        }
        return .valid(normalized: normalized, namesExceedingMacOSLimit: longNames)
    }
}
