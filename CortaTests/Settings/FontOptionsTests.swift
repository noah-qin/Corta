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
import CoreText
import Foundation
import Metal
import Testing

@testable import Corta

/// What the font pipeline offers beyond the shipped face — ligatures,
/// and a third-party family named from the config file.
///
/// **Ligatures are not supported, and these tests pin that as a property
/// rather than an omission.** Corta rasterises one glyph per cell: ASCII
/// through `CTFontGetGlyphsForCharacters` with no shaping at all, everything
/// else through a `CTLine` shaped over a *single* scalar or one grapheme
/// cluster. A ligature is a substitution across adjacent, independent cells,
/// which no key in that cache can express — so the substitution never has an
/// opportunity to happen, even in a face that carries it. Supporting them
/// means shaping runs across cells and dealing with the grid consequences
/// `DESIGN.md` §7.3 lists (a ligature spanning cells, a cursor inside one
/// having to break it), which is a renderer change, not a font option.
///
/// `.serialized`: the atlas cases build a `GlyphAtlas`, which is
/// single-threaded by design — see that type's comment.
@MainActor
@Suite(.serialized, .metalSerialized) struct FontOptionsTests {
    private static func makeDevice() -> MTLDevice? { MTLCreateSystemDefaultDevice() }

    /// Whether the font subsystem can currently hand back a usable face for
    /// `family` at all — a face, and glyphs for ASCII.
    ///
    /// This exists because of an intermittent failure that is not Corta's.
    /// A *user-installed* family (one in `~/Library/Fonts`, as against the
    /// ones macOS ships) is served through the font daemon, and on this
    /// machine that lookup sometimes comes back empty inside the test host:
    /// `MonospacedFontCatalog.isUsable` then answers
    /// "no" correctly — it was handed nothing to measure — and a test that
    /// blamed the catalog for it would be reporting the machine's state as
    /// a defect in the code.
    ///
    /// It is deliberately *not* a retry. A catalog that rejects a family the
    /// system does resolve still fails these tests, which is the regression
    /// worth catching. The equivalent in the app is worth knowing and is
    /// recorded rather than worked around: `TerminalFont.primary` treats an
    /// unusable family as a reason to fall back to the system face, so the
    /// same transient silently changes the user's font for that launch.
    private static func fontSubsystemResolves(_ family: String) -> Bool {
        guard
            let face = NSFont(
                descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: 12)
        else { return false }
        var characters: [UniChar] = Array("Mi0".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        return CTFontGetGlyphsForCharacters(
            face as CTFont, &characters, &glyphs, characters.count)
    }

    /// How many glyphs Core Text produces for `text` in `font` — fewer than
    /// the characters means a substitution (a ligature) fired.
    private static func shapedGlyphCount(_ text: String, in font: CTFont) -> Int {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        return runs.reduce(0) { $0 + CTRunGetGlyphCount($1) }
    }

    /// Pinning the cascade keeps the face it was given — size, shear and
    /// all — and adds only the fallbacks.
    @Test func pinningTheCascadeKeepsTheFace() {
        let base = NSFont.monospacedSystemFont(ofSize: 24, weight: .medium) as CTFont
        var shear = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
        let oblique = CTFontCreateCopyWithAttributes(base, 0, &shear, nil)
        let pinned = TerminalFont.pinningCascadeList(oblique, size: 18)
        #expect(CTFontCopyPostScriptName(pinned) == CTFontCopyPostScriptName(base))
        #expect(CTFontGetSize(pinned) == 18)
        #expect(CTFontGetMatrix(pinned) == shear)
        let cascade = CTFontCopyAttribute(pinned, kCTFontCascadeListAttribute) as? [CTFontDescriptor]
        // A face per CJK script, then emoji.
        #expect(cascade?.count == 5)
        var equals: UniChar = 0x3D
        var glyph = CGGlyph(0)
        #expect(CTFontGetGlyphsForCharacters(pinned, &equals, &glyph, 1))
    }

    // MARK: - Ligatures

    /// One glyph per cell, and — the reason it can be nothing else — the
    /// ASCII path does not shape at all, so there is no run for a `liga`
    /// substitution to apply to. The probe records whether the shipped face
    /// would ligate "fi" if it were shaped: on macOS 26 no installed
    /// monospaced family does (checked across every family the catalog
    /// offers), so ligature support cannot be demonstrated by rendering
    /// here — it is ruled out structurally instead.
    @Test func theASCIIPathNeverShapesSoNoLigatureCanApply() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let primary = TerminalFont.primary(ofSize: 24, family: nil)
        let ligates = Self.shapedGlyphCount("fi", in: primary) < 2
        let atlas = try GlyphAtlas(device: device, font: primary)
        let fGlyph = try #require(atlas.glyph(forASCII: UInt32(UInt8(ascii: "f")), style: .regular))
        let iGlyph = try #require(atlas.glyph(forASCII: UInt32(UInt8(ascii: "i")), style: .regular))
        #expect(!fGlyph.isMissing && !iGlyph.isMissing)
        #expect(fGlyph.uvRect != iGlyph.uvRect, "'f' and 'i' shared an atlas entry (ligated?)")
        #expect(atlas.shapingHits == 0, "ligation would need shaping; the ASCII path has none")
        if ligates {
            print("note: the shipped face now ligates 'fi' when shaped; the grid still does not")
        }
    }

