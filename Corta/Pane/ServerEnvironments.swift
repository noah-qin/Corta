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

import AppKit
import CortaTerminal

/// Local configuration may only *add* warnings. Aliases do not grant
/// access, start connections or select a remote identity.
nonisolated struct ServerEnvironments: Equatable, Sendable {
    enum Tier: String, Sendable {
        case staging, production
    }

    enum Destination: Equatable, Sendable {
        case local
        case connected(String, Tier?)
        case uncertain(String?, protect: Bool)

        var needsConfirmation: Bool {
            switch self {
            case .local: false
            case .connected(_, let tier): tier == .production
            case .uncertain(_, let protect): protect
            }
        }

        var badge: String? {
            switch self {
            case .local: nil
            case .connected(_, .production): "PRODUCTION"
            case .connected(_, .staging): "STAGING"
            case .uncertain(_, true): L10n.text("environment.unverified")
            default: nil
            }
        }

        /// Lead a custom name so clipping the trailing text cannot hide the warning.
        var titlePrefix: String { badge.map { "[\($0)] " } ?? "" }

        @MainActor var tint: NSColor? {
            switch self {
            case .connected(_, .production): .systemRed
            case .connected(_, .staging), .uncertain(_, true): .systemOrange
            default: nil
            }
        }

        var challenge: String? {
            switch self {
            case .connected(let key, .production):
                L10n.format("environment.confirm", SSHTarget.displayName(forKey: key))
            case .uncertain(_, true): L10n.text("environment.confirmUnknown")
            default: nil
            }
        }

        var uploadChallenge: String? {
            guard needsConfirmation else { return nil }
            if case .connected(let key, _) = self {
                return L10n.format("remoteEdit.confirmProductionUpload", SSHTarget.displayName(forKey: key))
            }
            return L10n.text("remoteEdit.confirmUnverifiedUpload")
        }
    }

    enum ParseError: Error, Equatable, Sendable {
        case tooLong
        case tooManyRules(fragment: String)
        case emptyRule(fragment: String)
        case missingColon(fragment: String)
        case invalidTier(tier: String, fragment: String)
        case emptyHost(fragment: String)
        case wildcardNotAllowed(host: String, fragment: String)
        case userNotAllowed(host: String, fragment: String)
        case invalidHost(host: String, fragment: String)
        case duplicateHost(canonical: String, fragment: String)

        var message: String {
            switch self {
            case .tooLong:
                L10n.text("environment.error.tooLong")
            case .tooManyRules(let fragment):
                L10n.format("environment.error.tooManyRules", fragment)
            case .emptyRule(let fragment):
                L10n.format("environment.error.emptyRule", fragment)
            case .missingColon(let fragment):
                L10n.format("environment.error.missingColon", fragment)
            case .invalidTier(let tier, let fragment):
                L10n.format("environment.error.invalidTier", tier, fragment)
            case .emptyHost(let fragment):
                L10n.format("environment.error.emptyHost", fragment)
            case .wildcardNotAllowed(let host, let fragment):
                L10n.format("environment.error.wildcard", host, fragment)
            case .userNotAllowed(let host, let fragment):
                L10n.format("environment.error.userNotAllowed", host, fragment)
            case .invalidHost(let host, let fragment):
                L10n.format("environment.error.invalidHost", host, fragment)
            case .duplicateHost(let canonical, let fragment):
                L10n.format("environment.error.duplicate", canonical, fragment)
            }
        }
    }

    enum MatchFeedback: Equatable, Sendable {
        case empty(ruleCount: Int, productionCount: Int, stagingCount: Int, protectsUnknown: Bool)
        case matched(host: String, tier: Tier, protectsUnknown: Bool)
        case unmatched(host: String, protectsUnknown: Bool)
        case unverified(rawHost: String, protectsUnknown: Bool)

        var message: String {
            switch self {
            case .empty(let count, let prod, let staging, let protectsUnknown):
                if count == 0 { return L10n.text("environment.match.noneConfigured") }
                return L10n.format(
                    protectsUnknown ? "environment.match.summaryProtected" : "environment.match.summary",
                    count, prod, staging)
            case .matched(let host, .production, _):
                return L10n.format("environment.match.production", host)
            case .matched(let host, .staging, _):
                return L10n.format("environment.match.staging", host)
            case .unmatched(let host, let protectsUnknown):
                return L10n.format(
                    protectsUnknown ? "environment.match.unmatchedProtected" : "environment.match.unmatched",
                    host)
            case .unverified(let rawHost, let protectsUnknown):
                return L10n.format(
                    protectsUnknown ? "environment.match.unverifiedProtected" : "environment.match.unverified",
                    rawHost)
            }
        }
    }

    private(set) var rules: [String: Tier] = [:]
    private(set) var protectsUnknown = false

    init() {}

    init?(_ text: String) {
        guard case .success(let parsed) = Self.parse(text) else { return nil }
        self = parsed
    }

    static func parse(_ text: String) -> Result<ServerEnvironments, ParseError> {
        guard text.utf8.count <= 8_192 else { return .failure(.tooLong) }
        let source = text.trimmingCharacters(in: .whitespaces)
        var result = ServerEnvironments()
        if source == "none" || source.isEmpty { return .success(result) }
        for rawItem in source.split(separator: ",", omittingEmptySubsequences: false) {
            let parsedRule: (String, Tier)
            switch parseRule(rawItem, source: source, ruleCount: result.rules.count) {
            case .success(let pair): parsedRule = pair
            case .failure(let error): return .failure(error)
            }
            guard result.rules[parsedRule.0] == nil else {
                return .failure(.duplicateHost(
                    canonical: parsedRule.0, fragment: rawItem.trimmingCharacters(in: .whitespaces)))
            }
            result.rules[parsedRule.0] = parsedRule.1
            if parsedRule.1 == .production { result.protectsUnknown = true }
        }
        return .success(result)
    }

    private static func parseRule(
        _ rawItem: Substring, source: String, ruleCount: Int
    ) -> Result<(String, Tier), ParseError> {
        let fragment = rawItem.trimmingCharacters(in: .whitespaces)
        guard !fragment.isEmpty else { return .failure(.emptyRule(fragment: source)) }
        let pair = rawItem.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard pair.count == 2 else { return .failure(.missingColon(fragment: fragment)) }
        guard ruleCount < 128 else { return .failure(.tooManyRules(fragment: fragment)) }
        let rawTier = pair[0].trimmingCharacters(in: .whitespaces)
        guard let tier = Tier(rawValue: rawTier.lowercased()) else {
            return .failure(.invalidTier(tier: rawTier, fragment: fragment))
        }
        let rawHost = pair[1].trimmingCharacters(in: .whitespaces)
        guard !rawHost.isEmpty else { return .failure(.emptyHost(fragment: fragment)) }
        guard !rawHost.contains("*") else {
            return .failure(.wildcardNotAllowed(host: rawHost, fragment: fragment))
        }
        guard let target = SSHTarget.named(rawHost) else {
            return .failure(.invalidHost(host: rawHost, fragment: fragment))
        }
        guard target.user == nil else {
            return .failure(.userNotAllowed(host: rawHost, fragment: fragment))
        }
        guard !target.host.contains("*") else {
            return .failure(.wildcardNotAllowed(host: rawHost, fragment: fragment))
        }
        let name = Self.canonical(target.host)
        return name.isEmpty ? .failure(.emptyHost(fragment: fragment)) : .success((name, tier))
    }

    var serialized: String {
        guard !rules.isEmpty else { return "none" }
        return rules.map { "\($0.value.rawValue):\($0.key)" }.sorted().joined(separator: ", ")
    }

    private static func canonical(_ host: String) -> String {
        (host.hasSuffix(".") ? String(host.dropLast()) : host).lowercased()
    }

    func destination(_ state: PaneRemoteState, reportedHost: String? = nil) -> Destination {
        switch state {
        case .local: return .local
        case .connected(let key, _):
            guard let target = SSHTarget(key: key) else { return .uncertain(nil, protect: protectsUnknown) }
            let tier = rules[Self.canonical(target.host)]
            // An inner host can tighten the outer rule. Never infer a trusted
            // staging destination, or drop a production warning, from OSC 7.
            // OSC accepts names like "host:22" that are not SSH targets.
            // Such a report is still evidence of a possible change of host.
            if tier != .production, let reportedHost, Self.canonical(reportedHost) != Self.canonical(target.host) {
                return .uncertain(reportedHost, protect: protectsUnknown)
            }
            return .connected(key, tier)
        case .remote(let host, _, _): return .uncertain(host, protect: protectsUnknown)
        case .remoteUnknown, .unknown: return .uncertain(nil, protect: protectsUnknown)
        }
    }

    /// Reuses `destination(_:reportedHost:)` so previewed match feedback
    /// never claims an unmatched or unverified host is trusted.
    func matchFeedback(forHost input: String, verified: Bool = true) -> MatchFeedback {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            let prod = rules.values.filter { $0 == .production }.count
            let staging = rules.values.filter { $0 == .staging }.count
            return .empty(
                ruleCount: rules.count, productionCount: prod,
                stagingCount: staging, protectsUnknown: protectsUnknown)
        }
        guard verified, let target = SSHTarget.named(trimmed), !target.host.contains("*") else {
            let uncertain = destination(.remote(host: trimmed, directory: "", provenance: .osc7))
            return .unverified(rawHost: trimmed, protectsUnknown: uncertain.needsConfirmation)
        }
        let dest = destination(.connected(target: target.key, directory: nil))
        switch dest {
        case .connected(_, .some(let tier)):
            return .matched(host: Self.canonical(target.host), tier: tier, protectsUnknown: protectsUnknown)
        case .connected(_, nil):
            return .unmatched(host: Self.canonical(target.host), protectsUnknown: protectsUnknown)
        case .uncertain(_, let protect):
            return .unverified(rawHost: trimmed, protectsUnknown: protect)
        case .local:
            return .unverified(rawHost: trimmed, protectsUnknown: protectsUnknown)
        }
    }
}

