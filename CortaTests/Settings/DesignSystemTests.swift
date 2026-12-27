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
struct DesignSystemTests {
    @Test func findFieldKeepsItsAccessibleNameWhileEditing() throws {
        let host = SearchTestHost()
        let window = NSWindow(contentRect: host.view.bounds,
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host.view
        defer { host.search.close(); withExtendedLifetime(window) {} }
        host.search.show()
        let field = try #require(host.search.field)
        field.stringValue = "README"
        #expect(field.accessibilityLabel() == L10n.text("search.placeholder"))
        #expect(field.cell?.accessibilityLabel() == L10n.text("search.placeholder"))
    }

    @Test func lightActionAccentIsCalibratedInDisplayP3() throws {
        let appearance = try #require(NSAppearance(named: .aqua))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(named: "AccentColor")?.usingColorSpace(.displayP3)
        }
        let accent = try #require(resolved)
        let components = [accent.redComponent, accent.greenComponent, accent.blueComponent]
        #expect(components.map { Int(($0 * 255).rounded()) } == [0, 110, 237])
    }

    @Test func onlyThePrimaryAppKitActionHasAnExplicitAccent() {
        let create = CortaGlassButton()
        let cancel = CortaGlassButton()
        create.applyCortaGlass(primary: true)
        cancel.applyCortaGlass(primary: false)
        #expect(create.bezelStyle == .glass && cancel.bezelStyle == .glass)
        #expect(create.bezelColor == .controlAccentColor)
        #expect(cancel.bezelColor == nil)
    }

    @Test func customInkRespondsToVeryLightAndDarkAccents() {
        let environment = EnvironmentValues()
        #expect(CortaActionInk(fill: .yellow).resolve(in: environment) == .black)
        #expect(CortaActionInk(fill: .black).resolve(in: environment) == .white)
    }