    /// The programmer's ligature — "=>" — is not applied either, and here no
    /// installed face would apply it anyway: the point is that each of the
    /// two scalars is an independent, cell-wide atlas entry, which is what
    /// makes column alignment hold.
    @Test func operatorSequencesStayOneScalarPerCell() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = TerminalFont.primary(ofSize: 24, family: nil)
        let atlas = try GlyphAtlas(device: device, font: font)
        let equals = try #require(atlas.glyph(forASCII: UInt32(UInt8(ascii: "=")), style: .regular))
        let greater = try #require(atlas.glyph(forASCII: UInt32(UInt8(ascii: ">")), style: .regular))
        #expect(equals.uvRect != greater.uvRect)
        // The cell is sized off the font's uniform advance, not off what a
        // shaped run would measure, so a ligature could not fit it even if
        // one were produced.
        let metrics = CellMetrics(font: font)
        var glyph = CGGlyph(0)
        var character = UniChar(UInt8(ascii: "="))
        #expect(CTFontGetGlyphsForCharacters(font, &character, &glyph, 1))
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        #expect(abs(metrics.cellWidth - advance.width) < 1, "cell tracks the single-glyph advance")
    }

    /// A ligature-capable programming font, if the machine has one, must be
    /// *offered* — its ASCII advances are uniform, so nothing about carrying
    /// ligatures disqualifies it — while still rendering one glyph per cell.
    /// Skipped, not failed, where none is installed.
    @Test func aLigatureCapableProgrammingFontIsStillOfferedAndStillGridded() throws {
        let ligatureFonts = ["Fira Code", "JetBrains Mono", "Cascadia Code", "Iosevka"]
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        guard let family = ligatureFonts.first(where: { installed.contains($0) }) else {
            print("note: no ligature-capable programming font installed; nothing to check")
            return
        }
        guard Self.fontSubsystemResolves(family) else {
            print("note: the font subsystem is not resolving \(family) right now; see fontSubsystemResolves")
            return
        }
        #expect(MonospacedFontCatalog.isUsable(family: family))
        guard let device = Self.makeDevice() else { return }
        let font = TerminalFont.primary(ofSize: 24, family: family)
        let atlas = try GlyphAtlas(device: device, font: font)
        let equals = try #require(atlas.glyph(forASCII: UInt32(UInt8(ascii: "=")), style: .regular))
        let greater = try #require(atlas.glyph(forASCII: UInt32(UInt8(ascii: ">")), style: .regular))
        #expect(equals.uvRect != greater.uvRect, "\(family) ligated across two cells")
    }

    // MARK: - A family from the config file

    /// Monospaced families a Mac may have; Andale Mono and PT Mono ship with
    /// macOS, so this finds one on a clean machine.
    private static let thirdPartyCandidates = [
        "Fira Code", "JetBrains Mono", "Cascadia Code", "IBM Plex Mono",
        "Source Code Pro", "Hack", "Iosevka", "Andale Mono", "PT Mono",
    ]

    private static func installedCandidate() -> String? {
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        return thirdPartyCandidates.first { installed.contains($0) }
    }

    /// `font-family` naming an installed, verified family has to survive
    /// parsing *and* resolve to a face of that family — the regression in
    /// #372 was the parser replacing it with `system`.
    @Test func aVerifiedFamilyResolvesFromTheConfigFile() throws {
        let family = try #require(Self.installedCandidate(), "no candidate monospaced family installed")
        guard Self.fontSubsystemResolves(family) else {
            print("note: the font subsystem is not resolving \(family) right now; see fontSubsystemResolves")
            return
        }
        let parsed = Configuration.parse("font-family = \(family)\nfont-size = 13\n")
        #expect(parsed.configuration.fontFamily == family)
        #expect(parsed.unknown.isEmpty)
        #expect(TerminalFont.resolution(forFamily: family) == .resolved)

        let font = TerminalFont.primary(ofSize: parsed.configuration.fontSize, family: parsed.configuration.fontFamily)
        #expect(CTFontCopyFamilyName(font) as String == family)
        let system = TerminalFont.primary(ofSize: 13)
        #expect(CTFontCopyPostScriptName(font) as String != CTFontCopyPostScriptName(system) as String)
        // The catalog is what the settings page lists from.
        #expect(MonospacedFontCatalog.families().contains(family))
    }

    /// A family that is not installed is kept as written — installing it
    /// later makes it take — and is drawn in the system face meanwhile.
    @Test func aMissingFamilyIsKeptAndFallsBackToTheSystemFace() {
        let family = "No Such Family At All"
        let parsed = Configuration.parse("font-family = \(family)\n")
        #expect(parsed.configuration.fontFamily == family)
        #expect(TerminalFont.resolution(forFamily: family) == .missing(requested: family))
        let font = TerminalFont.primary(ofSize: 12, family: family)
        #expect(CTFontCopyPostScriptName(font) == CTFontCopyPostScriptName(TerminalFont.primary(ofSize: 12)))
    }

    /// Installed but not one width: reported as such, not as missing.
    @Test func aProportionalFamilyIsReportedAsUnfitForTheGrid() {
        #expect(TerminalFont.resolution(forFamily: "Helvetica") == .invalidForGrid(requested: "Helvetica"))
        #expect(!MonospacedFontCatalog.families().contains("Helvetica"))
    }

    /// The picker groups by where the file lives and flags a family that
    /// brings its own CJK design.
    @Test func anEntryKnowsItsOriginAndCJKCoverage() throws {
        let menlo = try #require(MonospacedFontCatalog.entry(for: "Menlo"))
        #expect(menlo.origin == .apple)
        #expect(!menlo.hasCJK)
        let pingFang = try #require(MonospacedFontCatalog.entry(for: "PingFang SC"))
        #expect(pingFang.hasCJK)
        #expect(MonospacedFontCatalog.entry(for: "No Such Family At All") == nil)
        // Every listed family describes itself, so none drops out of the picker.
        let names = NSFontManager.shared.availableFontFamilies.filter(MonospacedFontCatalog.isUsable(family:))
        #expect(MonospacedFontCatalog.families() == names.sorted())
    }

    @Test func anEmptyFamilyMeansTheSystemFace() {
        #expect(Configuration.parse("font-family =\n").configuration.fontFamily == Configuration.systemFontFamily)
        #expect(TerminalFont.resolution(forFamily: Configuration.systemFontFamily) == .resolved)
    }
}

