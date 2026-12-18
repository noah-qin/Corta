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
import SwiftUI

/// The hosts the connect form suggests — recent connections and
/// `~/.ssh/config` aliases — in a card of glass: a click fills the fields
/// and highlights the row, a double-click connects; a recent host is
/// forgotten from its ✕ or its menu. The list fills the space left by
/// the fields, up to about five rows.
struct RemoteConnectSuggestionList: View {
    typealias Suggestion = RemoteConnectForm.Suggestion

    let recents: [Suggestion]
    let aliases: [Suggestion]
    /// Git hosts left out of the list, named in the aliases' heading.
    let hiddenGitHosts: [String]
    /// The suggestion the fields still hold, highlighted.
    let picked: Suggestion?
    let onPick: (Suggestion) -> Void
    let onConnect: () -> Void
    let onForget: (SSHTarget) -> Void

    @State private var hovered: Suggestion?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let card = RoundedRectangle(cornerRadius: RemoteConnectForm.cardRadius)
        let border = Color(nsColor: contrast == .increased ? .labelColor : .separatorColor)
        VStack(spacing: 0) {
            heading
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(recents, id: \.self) { suggestionRow($0, symbol: "clock") }
                    ForEach(aliases, id: \.self) { suggestionRow($0, symbol: "doc.text") }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollTargetBehavior(WholeRows())
            .clipped()
        }
        .frame(minHeight: min(height, 4 * Self.rowHeight), idealHeight: height, maxHeight: height)
        .clipShape(card)
        .cortaGlass(in: card, opaque: reduceTransparency)
        .overlay {
            card.strokeBorder(border, lineWidth: 1).allowsHitTesting(false)
        }
    }

    // A glass surface can show rows through a pinned section header.
    // Reserve a separate, fixed band above the scroll view for the sources.
    private var heading: some View {
        HStack(spacing: 16) {
            if !recents.isEmpty {
                sourceLabel(L10n.text("ui.connect.recent"), symbol: "clock", count: recents.count)
            }
            if !aliases.isEmpty {
                sourceLabel(L10n.text("ui.connect.sshConfig"), symbol: "doc.text", count: aliases.count)
            }
            Spacer(minLength: 0)
            if !aliases.isEmpty, !hiddenGitHosts.isEmpty {
                let hidden = L10n.format("ui.connect.gitHostsHidden", hiddenGitHosts.joined(separator: ", "))
                Text(hidden)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(hidden)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: Self.rowHeight)
        .overlay(alignment: .bottom) {
            Rectangle().fill(.separator).frame(height: 0.5).padding(.horizontal, 16)
        }
    }

    private func sourceLabel(_ title: String, symbol: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            Text(count, format: .number)
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.fill.tertiary, in: .capsule)
        }
        .layoutPriority(1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func suggestionRow(_ suggestion: Suggestion, symbol: String) -> some View {
        let isPicked = picked == suggestion
        let isHovered = hovered == suggestion
        let details = details(for: suggestion)
        return Button {
            onPick(suggestion)
        } label: {
            HStack(spacing: 8) {
                destination(suggestion.name, symbol: symbol)
                Spacer(minLength: 0)
                if !details.summary.isEmpty {
                    Text(details.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                rowAccessory(suggestion, isPicked: isPicked, isHovered: isHovered)
                    .frame(width: 18)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight - 4)
            .background(
                isPicked ? AnyShapeStyle(Color.accentColor.opacity(0.16))
                    : isHovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
                in: .rect(cornerRadius: 10))
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .padding(.horizontal, 6)
        .buttonStyle(.plain)
        .help(details.full.isEmpty ? suggestion.name : suggestion.name + "\n" + details.full)
        .accessibilityLabel(suggestion.name)
        .accessibilityValue(details.full)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .onHover { inside in
            if inside { hovered = suggestion } else if isHovered { hovered = nil }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            onPick(suggestion)
            onConnect()
        })
        .contextMenu {
            if case .recent(let target) = suggestion {
                Button(L10n.text("ui.connect.removeRecent")) { onForget(target) }
            }
        }
    }

    @ViewBuilder
    private func destination(_ name: String, symbol: String) -> some View {
        if !recents.isEmpty, !aliases.isEmpty {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
        }
        Text(name)
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(1)
    }

    // Reserve the same space for Forget and the checkmark, so hovering a
    // long host name never moves the text or changes its truncation.
    @ViewBuilder
    private func rowAccessory(_ suggestion: Suggestion, isPicked: Bool, isHovered: Bool) -> some View {
        if case .recent(let target) = suggestion, isHovered {
            Button {
                onForget(target)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.text("ui.connect.removeRecent"))
            .accessibilityLabel(L10n.text("ui.connect.removeRecent"))
        } else if isPicked {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }

    private func details(for suggestion: Suggestion) -> (summary: String, full: String) {
        guard case .recent(let target) = suggestion else { return ("", "") }
        let lastUsed = RecentHostsStore.shared.lastUsed(target)
        return Self.recentDetails(target, lastUsed: lastUsed, now: Date())
    }

    /// The destination already includes the user and port. Keep the full
    /// configuration in the tooltip and VoiceOver description.
    static func recentDetails(
        _ target: SSHTarget, lastUsed: Date?, now: Date
    ) -> (summary: String, full: String) {
        let key = target.identityFile.map { ($0 as NSString).lastPathComponent }
        let time = lastUsed.map { relativeTime.localizedString(for: $0, relativeTo: now) }
        let summary = [key, time].compactMap { $0 }.joined(separator: " · ")
        let user = target.user == nil ? L10n.text("ui.connect.userFromConfig") : nil
        let port = target.port.map { L10n.format("ui.connect.portValue", String($0)) }
        let full = [user, port, key ?? L10n.text("ui.connect.identityDefault"), time]
            .compactMap { $0 }.joined(separator: " · ")
        return (summary, full)
    }

    /// One for every row: the list is rebuilt on each keystroke.
    private static let relativeTime: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    private static let rowHeight: CGFloat = 36

    private var height: CGFloat {
        CGFloat(1 + min(5, recents.count + aliases.count)) * Self.rowHeight
    }

    /// Settle at a row boundary after a flick through the list.
    private struct WholeRows: ScrollTargetBehavior {
        func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            let step = RemoteConnectSuggestionList.rowHeight
            target.rect.origin.y = (target.rect.minY / step).rounded() * step
        }
    }
}

extension RemoteConnectForm {
    static func matching(_ suggestions: [Suggestion], _ filter: String) -> [Suggestion] {
        guard !filter.isEmpty else { return suggestions }
        return suggestions.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    /// A row in the suggestion well: a recent connection fills every
    /// field it was made with; an alias only the host, leaving the rest to
    /// its `~/.ssh/config` entry.
    enum Suggestion: Hashable {
        case recent(SSHTarget)
        case alias(String)

        var name: String {
            switch self {
            case .recent(let target): target.displayName
            case .alias(let name): name
            }
        }

        var fields: SSHTargetFields {
            switch self {
            case .recent(let target): SSHTargetFields(target)
            case .alias(let name): SSHTargetFields(host: name)
            }
        }
    }
}