/// Stateful, unit-testable editing session backing the Server Environments alert.
@MainActor
final class ServerEnvironmentsSession {
    enum Status: Equatable {
        case idle
        case syntaxError(ServerEnvironments.ParseError)
        case writeFailed(String)
        case saved(ServerEnvironments)
    }

    var input: String
    var testHost = ""
    private(set) var lastSaved: ServerEnvironments
    private(set) var status: Status = .idle

    init(current: ServerEnvironments) {
        lastSaved = current
        input = current.serialized
    }

    var parsedDraft: Result<ServerEnvironments, ServerEnvironments.ParseError> {
        ServerEnvironments.parse(input)
    }

    var matchFeedbackText: String {
        switch parsedDraft {
        case .success(let rules):
            return rules.matchFeedback(forHost: testHost).message
        case .failure:
            return L10n.text("environment.match.fixSyntaxFirst")
        }
    }

    func submit(to store: ConfigurationStore) -> Bool {
        // Only this dialog may retry a failed draft. Settings Retry must never apply it after Cancel.
        submit { rules in
            store.update(retainFailedEdit: false) { $0.serverEnvironments = rules }
        }
    }

    @discardableResult
    func submit(save: (ServerEnvironments) -> Bool) -> Bool {
        switch ServerEnvironments.parse(input) {
        case .failure(let error):
            status = .syntaxError(error)
            return false
        case .success(let rules):
            guard save(rules) else {
                status = .writeFailed(L10n.text("environment.writeFailed"))
                return false
            }
            lastSaved = rules
            input = rules.serialized
            status = .saved(rules)
            return true
        }
    }

