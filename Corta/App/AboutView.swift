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

import CortaTerminal
import SwiftUI

/// The About window's content, in SwiftUI.
///
/// Everything shown here is read from the bundle rather than typed in a
/// second time — a version number written twice is a version number that
/// goes stale: `CFBundleShortVersionString` comes from `MARKETING_VERSION`,
/// and the terminal's own XTVERSION answer comes from `CortaVersion`, shown
/// alongside it precisely so a mismatch between the two is visible instead
/// of silent.
struct AboutView: View {
    struct ExternalLink: Equatable, Identifiable {
        let id: String
        let title: String
        let url: URL
    }

    static let websiteURL = URL(string: "https://corta.noahqin.dev")!
    static let repositoryURL = URL(string: "https://github.com/noah-qin/Corta")!
    static let userGuideURL = AppDelegate.helpURL
    static let releaseNotesURL = URL(string: "https://github.com/noah-qin/Corta/releases")!
    static let licenseURL = URL(string: "https://github.com/noah-qin/Corta/blob/main/LICENSE")!

    static var externalLinks: [ExternalLink] {
        [
            ExternalLink(id: "website", title: L10n.text("about.website"), url: websiteURL),
            ExternalLink(id: "repository", title: L10n.text("about.repository"), url: repositoryURL),
            ExternalLink(id: "userGuide", title: L10n.text("about.userGuide"), url: userGuideURL),
            ExternalLink(id: "releaseNotes", title: L10n.text("about.releaseNotes"), url: releaseNotesURL),
            ExternalLink(id: "license", title: L10n.text("about.license"), url: licenseURL),
        ]
    }

    var width: CGFloat = 420
    var linkOverrides: [ExternalLink]?
    var acknowledgementsTitle: String?

    var body: some View {
        let links = linkOverrides ?? Self.externalLinks
        let ackTitle = acknowledgementsTitle ?? L10n.text("about.acknowledgements")
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 84, height: 84)
                .padding(.bottom, 6)
                .accessibilityHidden(true)

            Text(Self.bundleString("CFBundleName") ?? "Corta")
                .font(.system(size: 22, weight: .semibold))

            Text(L10n.text("about.tagline"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 6)

            // Selectable, so the one line a bug report needs can be copied
            // out of here rather than transcribed from a screenshot.
            Text(Self.versionLine)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .help(L10n.text("about.version.tooltip"))
                .accessibilityLabel(Self.versionLine)
                .accessibilityHint(L10n.text("about.version.tooltip"))
                .multilineTextAlignment(.center)
                .padding(.bottom, 6)

            FlowRowLayout(spacing: 10, lineSpacing: 6) {
                ForEach(links) { item in
                    Link(item.title, destination: item.url)
                        .help(item.url.absoluteString)
                        .accessibilityLabel(item.title)
                        .accessibilityIdentifier("about.link.\(item.id)")
                }
                Button(ackTitle) {
                    AcknowledgementsWindowController.shared.show()
                }
                .buttonStyle(.link)
                .help(ackTitle)
                .accessibilityLabel(ackTitle)
                .accessibilityIdentifier("about.link.acknowledgements")
            }
            .font(.system(size: 11))
            .padding(.bottom, 8)

            Text(Self.copyrightLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(EdgeInsets(top: 28, leading: 24, bottom: 20, trailing: 24))
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// `Version 0.1.0 (1)`, plus the terminal's self-reported version when
    /// it disagrees with the bundle's — see the type's own doc comment.
    static var versionLine: String {
        let short = bundleString("CFBundleShortVersionString") ?? "—"
        let build = bundleString("CFBundleVersion") ?? "—"
        var line = L10n.format("about.version", short, build)
        if short != CortaVersion.string {
            line += " · " + L10n.format("about.reportsVersion", CortaVersion.string)
        }
        return line
    }

    /// The bundle's copyright when it carries one, and a sensible line when
    /// it does not — an About window with a blank where the copyright goes
    /// is what this replaced.
    private static var copyrightLine: String {
        if let copyright = bundleString("NSHumanReadableCopyright"), !copyright.isEmpty {
            return copyright
        }
        return "Apache License 2.0"
    }

    private static func bundleString(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}

/// Centered wrapping layout so links stay legible in narrow widths and long translations.
private struct FlowRowLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    private func rows(in maxWidth: CGFloat, subviews: Subviews) -> [[(index: Int, size: CGSize)]] {
        var result: [[(Int, CGSize)]] = []
        var current: [(Int, CGSize)] = []
        var rowWidth: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let added = current.isEmpty ? size.width : spacing + size.width
            if !current.isEmpty, rowWidth + added > maxWidth {
                result.append(current)
                current = [(index, size)]
                rowWidth = size.width
            } else {
                current.append((index, size))
                rowWidth += added
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let grouped = rows(in: maxWidth, subviews: subviews)
        var maxRowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        for (lineIndex, row) in grouped.enumerated() {
            let width = row.reduce(CGFloat(0)) { $0 + $1.size.width } + spacing * CGFloat(max(0, row.count - 1))
            let height = row.map(\.size.height).max() ?? 0
            maxRowWidth = max(maxRowWidth, width)
            totalHeight += height + (lineIndex == 0 ? 0 : lineSpacing)
        }
        return CGSize(width: min(maxRowWidth, maxWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let grouped = rows(in: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in grouped {
            let rowWidth = row.reduce(CGFloat(0)) { $0 + $1.size.width } + spacing * CGFloat(max(0, row.count - 1))
            let rowHeight = row.map(\.size.height).max() ?? 0
            var x = bounds.minX + max(0, (bounds.width - rowWidth) / 2)
            for item in row {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (rowHeight - item.size.height) / 2),
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height))
                x += item.size.width + spacing
            }
            y += rowHeight + lineSpacing
        }
    }
}
