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
import Testing

@testable import Corta

@MainActor
struct AboutAndHelpTests {
    @Test("every About and Help link maps accurately to its verified destination")
    func verifiedLinkDestinationsAndLabels() {
        #expect(AppDelegate.helpURL.absoluteString
            == "https://github.com/noah-qin/Corta/blob/main/docs/USER-GUIDE.md")
        #expect(AboutView.websiteURL.absoluteString == "https://corta.noahqin.dev")
        #expect(AboutView.repositoryURL.absoluteString == "https://github.com/noah-qin/Corta")
        #expect(AboutView.userGuideURL == AppDelegate.helpURL)
        #expect(AboutView.releaseNotesURL.absoluteString == "https://github.com/noah-qin/Corta/releases")
        #expect(AboutView.licenseURL.absoluteString == "https://github.com/noah-qin/Corta/blob/main/LICENSE")

        let links = AboutView.externalLinks
        #expect(links.map(\.id) == ["website", "repository", "userGuide", "releaseNotes", "license"])
        #expect(links.allSatisfy { !$0.title.isEmpty && $0.url.scheme == "https" })
        #expect(links[1].title == L10n.text("about.repository"))
        #expect(links[2].title == L10n.text("about.userGuide"))
        #expect(!AboutView.versionLine.isEmpty)
    }

    @Test("AboutView wraps links cleanly at narrow widths and with long translations")
    func narrowAndLongTranslationLayout() {
        let longLinks = [
            AboutView.ExternalLink(
                id: "website", title: "Offizielle Projektwebsite", url: AboutView.websiteURL),
            AboutView.ExternalLink(
                id: "repository", title: "Quelltext-Repository auf GitHub", url: AboutView.repositoryURL),
            AboutView.ExternalLink(
                id: "userGuide", title: "Ausführliches Benutzerhandbuch", url: AboutView.userGuideURL),
            AboutView.ExternalLink(
                id: "releaseNotes", title: "Versionshinweise und Änderungen", url: AboutView.releaseNotesURL),
            AboutView.ExternalLink(
                id: "license", title: "Apache-Lizenzbedingungen", url: AboutView.licenseURL),
        ]

        let wide = NSHostingController(rootView: AboutView(width: 420))
            .sizeThatFits(in: CGSize(width: 420, height: CGFloat.greatestFiniteMagnitude))
        let narrowLong = NSHostingController(
            rootView: AboutView(
                width: 300, linkOverrides: longLinks, acknowledgementsTitle: "Danksagungen und Lizenzen"))
            .sizeThatFits(in: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude))

        #expect(wide.width <= 420 && wide.height > 0)
        #expect(narrowLong.width <= 300 && narrowLong.height > wide.height)
    }
}
