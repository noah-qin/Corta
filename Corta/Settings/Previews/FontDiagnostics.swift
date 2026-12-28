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

/// Probe the same cascade, script-specific faces and shaper as the glyph atlas.
/// No terminal history, font enumeration or external report is involved.
struct FontDiagnostics {
    struct Probe {
        let character: String
        let names: [String]
        let fallback: Bool

        var label: String {
            let status = names.isEmpty ? L10n.text("font.probe.missing") :
                (fallback ? L10n.text("font.probe.fallback") : L10n.text("font.probe.primary"))
            let code = character.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ")
            return "\(character)  \(code)  \(status)  \(names.joined(separator: ", "))"
        }
    }

    static let symbols = ["\u{F120}", "\u{F09B}", "\u{F013}"]
    let primary: String
    let dimensions: String
    let probes: [Probe]

    init(style: FontStyle, size: CGFloat, scale: CGFloat) {
        let font = style.font(ofSize: size)
        let options = style.options
        let metrics = CellMetrics(font: font, scale: scale, lineSpacing: options.lineSpacing).scaled(by: scale)
        primary = CTFontCopyPostScriptName(font) as String
        dimensions = String(format: "%g pt · %g × %g px", Double(size),
                            Double(metrics.cellWidth), Double(metrics.cellHeight))
        let pixels = CTFontGetSize(font) * scale
        let base = TerminalFont.pinningCascadeList(font, size: pixels, cjk: options.cjkFamily)
        let kana = TerminalFont.pinningCascadeList(base, size: pixels, lead: .japanese, cjk: options.cjkFamily)
        let hangul = TerminalFont.pinningCascadeList(base, size: pixels, lead: .korean, cjk: options.cjkFamily)
        probes = (["A", "界", "あ", "한", "👩🏽‍💻"] + Self.symbols).map { character in
            let face = GlyphAtlas.requestedFont(
                for: character.unicodeScalars.first?.value ?? 0, base: base, kana: kana, hangul: hangul)
            var hits = 0
            let result = GlyphAtlas.shape(character, requested: face, options: options, fallbackHits: &hits)
            let names = result.runs.map { CTFontCopyPostScriptName($0.font) as String }
            return Probe(character: character, names: names, fallback: hits > 0)
        }
    }

    var text: String {
        let split = probes.count - Self.symbols.count
        return (["\(primary) · \(dimensions)", ""] + probes.prefix(split).map(\.label)
            + ["", L10n.text("font.probe.symbols")] + probes.suffix(Self.symbols.count).map(\.label))
            .joined(separator: "\n")
    }
}

extension AppDelegate {
    @objc func showFontDiagnostics(_ sender: Any?) {
        let window = NSApp.keyWindow
        let pane = window?.terminalSplit?.focusedPane
        let config = ConfigurationStore.shared.configuration
        let report = FontDiagnostics(
            style: pane?.fontStyle ?? FontStyle(config), size: pane?.fontSize ?? CGFloat(config.fontSize),
            scale: window?.backingScaleFactor ?? 1)
        let alert = NSAlert()
        alert.messageText = L10n.text("font.probe.title")
        alert.informativeText = report.text
        alert.present(for: window) { _ in }
    }
}
