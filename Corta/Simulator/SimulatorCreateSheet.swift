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

import CortaIPC
import SwiftUI

/// Native macOS Liquid Glass sheet for creating a new iOS simulator
/// (`xcrun simctl create`) or Android Virtual Device (written directly to
/// `~/.android/avd`). Uses `CortaGlassFormCard` so all fields always stay
/// visible at full height inside `NSHostingController`.
struct SimulatorCreateSheet: View {
    let onCreated: (String) -> Void
    let onCancel: () -> Void

    @State private var catalog = SimulatorCreateCatalog()
    @State private var selectedAndroidPresetID: String = AndroidDevicePreset.presets[0].id
    @State private var editedName: String?
    @State private var isCreating = false
    @State private var issue: SimulatorIssue?

    // Leave room for the API, architecture and distribution in one aligned column.
    private var fieldWidth: CGFloat { platform == .android ? 280 : 240 }

    private var platform: SimulatorCreateCatalog.Platform { catalog.platform }

    private var selectedAndroidPreset: AndroidDevicePreset {
        AndroidDevicePreset.presets.first(where: { $0.id == selectedAndroidPresetID })
            ?? AndroidDevicePreset.presets[0]
    }

    private var iPhoneTypes: [SimulatorDeviceType] {
        catalog.models.filter { $0.productFamily == "iPhone" }
    }

    private var iPadTypes: [SimulatorDeviceType] {
        catalog.models.filter { $0.productFamily == "iPad" }
    }

    private var suggestedName: String {
        platform == .android ? selectedAndroidPreset.name : (catalog.selectedModel?.name ?? "")
    }

    private var effectiveName: String {
        let trimmed = editedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? suggestedName : trimmed
    }

    private var canCreate: Bool {
        !isCreating && catalog.hasCurrentSelection && !effectiveName.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: CortaDesign.Spacing.row) {
                Text(L10n.text("simulator.create.title"))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                CortaGlassSegmentedControl(
                    selection: $catalog.platform,
                    options: [
                        .init(selection: .ios, title: "iOS"),
                        .init(selection: .android, title: "Android"),
                    ],
                    accessibilityLabel: L10n.text("simulator.create.platform"),
                    height: 22
                )
                .frame(width: 152)
                .disabled(isCreating)
            }

            if catalog.status == .idle {
                HStack(spacing: CortaDesign.Spacing.item) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.text("simulator.create.loading"))
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12.5))
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 36)
            } else {
                catalogNotice
            }

            if catalog.status == .available || hasCachedResults {
                catalogForm
                    .disabled(isCreating || !catalog.status.isCurrent)
            }

            if let issue {
                SimulatorIssueView(issue: issue)
            }

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button(L10n.text("simulator.aiRules.refresh")) {
                        issue = nil
                        catalog.refresh()
                    }
                    .cortaSecondaryGlassButton()
                    .disabled(isCreating || catalog.status == .idle)
                    Spacer()
                    Button(L10n.text("common.cancel")) {
                        onCancel()
                    }
                    .cortaSecondaryGlassButton()
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCreating)

                    Button {
                        createSimulator()
                    } label: {
                        if isCreating {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(L10n.text("simulator.create.create"))
                            }
                        } else {
                            Text(L10n.text("simulator.create.create"))
                        }
                    }
                    .cortaPrimaryGlassButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
                }
            }
        }
        .padding(CortaDesign.Spacing.sheet)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: catalog.revision) {
            await catalog.loadIOS {
                async let runtimes = SimctlManager.listRuntimes()
                async let types = SimctlManager.listDeviceTypes()
                return try await (runtimes, types)
            }
        }
        .task(id: catalog.revision) {
            await catalog.loadAndroid {
                try await Task.detached(priority: .userInitiated) { () throws -> [AndroidSystemImage]? in
                    guard let sdk = AndroidSDKLocator.locate() else { return nil }
                    return try AndroidSDKLocator.installedSystemImages(in: sdk.sdkRoot)
                }.value
            }
        }
        .onChange(of: platform) { _, _ in issue = nil }
    }
}

extension SimulatorCreateSheet {
    @ViewBuilder private var catalogNotice: some View {
        switch catalog.status {
        case .failed, .missingTools:
            SimulatorInventoryNotice(
                title: platform == .ios ? "iOS" : "Android", status: catalog.status, cached: hasCachedResults)
        case .empty:
            emptyNotice(platform == .ios ? L10n.text("simulator.create.noRuntimes")
                : L10n.text("simulator.create.noSystemImages"))
        case .available:
            if platform == .ios, catalog.selectedRuntime != nil, catalog.models.isEmpty {
                emptyNotice(L10n.text("simulator.create.noModels"))
            }
        case .idle:
            EmptyView()
        }
    }

