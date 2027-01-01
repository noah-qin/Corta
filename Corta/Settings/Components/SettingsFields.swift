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

/// The open-file command, validated when the edit is *finished*.
///
/// A text binding writes per keystroke, and the model validates and trims
/// every write: an unclosed `{` was refused and the field snapped back, so
/// `{file}` could not be typed one character at a time, and a trailing
/// space was trimmed away before the next word could follow it — only a
/// paste of the whole command ever got through. The draft lives here until
/// Return or focus loss commits it. An edit that arrives from the config
/// file replaces a draft the user has not touched; a draft they have is
/// theirs until they commit it.
struct OpenFileCommandField: View {
    let model: SettingsModel
    @State private var draft: String
    /// What the file said when the draft last agreed with it; a draft that
    /// differs is the user's unfinished edit.
    @State private var synced: String
    @FocusState private var isEditing: Bool

    init(model: SettingsModel) {
        self.model = model
        _draft = State(initialValue: model.openFileCommand)
        _synced = State(initialValue: model.openFileCommand)
    }

    var body: some View {
        TextField("", text: $draft)
            .labelsHidden()
            .focused($isEditing)
            .onSubmit(commit)
            .onChange(of: isEditing) { _, editing in
                if !editing { commit() }
            }
            .onChange(of: model.openFileCommand) { _, value in
                if draft == synced { draft = value }
                synced = value
            }
            // The page can go away without resigning focus first.
            .onDisappear(perform: commit)
    }

    private func commit() {
        guard draft != synced else { return }
        model.setOpenFileCommand(draft)
        // A refused or trimmed value reads back as what the file holds.
        synced = model.openFileCommand
        draft = synced
    }
}

/// `agent-processes`, validated when the edit is finished, for the reason
/// `OpenFileCommandField` gives: a name half typed is not a name.
struct AgentProcessesField: View {
    let model: SettingsModel
    @State private var draft: String
    @State private var synced: String
    @FocusState private var isEditing: Bool

    init(model: SettingsModel) {
        self.model = model
        _draft = State(initialValue: model.configuration.agentProcesses)
        _synced = State(initialValue: model.configuration.agentProcesses)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            TextField("", text: $draft, prompt: Text(verbatim: "my-agent, another-agent"))
                .labelsHidden()
                .focused($isEditing)
                .accessibilityIdentifier("agent-processes")
                .onSubmit(commit)
                .onChange(of: isEditing) { _, editing in
                    if !editing { commit() }
                }
                .onChange(of: model.configuration.agentProcesses) { _, value in
                    if draft == synced { draft = value }
                    synced = value
                }
                .onDisappear(perform: commit)
            switch Configuration.validateAgentProcesses(draft) {
            case .invalid:
                Text(L10n.text("settings.status.agentProcesses"))
                    .font(.caption)
                    .foregroundStyle(CortaDesign.Colors.statusError)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agent-processes-error")
            case .valid(_, let longNames) where !longNames.isEmpty:
                Text(L10n.format(
                    "settings.warning.agentProcessesMacOSLimit",
                    longNames.joined(separator: ", ")))
                    .font(.caption)
                    .foregroundStyle(CortaDesign.Colors.statusBusy)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agent-processes-warning")
            case .valid:
                EmptyView()
            }
        }
    }

    private func commit() {
        guard draft != synced else { return }
        model.setAgentProcesses(draft)
        // A refused value reads back as what the file holds.
        synced = model.configuration.agentProcesses
        draft = synced
    }
}

/// A draft commits only on Return or blur, so partial hex values never reach the file.
struct InputSourceColorField: View {
    let value: String
    let direct: Bool
    let model: SettingsModel
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(L10n.text(direct ? "inputSource.color.direct" : "inputSource.color.ime")) {
            HStack(spacing: 8) {
                if let color = Theme.color(value) {
                    Circle().fill(Color(themeColor: color)).frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                TextField("", text: $draft, prompt: Text(L10n.text("inputSource.color.system")))
                    .labelsHidden()
                    .frame(width: 110)
                    .focused($focused)
                    .accessibilityIdentifier(direct ? "input-source-direct-color" : "input-source-ime-color")
                    .onSubmit { commit() }
                    .onChange(of: focused) { _, active in if !active { commit() } }
                    .onAppear { draft = value }
                    .onChange(of: value) { _, newValue in if !focused { draft = newValue } }
                    .help(L10n.text("inputSource.color.help"))
            }
        }
    }

    private func commit() {
        model.setInputSourceColor(draft.trimmingCharacters(in: .whitespaces), direct: direct)
        draft = direct ? model.inputSourceDirectColor : model.inputSourceIMEColor
    }
}

