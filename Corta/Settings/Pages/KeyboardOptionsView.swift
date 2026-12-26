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

import SwiftUI

struct KeyboardOptionsView: View {
    @Bindable var model: SettingsModel
    @State private var invalid = false

    var body: some View {
        optionRow(.leftOption, \.leftOption)
        optionRow(.rightOption, \.rightOption)
        LabeledContent(L10n.text("keyboard.recall")) {
            ShortcutRecorder(
                commandTitle: L10n.text("keyboard.recall"), value: model.recallHotKey, physical: true
            ) { key in
                if let key, !RecallHotKey.isRegistrable(key)
                    || TerminalRecall.conflicts(key, in: model.configuration)
                    || AppDelegate.hasFixedMenuShortcut(key) {
                    invalid = true
                    return
                }
                if key == model.recallHotKey { TerminalRecall.shared.sync() }
                invalid = false
                model.set(\.recallHotKey, key)
            }
        }
        .settingTarget(.recallHotKey)
        if invalid || model.recallHotKey != TerminalRecall.shared.registered {
            Text(L10n.text("keyboard.recall.unavailable")).font(.caption).foregroundStyle(.orange)
        } else {
            Text(L10n.text("keyboard.recall.help")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func optionRow(_ setting: Setting, _ path: WritableKeyPath<Configuration, Configuration.OptionBehavior>)
        -> some View
    {
        Picker(L10n.text(setting.details.title), selection: Binding(
            get: { model.configuration[keyPath: path] },
            set: { model.set(path, $0) })
        ) {
            ForEach(Configuration.OptionBehavior.allCases, id: \.self) { option in
                Text(L10n.text("keyboard.option.\(option.rawValue)")).tag(option)
            }
        }
        .settingTarget(setting)
    }
}