    private func emptyNotice(_ message: String) -> some View {
        CortaGlassFormCard {
            Text(verbatim: message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .padding(CortaDesign.Spacing.section)
        }
    }

    private var chooseOption: some View {
        Text(L10n.text("ui.connect.identityChoose")).tag("")
    }

    private var hasCachedResults: Bool {
        if case .failed(_, cached: true) = catalog.status { return true }
        return false
    }

    @ViewBuilder private var catalogForm: some View {
        if platform == .android {
            CortaGlassFormCard {
                formRow(label: L10n.text("simulator.create.name")) {
                    nameField(prompt: selectedAndroidPreset.name)
                }
                Divider().padding(.horizontal, 14)
                formRow(label: L10n.text("simulator.create.systemImage")) {
                    Picker(L10n.text("simulator.create.systemImage"), selection: $catalog.imageID) {
                        if catalog.imageID.isEmpty { chooseOption }
                        ForEach(catalog.images) { image in
                            Text(verbatim: image.pickerTitle).tag(image.id)
                        }
                    }
                    .labelsHidden()
                    .help(catalog.selectedImage?.displayName ?? "")
                    .accessibilityValue(catalog.selectedImage?.displayName ?? "")
                    .frame(width: fieldWidth, alignment: .trailing)
                }
                Divider().padding(.horizontal, 14)
                formRow(label: L10n.text("simulator.create.deviceProfile")) {
                    Picker(L10n.text("simulator.create.deviceProfile"), selection: $selectedAndroidPresetID) {
                        ForEach(AndroidDevicePreset.presets) { preset in
                            Text(verbatim: preset.name).tag(preset.id)
                        }
                    }
                    .labelsHidden()
                    .help(selectedAndroidPreset.name)
                    .frame(width: fieldWidth, alignment: .trailing)
                }
            }
        } else {
            CortaGlassFormCard {
                formRow(label: L10n.text("simulator.create.name")) {
                    nameField(prompt: catalog.selectedModel?.name ?? "")
                }
                Divider().padding(.horizontal, 14)
                formRow(label: L10n.text("simulator.create.osVersion")) {
                    Picker(L10n.text("simulator.create.osVersion"), selection: $catalog.selectedRuntimeID) {
                        if catalog.selectedRuntimeID.isEmpty { chooseOption }
                        ForEach(catalog.runtimes) { runtime in
                            Text(runtime.name).tag(runtime.identifier)
                        }
                    }
                    .labelsHidden()
                    .help(catalog.selectedRuntime?.name ?? "")
                    .frame(width: fieldWidth, alignment: .trailing)
                }
                Divider().padding(.horizontal, 14)
                formRow(label: L10n.text("simulator.create.model")) {
                    Picker(L10n.text("simulator.create.model"), selection: $catalog.modelID) {
                        if catalog.modelID.isEmpty { chooseOption }
                        if !iPhoneTypes.isEmpty {
                            Section("iPhone") {
                                ForEach(iPhoneTypes) { type in
                                    Text(type.name).tag(type.identifier)
                                }
                            }
                        }
                        if !iPadTypes.isEmpty {
                            Section("iPad") {
                                ForEach(iPadTypes) { type in
                                    Text(type.name).tag(type.identifier)
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .disabled(catalog.models.isEmpty)
                    .help(catalog.selectedModel?.name ?? "")
                    .frame(width: fieldWidth, alignment: .trailing)
                }
            }
        }
    }

    private func formRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: CortaDesign.Spacing.row) {
            Text(label)
                .font(.system(size: 13))
            Spacer(minLength: 8)
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, CortaDesign.Spacing.row)
    }

    private func nameField(prompt: String) -> some View {
        TextField(
            L10n.text("simulator.create.name"),
            text: Binding(
                get: { editedName ?? suggestedName },
                set: { editedName = $0 }),
            prompt: Text(verbatim: prompt)
        )
        .labelsHidden()
        .accessibilityLabel(L10n.text("simulator.create.name"))
        .textFieldStyle(.plain)
        .font(.system(size: 12.5))
        .padding(.horizontal, 10)
        .frame(width: fieldWidth, height: CortaDesign.Metrics.target)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65),
            in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)
                .strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.75)
        }
    }

    private func createSimulator() {
        guard canCreate else { return }
        let nameToCreate = effectiveName
        isCreating = true
        issue = nil
        if platform == .android {
            guard let image = catalog.selectedImage else {
                isCreating = false
                return
            }
            let preset = selectedAndroidPreset
            Task {
                do {
                    let udid = try await AndroidEmulatorManager.createAVD(
                        name: nameToCreate,
                        preset: preset,
                        systemImage: image)
                    isCreating = false
                    onCreated(udid)
                } catch {
                    isCreating = false
                    issue = SimulatorIssue(error, context: .create)
                }
            }
            return
        }
        guard let runtime = catalog.selectedRuntime, let model = catalog.selectedModel else {
            isCreating = false
            return
        }
        Task {
            do {
                let udid = try await SimctlManager.createDevice(
                    name: nameToCreate,
                    deviceTypeIdentifier: model.identifier,
                    runtimeIdentifier: runtime.identifier)
                isCreating = false
                onCreated(udid)
            } catch {
                isCreating = false
                issue = SimulatorIssue(error, context: .create)
            }
        }
    }
}
