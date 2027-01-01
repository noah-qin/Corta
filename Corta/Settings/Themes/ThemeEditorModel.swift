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
import Observation

/// An unsaved draft: previews never change the live configuration. Saving
/// uses the same atomic file/rollback path as every other setting.
@MainActor @Observable final class ThemeEditorModel: Identifiable {
    let id = UUID()
    let themeID: String
    let baseline: Theme?
    let base: Theme
    var displayName: String
    var dark: Theme.Variant
    var light: Theme.Variant
    var revision = 0
    private(set) var invalidFields: Set<Int> = []
    var isDark = true {
        didSet { if oldValue != isDark { invalidFields.removeAll() } }
    }
    /// The appearance the saved theme is chosen for; nil chooses it for both.
    var selectsForDark: Bool?
    var error: String?

    init(source: Theme, editing: Bool) {
        themeID = editing ? source.name : "custom-" + UUID().uuidString.lowercased()
        baseline = editing ? source : nil
        base = source
        displayName = editing ? source.displayName : source.displayName + " " + L10n.text("theme.copySuffix")
        dark = source.dark
        light = source.light
    }

    var draft: Theme {
        Theme(
            name: themeID, displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines), dark: dark,
            light: light)
    }
    var nameError: String? {
        let name = draft.displayName
        if name.isEmpty { return L10n.text("settings.themeNameRequired") }
        if name.count > 80 { return L10n.text("settings.themeNameLong") }
        if name.contains("#") || name.contains(where: \.isNewline) {
            return L10n.text("theme.invalidName")
        }
        return nil
    }

    var canSave: Bool { nameError == nil && invalidFields.isEmpty }

    func setHex(_ text: String, at index: Int) {
        guard let color = Theme.color(text) else {
            invalidFields.insert(index)
            return
        }
        setColor(index, color)
    }

    var variant: Theme.Variant { isDark ? dark : light }

    func color(_ index: Int) -> SIMD4<Float> {
        switch index {
        case 0: variant.foreground
        case 1: variant.background
        case 2: variant.cursor
        default: variant.ansi[index - 3]
        }
    }
    func setColor(_ index: Int, _ color: SIMD4<Float>) {
        guard color.x.isFinite, color.y.isFinite, color.z.isFinite else { return }
        let color = SIMD4<Float>(min(1, max(0, color.x)), min(1, max(0, color.y)), min(1, max(0, color.z)), 1)
        invalidFields.remove(index)
        var variant = variant
        switch index {
        case 0: variant.foreground = color
        case 1: variant.background = color
        case 2: variant.cursor = color
        default: variant.ansi[index - 3] = color
        }
        if isDark { dark = variant } else { light = variant }
    }
    func restoreVariant() {
        invalidFields.removeAll()
        revision += 1
        if isDark { dark = base.dark } else { light = base.light }
    }

    @discardableResult func save(to store: ConfigurationStore = .shared) -> Bool {
        guard canSave else { return false }
        let value = draft
        let side = selectsForDark
        var conflict = false
        // update refreshes from disk before invoking the mutation. The file
        // watcher may not have delivered a concurrent edit yet.
        let saved = store.update(retainFailedEdit: false) { [baseline] config in
            guard config.customThemes.first(where: { $0.name == value.name }) == baseline else {
                conflict = true
                return
            }
            config.customThemes.removeAll { $0.name == value.name }
            config.customThemes.append(value)
            if let side { config.setTheme(value.name, dark: side) } else { config.setTheme(value.name) }
        }
        if conflict {
            error = L10n.text("theme.conflict")
            return false
        }
        guard saved else {
            error = store.lastWriteError?.localizedDescription ?? L10n.text("theme.saveFailed")
            return false
        }
        error = nil
        return true
    }
}