    @Test func foregroundTracksCalibratedBlueAndSystemAccents() {
        let environment = EnvironmentValues()
        // Measured P3 inputs from the active light and dark control windows.
        let samples: [(Int, Color)] = [
            (0x006EED, .black), (0x3F8FF7, .black), (0x3478F6, .black),
            (0x8A4292, .white), (0x9A55A3, .white), (0xE45C9C, .black),
            (0xCE4745, .black), (0xEC5F5D, .black), (0xE8883A, .black),
            (0xF6C94E, .black), (0xF6C844, .black), (0x78B856, .black),
            (0x989898, .black), (0x8C8C8C, .black),
        ]
        for (value, expected) in samples {
            let fill = Color(.displayP3, red: Double(value >> 16) / 255,
                             green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
            #expect(CortaActionInk(fill: fill).resolve(in: environment) == expected)
        }
        #expect(CortaActionInk(fill: nil, fallback: .secondary).resolve(in: environment) == .secondary)
    }

    @Test func inactiveSelectionsUseSystemInkOnlyWhenTheTintDisappears() {
        var environment = EnvironmentValues()
        let glass = CortaActionInk(fill: .white, usesGlass: true)
        let opaque = CortaActionInk(fill: .white)
        let unselected = CortaActionInk(fill: nil, fallback: .secondary, usesGlass: true)
        environment.appearsActive = true
        #expect(glass.resolve(in: environment) == .black)
        environment.appearsActive = false
        #expect(glass.resolve(in: environment) == .primary)
        #expect(opaque.resolve(in: environment) == .black)
        #expect(unselected.resolve(in: environment) == .secondary)
        environment.appearsActive = true
        #expect(glass.resolve(in: environment) == .black)
    }

    private final class FocusWindow: NSWindow {
        var key = false {
            didSet {
                NotificationCenter.default.post(
                    name: key ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
            }
        }

        override var isKeyWindow: Bool { key }
    }

    @Test func glassTitleFollowsItsOwnWindow() {
        let button = CortaGlassButton(title: "Retry", target: nil, action: nil)
        button.applyCortaGlass(primary: true)
        let first = FocusWindow()
        let second = FocusWindow()
        // AppKit may supply its own color for a plain title in an inactive window.
        func customInk() -> Bool {
            let color = button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            return color === CortaActionInk.appKitAccentInk
        }
        first.contentView = button
        #expect(!customInk())
        first.key = true
        #expect(customInk())
        first.key = false
        #expect(!customInk())
        first.key = true
        #expect(customInk())
        first.contentView = nil
        #expect(!customInk())
        second.contentView = button
        first.key = false
        first.key = true
        #expect(!customInk())
        second.key = true
        #expect(customInk())
        #expect(button.title == "Retry")
    }

    @Test func appKitTitleFollowsTheAccentAndResetsWhenDemoted() throws {
        let window = FocusWindow()
        window.key = true
        let button = CortaGlassButton(title: "Find", target: nil, action: nil)
        window.contentView = button
        defer { withExtendedLifetime(window) {} }
        button.applyCortaGlass(primary: true)
        let title = button.attributedTitle
        let foreground = try #require(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else {
                    Issue.record("Unable to resolve the system accent")
                    return
                }
                let fill = Color(.sRGB, red: accent.redComponent, green: accent.greenComponent,
                                 blue: accent.blueComponent)
                let ink = CortaActionInk(fill: fill).resolve(in: EnvironmentValues())
                let expected: NSColor = ink == .black ? .black : .white
                #expect(foreground.usingColorSpace(.sRGB) == expected.usingColorSpace(.sRGB))
            }
        }
        button.applyCortaGlass(primary: false)
        #expect(button.title == "Find")
        #expect(button.bezelColor == nil)
        #expect(button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
    }

    @Test func inputValidationLeavesKeyExistenceToSubmission() {
        let fields = SSHTargetFields(host: "example.test", identityFile: "/tmp/\(UUID())/missing")
        #expect(fields.inputProblem == nil)
        #expect(fields.target == .failure(.identityFileMissing))
    }

    @Test func iconTargetExpandsSmallGlyphsWithoutShrinkingLargeContent() {
        for size in [12.0, 32.0] {
            let host = NSHostingView(rootView: Color.clear.frame(width: size, height: size).cortaIconTarget())
            #expect(host.fittingSize.width >= max(28, size))
            #expect(host.fittingSize.height >= max(28, size))
        }
    }

    @Test func recentFailuresKeepsItsFooterInsideShortWindows() {
        let selection = FailureSelection()
        let host = NSHostingController(rootView: RecentFailuresView(
            selection: selection, refresh: {}, jump: { _ in }, inspect: { _ in }))
        for size in [RecentFailuresPanel.minimumSize, NSSize(width: 490, height: 220),
                     RecentFailuresPanel.initialSize] {
            // The header and actions must fit even when the center needs to scroll.
            let required = host.sizeThatFits(in: NSSize(width: size.width, height: 1))
            #expect(required.height <= size.height)
            #expect(required.width <= size.width)
        }
    }

    @Test func androidPickerKeepsArchitectureAheadOfLongImageTags() {
        let image = AndroidSystemImage(
            apiLevel: "37.0", tag: "google_apis_playstore", abi: "arm64-v8a",
            relativeSysdir: "system-images/android-37.0/google_apis_playstore/arm64-v8a/")
        #expect(image.pickerTitle == "API 37.0 · arm64-v8a · Google Play")
        #expect(image.displayName == "Android 37.0 (Google Play, arm64-v8a)")
        let other = AndroidSystemImage(
            apiLevel: "36", tag: "vendor_extended_device_profile", abi: "x86_64",
            relativeSysdir: "system-images/android-36/vendor_extended_device_profile/x86_64/")
        #expect(other.pickerTitle.hasPrefix("API 36 · x86_64 · "))
    }

    @Test func simulatorRulesRequireFreshSuccessfulReadbackForEveryTarget() {
        let partial = SimulatorRuleResult(
            targets: [.codex, .claudeCode, .geminiCLI], failures: [.claudeCode: "denied"],
            statuses: [.codex: .installed, .claudeCode: .installed, .geminiCLI: .outdated])
        #expect(!partial.succeeded)
        #expect(partial.completed == [.codex])
        #expect(partial.notice.kind == .failed)
        #expect(partial.notice.message.contains("denied"))
        #expect(partial.notice.message.contains(AIAgentKind.geminiCLI.displayName))
        #expect(!SimulatorRuleResult.timeout.succeeded)
        #expect(SimulatorRuleResult.timeout.completed.isEmpty)
        let retry = SimulatorRuleResult(
            targets: [.claudeCode, .geminiCLI], failures: [:],
            statuses: [.claudeCode: .installed, .geminiCLI: .installed])
        #expect(retry.succeeded)
    }

    @Test func remoteDraftFeedbackMatchesInvalidHostPortAndDirectory() {
        var draft = RemoteProjectModel.Draft()
        #expect(draft.validationMessage != nil)
        draft.fields.host = "example.test"
        draft.directory = "relative"
        #expect(draft.validationMessage == L10n.text("project.invalidDirectory"))
        draft.directory = "/srv/example"
        draft.fields.port = "65536"
        #expect(draft.validationMessage == L10n.text("ui.connect.problem.port"))
        draft.fields.port = "2222"
        #expect(draft.validationMessage == nil)
    }

    @Test func resettingHistoryFiltersRestoresEveryScope() {
        let model = CommandHistoryModel()
        model.query = "missing"
        model.directoryOnly = true
        model.projectOnly = true
        model.exitFilter = .failed
        model.hostScope = .host("example.test")
        model.resetFilters()
        #expect(model.query.isEmpty && !model.directoryOnly && !model.projectOnly)
        #expect(model.exitFilter == .any && model.hostScope == .any)
    }

    @Test func filePromptsRejectEmptyAndTraversalNamesBeforeSubmission() {
        for name in ["", "  ", ".", "..", " .. ", "new/file", "a\0b"] {
            #expect(!SFTPBrowserModel.validPromptName(name))
        }
        #expect(SFTPBrowserModel.validPromptName(".env"))
        #expect(SFTPBrowserModel.validPromptName("新文件 2"))
    }
}