@MainActor
struct FontDiagnosticsAndNoticeTests {
    nonisolated struct DiagnosticsCase: Sendable, CustomTestStringConvertible {
        let family: String
        let fallback: Bool
        let colorEmoji: Bool

        var testDescription: String {
            "\(family)-fallback=\(fallback)-colorEmoji=\(colorEmoji)"
        }
    }

    nonisolated private static let diagnosticsCases: [DiagnosticsCase] = [
        "No Such Family At All", "Helvetica",
    ].flatMap { family in
        [true, false].flatMap { fallback in
            [true, false].map { colorEmoji in
                DiagnosticsCase(family: family, fallback: fallback, colorEmoji: colorEmoji)
            }
        }
    }

    @Test("FontDiagnostics falls back to system monospaced and honors fallback and emoji flags",
          arguments: Self.diagnosticsCases)
    func fontDiagnosticsCoversFallbackAndEmojiMatrix(_ testCase: DiagnosticsCase) {
        var config = Configuration()
        config.fontFamily = testCase.family
        config.fontFallback = testCase.fallback
        config.emojiRendering = testCase.colorEmoji ? .color : .monochrome

        let report = FontDiagnostics(style: FontStyle(config), size: 13, scale: 2)
        let systemPrimary = CTFontCopyPostScriptName(TerminalFont.primary(ofSize: 13)) as String
        #expect(report.primary == systemPrimary)
        #expect(report.probes.map(\.character) == ["A", "界", "あ", "한", "👩🏽‍💻"] + FontDiagnostics.symbols)
        #expect(report.text.contains(report.primary))
        #expect(report.text.contains(report.dimensions))
        #expect(report.text.contains(L10n.text("font.probe.symbols")))

        let baseline = FontDiagnostics(style: FontStyle(Configuration()), size: 13, scale: 2)
        #expect(report.dimensions == baseline.dimensions)

        if !testCase.fallback {
            for character in ["界", "あ", "한", "👩🏽‍💻"] {
                let probe = report.probes.first { $0.character == character }
                #expect(probe?.names.isEmpty == true, "\(character) must report missing when fallback is off")
                #expect(probe?.label.contains(L10n.text("font.probe.missing")) == true)
            }
        }
    }

