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

/// Scalar controls use the spelling in Configuration.scalarSections as their ID.
enum Setting: String, CaseIterable {

    // general
    case appLanguage = "app-language"
    case columns
    case restoreWindows = "restore-windows"
    case restoreSSHDestinations = "restore-ssh-destinations"
    case confirmClose = "confirm-close"
    case autoBalancePanes = "auto-balance-panes"
    case bestFitSplit = "best-fit-split"
    case notifyOnLongTask = "notify-on-long-task"
    case notificationThreshold = "notification-threshold"
    case notifyFromPrograms = "notify-from-programs"
    case agentStatus = "agent-status"
    case agentProcesses = "agent-processes"
    case updateAutoCheck = "update-auto-check"
    case suggestApplicationsFolder = "suggest-applications-folder"
    case config

    // appearance
    case appearance
    case fontFamily = "font-family"
    case fontFamilyCJK = "font-family-cjk"
    case fontSize = "font-size"
    case fontWeight = "font-weight"
    case lineSpacing = "line-spacing"
    case fontFallback = "font-fallback"
    case emojiRendering = "emoji-rendering"
    case cursorShape = "cursor-shape"
    case cursorBlink = "cursor-blink"
    case statusBar = "status-bar"
    case host
    case statusItems = "status-items"
    case statusNetworkInterface = "status-network-interface"

    // themes
    case theme
    case darkTheme

    // terminal
    case scrollbackLines = "scrollback-lines"
    case commandHistoryLimit = "command-history-limit"
    case ambiguousWidth = "ambiguous-width"
    case bell
    case searchCaseSensitive = "search-case-sensitive"
    case searchRegex = "search-regex"
    case historySuggestions = "history-suggestions"
    case directoryCompletion = "directory-completion"
    case commandStatusMarks = "command-status-marks"
    case openFileCommand = "open-file-command"
    case shellIntegration

    // keyboardMouse
    case inputSourceIndicator = "input-source-indicator"
    case inputSourceIndicatorPosition = "input-source-indicator-position"
    case inputSourceDirectColor = "input-source-direct-color"
    case inputSourceIMEColor = "input-source-ime-color"
    case optionAsMeta = "option-as-meta"
    case leftOption = "left-option"
    case rightOption = "right-option"
    case recallHotKey = "recall-hotkey"
    case pasteWarning = "paste-warning"
    case linkActivation = "link-activation"
    case mouseOverrideModifier = "mouse-override-modifier"
    case copyOnSelect = "copy-on-select"
    case focusFollowsMouse = "focus-follows-mouse"

    // connections
    case ssh
    case serverEnvironments = "server-environments"
    case preset

    // workspaces
    case savedWorkspaces
    case remoteProjects

    // simulator
    case androidPerformance = "android-performance"
    case simulatorCLI = "simulator-cli"
    case simulatorCLICapture = "simulator-cli-capture"
    case simulatorCLIInput = "simulator-cli-input"
    case simulatorCLIInstall = "simulator-cli-install"
    case simulatorCLIShutdown = "simulator-cli-shutdown"
    case aiRules

    // privacy
    case allowClipboardWrite = "allow-clipboard-write"
    case secureKeyboardEntry = "secure-keyboard-entry"
    case directoryHistory = "directory-history"
    case clearHistory
    case recentHosts
    case droppedCopies
    case remoteCopies
    case copyOnSelectLocalOnly = "copy-on-select-local-only"

    var keys: [String] {
        switch self {
        case .columns: ["columns", "rows"]
        case .config, .host, .darkTheme, .shellIntegration, .ssh, .preset, .clearHistory,
             .recentHosts, .savedWorkspaces, .remoteProjects, .droppedCopies, .remoteCopies,
             .aiRules:
            []
        default: [rawValue]
        }
    }

    struct Details {
        let category: SettingsView.Category
        let title: String
        let aliases: [String]

        init(_ category: SettingsView.Category, _ title: String, _ aliases: String...) {
            self.category = category
            self.title = title
            self.aliases = aliases
        }
    }

