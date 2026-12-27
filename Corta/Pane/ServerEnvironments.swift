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
    }

    private(set) var rules: [String: Tier] = [:]
    private(set) var protectsUnknown = false

    init() {}

    init?(_ text: String) {
        guard text.utf8.count <= 8_192 else { return nil }
        let source = text.trimmingCharacters(in: .whitespaces)
        if source == "none" || source.isEmpty { return }
        for item in source.split(separator: ",", omittingEmptySubsequences: false) {
            let pair = item.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, rules.count < 128,
                let tier = Tier(rawValue: pair[0].trimmingCharacters(in: .whitespaces).lowercased()),
                let target = SSHTarget.named(pair[1].trimmingCharacters(in: .whitespaces)),
                target.user == nil, !target.host.contains("*") else { return nil }
            let name = Self.canonical(target.host)
            guard !name.isEmpty, rules[name] == nil else { return nil }
            rules[name] = tier
            if tier == .production { protectsUnknown = true }
        }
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
}

extension AppDelegate {
    @objc func manageEnvironments(_ sender: Any?) {
        let store = ConfigurationStore.shared
        let alert = NSAlert()
        alert.messageText = L10n.text("environment.manage")
        alert.informativeText = L10n.text("environment.instructions")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 26))
        field.stringValue = store.configuration.serverEnvironments.serialized
        field.placeholderString = "production:api, staging:preview"
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: L10n.text("ui.common.save"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        while alert.runModal() == .alertFirstButtonReturn {
            if let rules = ServerEnvironments(field.stringValue) {
                if store.update({ $0.serverEnvironments = rules }) { return }
                alert.informativeText = L10n.text("environment.writeFailed")
            } else {
                alert.informativeText = L10n.text("environment.invalid")
            }
        }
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