    @Test("SettingsModel reports missing, proportional, and CJK fallback notices accurately")
    func settingsModelReportsFontAndCJKNoticesAcrossValidAndInvalidFamilies() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try "font-family = Menlo\n".write(to: file, atomically: true, encoding: .utf8)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)
        #expect(model.fontStatus.kind == .none)
        #expect(!model.fontDetail.isEmpty)

        // Missing family from disk shows fontMissing + Retry and hides fontDetail.
        try "font-family = No Such Family At All\n".write(to: file, atomically: true, encoding: .utf8)
        store.reload()
        model.refresh()
        #expect(model.fontStatus.kind == .failed)
        #expect(model.fontStatus.message == L10n.format("settings.status.fontMissing", "No Such Family At All"))
        #expect(model.fontStatus.actionTitle == L10n.text("settings.status.retry"))
        #expect(model.fontDetail.isEmpty)

        // Proportional family shows fontInvalidForGrid + Retry and hides fontDetail.
        try "font-family = Helvetica\n".write(to: file, atomically: true, encoding: .utf8)
        store.reload()
        model.refresh()
        #expect(model.fontStatus.kind == .failed)
        #expect(model.fontStatus.message == L10n.format("settings.status.fontInvalidForGrid", "Helvetica"))
        #expect(model.fontStatus.actionTitle == L10n.text("settings.status.retry"))
        #expect(model.fontDetail.isEmpty)

        func loadCJK(_ family: String, fallback: Bool = true) throws {
            try "font-fallback = \(fallback)\nfont-family-cjk = \(family)\n".write(
                to: file, atomically: true, encoding: .utf8)
            store.reload()
            model.refresh()
            #expect(model.configuration.cjkFontFamily == family)
            #expect(model.configuration.fontFallback == fallback)
        }

        try loadCJK("No Such CJK", fallback: false)
        #expect(model.cjkFontNotice.isEmpty)

        for badCJK in ["No Such CJK", "Menlo"] {
            try loadCJK(badCJK)
            #expect(model.cjkFontNotice == L10n.format("settings.status.cjkFontUnavailable", badCJK))
        }

        // Both Hiragino families are unconditional positive fixtures, as in cjkFontIsVerified.
        for goodCJK in [Configuration.automaticCJKFontFamily, "Hiragino Sans", "Hiragino Mincho ProN"] {
            try loadCJK(goodCJK)
            #expect(model.cjkFontNotice.isEmpty, "\(goodCJK) should clear CJK notice")
        }

        let family = "PingFang SC"
        let usable = coreTextHasCJKOutlines(for: family)
        try loadCJK(family)
        if usable {
            #expect(model.cjkFontNotice.isEmpty, "PingFang SC should clear CJK notice")
        } else {
            #expect(model.cjkFontNotice == L10n.format("settings.status.cjkFontUnavailable", family))
        }
    }

    // A downloadable face may resolve by name and map Han without exposing outlines.
    // Check Core Text independently of the catalog and its cached verdict.
    private func coreTextHasCJKOutlines(for family: String) -> Bool {
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let face = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
        let tables: [CTFontTableTag] = [
            CTFontTableTag(kCTFontTableGlyf), CTFontTableTag(kCTFontTableCFF), 0x4346_4632, // CFF2
        ]
        let hasCJK = "日あ한".utf16.contains { character in
            var code = character
            var glyph = CGGlyph()
            return CTFontGetGlyphsForCharacters(face, &code, &glyph, 1) && glyph != 0
        }
        let hasOutlines = tables.contains { CTFontCopyTable(face, $0, []) != nil }
        return CTFontCopyFamilyName(face) as String == family && hasCJK && hasOutlines
            && !CTFontGetSymbolicTraits(face).contains(.traitColorGlyphs)
    }
}