    var details: Details {
        switch self {
        case .appLanguage: Details(.general, "settings.label.appLanguage")
        case .columns: Details(.general, "settings.label.newWindow", "settings.section.window")
        case .restoreWindows: Details(.general, "settings.label.restoreWindows")
        case .restoreSSHDestinations: Details(.general, "settings.label.restoreSSHDestinations")
        case .confirmClose: Details(.general, "settings.label.confirmClose", "settings.section.closing")
        case .autoBalancePanes: Details(.general, "settings.label.autoBalancePanes", "settings.section.panes")
        case .bestFitSplit: Details(.general, "settings.label.bestFitSplit")
        case .notifyOnLongTask:
            Details(
                .general,
                "settings.label.notifyOnLongTasks",
                "settings.section.notificationsAndAgents")
        case .notificationThreshold: Details(.general, "settings.label.longerThan")
        case .notifyFromPrograms: Details(.general, "settings.label.notifyFromPrograms")
        case .agentStatus: Details(.general, "settings.label.agentStatus")
        case .agentProcesses: Details(.general, "settings.label.agentProcesses")
        case .updateAutoCheck: Details(.general, "ui.update.auto", "ui.section.updates")
        case .suggestApplicationsFolder: Details(.general, "ui.update.applications")
        case .config: Details(.general, "settings.config.title", "settings.footer.reveal")
        case .appearance:
            Details(
                .appearance,
                "settings.section.colorScheme",
                "settings.appearance.followSystem",
                "settings.appearance.light",
                "settings.appearance.dark")
        case .fontFamily: Details(.appearance, "settings.label.font", "settings.section.font")
        case .fontFamilyCJK: Details(.appearance, "settings.label.cjkFont")
        case .fontSize:
            Details(
                .appearance,
                "settings.label.size",
                "settings.search.fontSize",
                "settings.search.textSize")
        case .fontWeight: Details(.appearance, "settings.label.fontWeight")
        case .lineSpacing: Details(.appearance, "settings.label.lineSpacing")
        case .fontFallback: Details(.appearance, "settings.label.fontFallback")
        case .emojiRendering: Details(.appearance, "settings.label.emojiRendering")
        case .cursorShape:
            Details(
                .appearance,
                "settings.section.cursor",
                "settings.cursor.block",
                "settings.cursor.bar",
                "settings.cursor.underline")
        case .cursorBlink: Details(.appearance, "settings.label.cursorBlink")
        case .statusBar: Details(.appearance, "status.enable", "status.settings")
        case .host: Details(.appearance, "status.details")
        case .statusItems: Details(.appearance, "settings.status.items")
        case .statusNetworkInterface: Details(.appearance, "status.interface")
        case .theme:
            Details(
                .themes,
                "settings.theme.lightMode",
                "settings.label.theme",
                "settings.theme.default",
                "settings.theme.builtIn",
                "settings.theme.custom",
                "theme.create",
                "theme.edit",
                "theme.editor",
                "settings.themes.baseColors",
                "settings.themes.ansiColors")
        case .darkTheme: Details(.themes, "settings.theme.darkMode")
        case .scrollbackLines: Details(.terminal, "settings.label.scrollback", "settings.section.output")
        case .commandHistoryLimit: Details(.terminal, "ui.history.commands")
        case .ambiguousWidth: Details(.terminal, "settings.label.ambiguousWidth")
        case .bell: Details(.terminal, "settings.label.bell")
        case .searchCaseSensitive: Details(.terminal, "ui.search.case", "ui.section.search")
        case .searchRegex: Details(.terminal, "ui.search.regex")
        case .historySuggestions: Details(.terminal, "settings.label.historySuggestions", "settings.section.shell")
        case .directoryCompletion: Details(.terminal, "settings.label.directoryCompletion")
        case .commandStatusMarks: Details(.terminal, "settings.label.commandStatusMarks")
        case .openFileCommand: Details(.terminal, "settings.label.openFileCommand")
        case .shellIntegration: Details(.terminal, "settings.label.shellIntegration")
        case .inputSourceIndicator:
            Details(
                .keyboardMouse,
                "inputSource.settings.display",
                "inputSource.settings.title")
        case .inputSourceIndicatorPosition: Details(.keyboardMouse, "inputSource.settings.position")
        case .inputSourceDirectColor: Details(.keyboardMouse, "inputSource.color.direct")
        case .inputSourceIMEColor: Details(.keyboardMouse, "inputSource.color.ime")
        case .optionAsMeta: Details(.keyboardMouse, "settings.label.optionAsMeta", "settings.section.keyboard")
        case .leftOption: Details(.keyboardMouse, "keyboard.leftOption")
        case .rightOption: Details(.keyboardMouse, "keyboard.rightOption")
        case .recallHotKey: Details(.keyboardMouse, "keyboard.recall")
        case .pasteWarning: Details(.keyboardMouse, "settings.label.pasteWarning")
        case .linkActivation: Details(.keyboardMouse, "settings.label.openLinksWith", "settings.section.mouse")
        case .mouseOverrideModifier: Details(.keyboardMouse, "ui.mouse.override")
        case .copyOnSelect: Details(.keyboardMouse, "settings.label.copyOnSelect")
        case .focusFollowsMouse: Details(.keyboardMouse, "settings.label.focusFollowsMouse")
        case .ssh: Details(.connections, "ui.ssh.title")
        case .serverEnvironments: Details(.connections, "environment.manage", "environment.instructions")
        case .preset:
            Details(
                .connections,
                "ui.presets.add",
                "ui.presets.title",
                "ui.presets.shell",
                "ui.presets.directory",
                "ui.presets.arguments",
                "ui.presets.environment")
        case .allowClipboardWrite:
            Details(
                .privacy,
                "settings.label.allowClipboardCopy",
                "settings.section.clipboard")
        case .secureKeyboardEntry: Details(.privacy, "command.secureKeyboardEntry")
        case .directoryHistory: Details(.privacy, "settings.label.directoryHistory", "settings.section.history")
        case .clearHistory: Details(.privacy, "settings.label.directoryHistoryClear")
        case .recentHosts: Details(.privacy, "settings.label.recentHosts")
        case .savedWorkspaces:
            Details(.workspaces, "workspace.savedLayouts", "workspace.group", "workspace.newAction")
        case .remoteProjects:
            Details(.workspaces, "project.title", "project.command")
        case .droppedCopies:
            Details(.privacy, "settings.label.droppedCopies", "settings.section.localData", "settings.action.cleanNow")
        case .remoteCopies:
            Details(.privacy, "settings.label.remoteCopies", "settings.copies.clean", "settings.copies.help")
        case .androidPerformance:
            Details(.simulator, "simulator.settings.android.profile", "simulator.settings.android.detail")
        case .simulatorCLICapture: Details(.simulator, "simulator.settings.capture")
        case .simulatorCLIInput: Details(.simulator, "simulator.settings.input")
        case .simulatorCLIInstall: Details(.simulator, "simulator.settings.install")
        case .simulatorCLIShutdown: Details(.simulator, "simulator.settings.shutdown")
        case .simulatorCLI:
            Details(.simulator, "simulator.settings.enable", "simulator.settings.section.cli", "corta")
        case .aiRules:
            Details(.simulator, "simulator.settings.section.aiRules", "simulator.aiRules.preview")
        case .copyOnSelectLocalOnly: Details(.privacy, "settings.label.copyOnSelectLocalOnly")
        }
    }
}

