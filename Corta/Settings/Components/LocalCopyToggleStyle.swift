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

/// Route Space to the focused switch only. The search field and its field
/// editor retain their normal handling of spaces and marked text.
struct LocalCopyToggleStyle: ToggleStyle {
    func makeBody(configuration: ToggleStyleConfiguration) -> some View {
        HStack {
            configuration.label
                .contentShape(Rectangle())
                .onTapGesture { configuration.isOn.toggle() }
            Spacer()
            LocalCopySwitch(isOn: configuration.$isOn).fixedSize()
        }
    }
}

private struct LocalCopySwitch: NSViewRepresentable {
    @Binding var isOn: Bool

    final class Control: NSSwitch {
        var update: ((Bool) -> Void)?

        @objc func changed() { update?(state == .on) }

        override func keyDown(with event: NSEvent) {
            guard event.keyCode == 49, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
            else { return super.keyDown(with: event) }
            guard isEnabled, !event.isARepeat else { return }
            state = state == .on ? .off : .on
            sendAction(action, to: target)
        }

        override func keyUp(with event: NSEvent) {
            if event.keyCode != 49 { super.keyUp(with: event) }
        }
    }

    func makeNSView(context: Context) -> Control {
        let control = Control()
        control.target = control
        control.action = #selector(Control.changed)
        control.setAccessibilityLabel(L10n.text("settings.label.copyOnSelectLocalOnly"))
        control.setAccessibilityHelp(L10n.text("settings.help.copyOnSelectLocalOnly"))
        control.setAccessibilityIdentifier("copy-on-select-local-only")
        return control
    }

    func updateNSView(_ control: Control, context: Context) {
        control.isEnabled = context.environment.isEnabled
        control.state = isOn ? .on : .off
        control.update = { isOn = $0 }
    }
}