    func cancel() {
        input = lastSaved.serialized
        status = .idle
    }

    func updateDraft(_ value: String) {
        if input != value {
            input = value
            status = .idle
        }
    }
}

@MainActor
private final class EnvironmentAccessoryController: NSObject, NSTextFieldDelegate {
    let session: ServerEnvironmentsSession
    let rulesField: NSTextField
    let hostField: NSTextField
    let statusLabel: NSTextField
    let matchLabel: NSTextField
    let view: NSStackView

    init(session: ServerEnvironmentsSession) {
        self.session = session
        rulesField = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 26))
        hostField = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        statusLabel = NSTextField(wrappingLabelWithString: "")
        matchLabel = NSTextField(wrappingLabelWithString: "")
        view = NSStackView()
        super.init()

        rulesField.stringValue = session.input
        rulesField.placeholderString = "production:api, staging:preview"
        rulesField.setAccessibilityLabel(L10n.text("environment.manage"))
        rulesField.delegate = self

        hostField.placeholderString = L10n.text("environment.match.placeholder")
        hostField.setAccessibilityLabel(L10n.text("environment.match.placeholder"))
        hostField.delegate = self

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .systemRed
        statusLabel.isHidden = true

        matchLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        matchLabel.textColor = .secondaryLabelColor

        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 6
        view.frame = NSRect(x: 0, y: 0, width: 420, height: 108)
        for item in [rulesField, statusLabel, hostField, matchLabel] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addArrangedSubview(item)
            item.widthAnchor.constraint(equalToConstant: 420).isActive = true
        }
        refreshFeedback()
    }

    func controlTextDidChange(_ notification: Notification) {
        session.updateDraft(rulesField.stringValue)
        session.testHost = hostField.stringValue
        refreshFeedback()
    }

    func refreshFeedback() {
        session.input = rulesField.stringValue
        session.testHost = hostField.stringValue
        switch session.status {
        case .syntaxError(let error):
            statusLabel.stringValue = error.message
            statusLabel.isHidden = false
        case .writeFailed(let message):
            statusLabel.stringValue = message
            statusLabel.isHidden = false
        case .idle, .saved:
            if case .failure(let error) = session.parsedDraft {
                statusLabel.stringValue = error.message
                statusLabel.isHidden = false
            } else {
                statusLabel.stringValue = ""
                statusLabel.isHidden = true
            }
        }
        matchLabel.stringValue = session.matchFeedbackText
    }
}