enum SettingsDestination: Hashable, Identifiable {
    case page(SettingsView.Category)
    case control(Setting)
    case metric(SystemMetrics.Item)
    case command(TerminalCommand)

    var id: Self { self }

    var category: SettingsView.Category {
        switch self {
        case .page(let category): category
        case .control(let setting): setting.details.category
        case .metric: .appearance
        case .command: .shortcuts
        }
    }

    var label: String {
        switch self {
        case .page: category.title
        case .control(let setting): category.title + " › " + L10n.text(setting.details.title)
        case .metric(let item): category.title + " › " + L10n.text("status.item.\(item.rawValue)")
        case .command(let command): category.title + " › " + command.title
        }
    }
}

enum SettingsSearch {
    private struct Entry {
        let result: SettingsDestination
        let keys: Set<String>
        let terms: Set<String>

        init(_ result: SettingsDestination, keys: [String] = [], terms: [String]) {
            self.result = result
            self.keys = Set(keys.map { normalize($0) })
            self.terms = Set(terms.map { normalize($0) })
        }
    }

    private static let bundles = ["en", "zh-Hans"].compactMap { language in
        Bundle.main.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init(url:))
    }

    private static func titles(_ key: String) -> [String] {
        [L10n.text(key)] + bundles.map { $0.localizedString(forKey: key, value: nil, table: nil) }
    }

    private static let entries: [Entry] = {
        let pages = SettingsView.Category.allCases.map { page in
            let aliases = page == .shortcuts ? titles("settings.section.commands") : []
            return Entry(.page(page), terms: titles(page.titleKey) + aliases)
        }
        let controls = Setting.allCases.map { setting in
            let details = setting.details
            var terms = ([details.title] + details.aliases).flatMap { titles($0) }
            if setting == .appLanguage {
                terms += AppLanguage.allCases.filter { $0 != .system }.map(\.displayName)
            }
            return Entry(.control(setting), keys: setting.keys, terms: terms)
        }
        let metrics = SystemMetrics.Item.allCases.map { item in
            Entry(.metric(item), terms: titles("status.item.\(item.rawValue)"))
        }
        let commands = TerminalCommand.allCases.map { command in
            let aliases = bundles.map { bundle in
                command.localizedTitle { bundle.localizedString(forKey: $0, value: nil, table: nil) }
            }
            return Entry(.command(command), keys: [command.configurationKey, "sequence." + command.rawValue],
                         terms: [command.title, command.rawValue] + aliases)
        }
        return pages + controls + metrics + commands
    }()

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { !$0.isWhitespace && $0 != "-" }
    }

    static func commands(matching query: String) -> [TerminalCommand] {
        if normalize(query).isEmpty { return TerminalCommand.allCases }
        return results(query).compactMap { result in
            guard case .command(let command) = result else { return nil }
            return command
        }
    }

    static func results(_ query: String, updates: Bool = UpdateController.isAvailable) -> [SettingsDestination] {
        let term = normalize(query)
        guard !term.isEmpty else { return SettingsView.Category.allCases.map(SettingsDestination.page) }
        var exactKeys = [SettingsDestination]()
        var titles = [SettingsDestination]()
        var partial = [SettingsDestination]()
        for entry in entries {
            if !updates,
                entry.result == .control(.updateAutoCheck) || entry.result == .control(.suggestApplicationsFolder)
            {
                continue
            }
            if entry.keys.contains(term) {
                exactKeys.append(entry.result)
            } else if entry.terms.contains(term) {
                titles.append(entry.result)
            } else if entry.terms.contains(where: { $0.contains(term) })
                || entry.keys.contains(where: { $0.contains(term) })
            {
                partial.append(entry.result)
            }
        }
        return exactKeys + titles + partial
    }
}

extension SettingsView.Category {
    func matches(_ query: String) -> Bool {
        SettingsSearch.results(query).contains { $0.category == self }
    }
}
