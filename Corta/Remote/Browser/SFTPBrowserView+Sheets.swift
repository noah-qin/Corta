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

/// The browser's sheets: a transfer conflict, and naming a new folder or a rename.
extension SFTPBrowserView {
    // MARK: - Conflict sheet

    struct ConflictSheet: View {
        let prompt: SFTPBrowserModel.ConflictPrompt
        let model: SFTPBrowserModel

        var body: some View {
            VStack(alignment: .leading, spacing: CortaDesign.Spacing.row) {
                Text(L10n.text("sftp.conflict.title"))
                    .font(.headline)
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack {
                    Button(L10n.text("sftp.conflict.skip")) {
                        model.resolveConflict(prompt.id, choice: .skip)
                    }
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(L10n.text("sftp.conflict.keepBoth")) {
                        model.resolveConflict(prompt.id, choice: .keepBoth)
                    }
                    if prompt.canResume {
                        Button(L10n.text("sftp.conflict.resume")) {
                            model.resolveConflict(prompt.id, choice: .resume)
                        }
                    }
                    Divider().frame(height: CortaDesign.Metrics.compactTarget)
                    Button(L10n.text("sftp.conflict.overwrite"), role: .destructive) {
                        model.resolveConflict(prompt.id, choice: .overwrite)
                    }
                }
                .cortaSecondaryGlassButton()
            }
            .padding(CortaDesign.Spacing.compactSheet)
            .frame(minWidth: 420)
        }

        private var message: String {
            let key =
                prompt.partialOnly
                ? "sftp.conflict.message.partial" : "sftp.conflict.message.destination"
            return L10n.format(
                key, prompt.path, prompt.destinationDescription, prompt.sourceDescription)
        }
    }

    // MARK: - New directory / rename sheet

    struct TextPromptSheet: View {
        let prompt: SFTPBrowserModel.TextPrompt
        let model: SFTPBrowserModel
        @State private var text: String

        init(prompt: SFTPBrowserModel.TextPrompt, model: SFTPBrowserModel) {
            self.prompt = prompt
            self.model = model
            _text = State(initialValue: prompt.initialText)
        }

        private var canSubmit: Bool {
            SFTPBrowserModel.validPromptName(text)
                && text.trimmingCharacters(in: .whitespaces) != prompt.initialText
        }

        private func submit() {
            guard canSubmit else { return }
            model.commitTextPrompt(text, id: prompt.id)
        }

        var body: some View {
            VStack(alignment: .leading, spacing: CortaDesign.Spacing.row) {
                Text(prompt.title)
                    .font(.headline)
                Text(prompt.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(prompt.message, text: $text)
                    .labelsHidden()
                    .accessibilityLabel(prompt.message)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                if !text.isEmpty && !SFTPBrowserModel.validPromptName(text) {
                    Text(L10n.text("sftp.name.invalid")).font(.callout)
                        .foregroundStyle(CortaDesign.Colors.statusError)
                }
                HStack {
                    Spacer()
                    Button(L10n.text("common.cancel")) {
                        if model.textPrompt?.id == prompt.id { model.textPrompt = nil }
                    }
                        .cortaSecondaryGlassButton()
                        .keyboardShortcut(.cancelAction)
                    Button(prompt.title, action: submit)
                        .disabled(!canSubmit)
                        .cortaPrimaryGlassButton()
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(CortaDesign.Spacing.compactSheet)
            .frame(minWidth: 320)
        }
    }
}

extension SFTPBrowserView {
    /// Finder's dates: "Today at 20:00", "Yesterday at 09:12", then the date.
    static let modified: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}