/// `status-network-interface`, committed on Return, blur or the page going
/// away, as the other text fields are: committed on Return alone, a name
/// typed and then clicked away from was silently dropped.
struct StatusNetworkInterfaceField: View {
    @Bindable var model: SettingsModel
    @State private var draft = "auto"
    @State private var synced = "auto"
    @FocusState private var isEditing: Bool

    var body: some View {
        LabeledContent(L10n.text("status.interface")) {
            TextField("", text: $draft).labelsHidden().frame(width: 180)
                .focused($isEditing)
                .accessibilityIdentifier("status-network-interface")
                .onSubmit(commit)
                .onChange(of: isEditing) { _, editing in
                    if !editing { commit() }
                }
                .onAppear {
                    draft = model.statusNetworkInterface
                    synced = draft
                }
                .onChange(of: model.statusNetworkInterface) { _, name in
                    if draft == synced { draft = name }
                    synced = name
                }
                .onDisappear(perform: commit)
                .help(L10n.text("status.network.help"))
        }
    }

    private func commit() {
        guard draft != synced else { return }
        model.setStatusNetworkInterface(draft)
        // A refused or normalised value reads back as what the file holds.
        synced = model.statusNetworkInterface
        draft = synced
    }
}

/// A font family menu: the default first, then the catalog's families
/// grouped as Apple's or the user's. The font and CJK font pickers.
struct FontFamilyPicker: View {
    let title: String
    let selection: Binding<String>
    /// What the default reads as in the file: `system`, `auto`.
    let defaultTag: String
    let defaultLabel: String
    let entries: [MonospacedFontCatalog.Entry]

    var body: some View {
        Picker(title, selection: selection) {
            Text(defaultLabel).tag(defaultTag)
            // A configured family the list lacks — not installed, not
            // verified, or not measured yet — still shows as chosen.
            if selection.wrappedValue != defaultTag && !entries.contains(where: { $0.name == selection.wrappedValue }) {
                Text(selection.wrappedValue).tag(selection.wrappedValue)
            }
            let apple = entries.filter { $0.origin == .apple }
            if !apple.isEmpty {
                Section(L10n.text("settings.font.group.apple")) {
                    ForEach(apple, id: \.name) { Text($0.name).tag($0.name) }
                }
            }
            let user = entries.filter { $0.origin != .apple }
            if !user.isEmpty {
                Section(L10n.text("settings.font.group.user")) {
                    ForEach(user, id: \.name) { Text($0.name).tag($0.name) }
                }
            }
        }
    }
}

/// Keep partial numbers out of the write queue. TextField(value:format:)
/// can publish on each edit and again on blur, replacing the clamp notice.
struct SettingsNumberField: View {
    let model: SettingsModel
    let label: String
    let width: CGFloat
    let range: ClosedRange<Int>
    private let current: () -> Double
    let apply: (Double) -> Bool

    private struct Draft {
        let original: Double
        let text: String
    }

    @State private var draft: Draft?
    @FocusState private var editing: Bool

    init(
        _ model: SettingsModel, label: String, width: CGFloat, range: ClosedRange<Int>,
        value: KeyPath<Configuration, Int>, set: @escaping (Int) -> Void
    ) {
        self.model = model
        self.label = L10n.text(label)
        self.width = width
        self.range = range
        current = { Double(model.configuration[keyPath: value]) }
        apply = { number in
            guard let integer = Int(exactly: number) else { return false }
            set(integer)
            return true
        }
    }

    init(threshold model: SettingsModel) {
        self.model = model
        label = L10n.text("settings.label.longerThan")
        width = 54
        let bounds = Configuration.notificationThresholdRange
        range = Int(bounds.lowerBound)...Int(bounds.upperBound)
        current = { model.notificationThreshold }
        apply = { model.setNotificationThreshold($0); return true }
    }

    var body: some View {
        let value = current()
        TextField(label, text: Binding(
            get: { draft?.text ?? value.formatted() },
            set: { draft = Draft(original: draft?.original ?? value, text: $0) }))
            .labelsHidden()
            .frame(width: width)
            .multilineTextAlignment(.trailing)
            .focused($editing)
            .onSubmit(commit)
            .onChange(of: editing) { _, active in if !active { commit() } }
            .onDisappear(perform: commit)
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        submit(draft.text, original: draft.original)
    }

    func submit(_ text: String, original: Double) {
        // A reset or file reload can reach the model before the old page
        // disappears. Only a change to this particular field invalidates it.
        let latest = current()
        guard latest == original else {
            guard model.saveStatus.kind != .failed else { return }
            let message = "\(label) · \(original.formatted()) → \(latest.formatted())"
            model.commit { _ in message }
            return
        }
        guard text != latest.formatted() else { return }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        if let number = formatter.number(from: text)?.doubleValue, number.isFinite, apply(number) { return }
        guard model.saveStatus.kind != .failed else { return }
        let message = "\(label) · \(range.lowerBound.formatted())–\(range.upperBound.formatted())"
        model.commit { _ in message }
    }
}