extension AppDelegate {
    @objc func manageEnvironments(_ sender: Any?) {
        let store = ConfigurationStore.shared
        let session = ServerEnvironmentsSession(current: store.configuration.serverEnvironments)
        let accessory = EnvironmentAccessoryController(session: session)
        let alert = NSAlert()
        alert.messageText = L10n.text("environment.manage")
        alert.informativeText = L10n.text("environment.instructions")
        alert.accessoryView = accessory.view
        alert.window.initialFirstResponder = accessory.rulesField
        alert.addButton(withTitle: L10n.text("ui.common.save"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        while alert.runModal() == .alertFirstButtonReturn {
            session.input = accessory.rulesField.stringValue
            if session.submit(to: store) {
                return
            }
            // Keep the user's input intact and explain syntax vs write failure distinctly.
            accessory.rulesField.stringValue = session.input
            accessory.refreshFeedback()
        }
        session.cancel()
    }
}

extension PaneCommandsHost {
    var protectedDestination: ServerEnvironments.Destination? {
        let rules = ConfigurationStore.shared.configuration.serverEnvironments
        guard rules.protectsUnknown else { return nil }
        let destination = rules.destination(remote.state, reportedHost: session?.remoteContext?.host)
        return destination.needsConfirmation ? destination : nil
    }
}
