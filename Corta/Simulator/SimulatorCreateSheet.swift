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
    enum CreatePlatform: String, CaseIterable, Identifiable {
        case ios
        case android
        var id: String { rawValue }
    }

    let onCreated: (String) -> Void
    let onCancel: () -> Void

    @State private var platform: CreatePlatform = .ios
    @State private var runtimes: [SimulatorRuntime] = []
    @State private var allDeviceTypes: [SimulatorDeviceType] = []
    @State private var selectedRuntimeID: String = ""
    @State private var selectedDeviceTypeID: String = ""
    @State private var androidImages: [AndroidSystemImage] = []
    @State private var selectedAndroidImageID: String = ""
    @State private var selectedAndroidPresetID: String = AndroidDevicePreset.presets[0].id
    @State private var deviceName: String = ""
    @State private var didManuallyEditName = false
    @State private var isLoading = true
    @State private var isCreating = false
    @State private var errorMessage: String?

    // Leave room for the API, architecture and distribution in one aligned column.
    private var fieldWidth: CGFloat { platform == .android ? 280 : 240 }

    private var selectedAndroidImage: AndroidSystemImage? {
        androidImages.first(where: { $0.id == selectedAndroidImageID })
    }

    private var selectedAndroidPreset: AndroidDevicePreset {
        AndroidDevicePreset.presets.first(where: { $0.id == selectedAndroidPresetID })
            ?? AndroidDevicePreset.presets[0]
    }

    private var selectedRuntime: SimulatorRuntime? {
        runtimes.first(where: { $0.identifier == selectedRuntimeID })
    }

    private var availableDeviceTypes: [SimulatorDeviceType] {
        guard let runtime = selectedRuntime, !runtime.supportedDeviceTypeIdentifiers.isEmpty else {
            return allDeviceTypes
        }
        let filtered = allDeviceTypes.filter { runtime.supportedDeviceTypeIdentifiers.contains($0.identifier) }
        return filtered.isEmpty ? allDeviceTypes : filtered
    }

    private var iPhoneTypes: [SimulatorDeviceType] {
        availableDeviceTypes.filter { $0.productFamily == "iPhone" }
    }

    private var iPadTypes: [SimulatorDeviceType] {
        availableDeviceTypes.filter { $0.productFamily == "iPad" }
    }

    private var selectedDeviceType: SimulatorDeviceType? {
        availableDeviceTypes.first(where: { $0.identifier == selectedDeviceTypeID })
    }

    private var effectiveName: String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return platform == .android ? selectedAndroidPreset.name : (selectedDeviceType?.name ?? "")
    }

    private var canCreate: Bool {
        guard !isLoading, !isCreating, !effectiveName.isEmpty else { return false }
        if platform == .android {
            return selectedAndroidImage != nil
        }
        return selectedRuntime != nil && selectedDeviceType != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: CortaDesign.Spacing.row) {
                Text(L10n.text("simulator.create.title"))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                if !isLoading {
                    CortaGlassSegmentedControl(
                        selection: $platform,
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
            }

            if isLoading {
                HStack(spacing: CortaDesign.Spacing.item) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.text("simulator.create.loading"))
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12.5))
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 36)
            } else if platform == .ios && runtimes.isEmpty {
                CortaGlassFormCard {
                    Text(L10n.text("simulator.create.noRuntimes"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(CortaDesign.Spacing.section)
                }
            } else if platform == .android && androidImages.isEmpty {
                CortaGlassFormCard {
                    Text(L10n.text("simulator.create.noSystemImages"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(CortaDesign.Spacing.section)
                }
            } else if platform == .android {
                CortaGlassFormCard {
                    formRow(label: L10n.text("simulator.create.name")) {
                        nameField(prompt: selectedAndroidPreset.name)
                    }
                    Divider().padding(.horizontal, 14)
                    formRow(label: L10n.text("simulator.create.systemImage")) {
                        Picker(L10n.text("simulator.create.systemImage"), selection: $selectedAndroidImageID) {
                            ForEach(androidImages) { image in
                                Text(verbatim: image.pickerTitle).tag(image.id)
                            }
                        }
                        .labelsHidden()
                        .help(selectedAndroidImage?.displayName ?? "")
                        .accessibilityValue(selectedAndroidImage?.displayName ?? "")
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
                .disabled(isCreating)
            } else {
                CortaGlassFormCard {
                    formRow(label: L10n.text("simulator.create.name")) {
                        nameField(prompt: selectedDeviceType?.name ?? "")
                    }
                    Divider().padding(.horizontal, 14)
                    formRow(label: L10n.text("simulator.create.osVersion")) {
                        Picker(L10n.text("simulator.create.osVersion"), selection: $selectedRuntimeID) {
                            ForEach(runtimes) { runtime in
                                Text(runtime.name).tag(runtime.identifier)
                            }
                        }
                        .labelsHidden()
                        .help(selectedRuntime?.name ?? "")
                        .frame(width: fieldWidth, alignment: .trailing)
                    }
                    Divider().padding(.horizontal, 14)
                    formRow(label: L10n.text("simulator.create.model")) {
                        Picker(L10n.text("simulator.create.model"), selection: $selectedDeviceTypeID) {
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
                        .help(selectedDeviceType?.name ?? "")
                        .frame(width: fieldWidth, alignment: .trailing)
                    }
                }
                .disabled(isCreating)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(CortaDesign.Colors.statusError)
                    .lineLimit(3)
            }

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    if !isLoading && (platform == .android ? androidImages.isEmpty : runtimes.isEmpty) {
                        Button(L10n.text("simulator.aiRules.refresh")) {
                            Task { await loadCatalog() }
                        }
                        .cortaSecondaryGlassButton()
                    }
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
        .task {
            await loadCatalog()
        }
        .onChange(of: platform) { _, _ in
            if !didManuallyEditName {
                deviceName = platform == .android ? selectedAndroidPreset.name : (selectedDeviceType?.name ?? "")
            }
        }
        .onChange(of: selectedAndroidPresetID) { _, _ in
            if platform == .android && !didManuallyEditName {
                deviceName = selectedAndroidPreset.name
            }
        }
        .onChange(of: selectedRuntimeID) { _, _ in
            ensureValidDeviceTypeSelection()
        }
        .onChange(of: selectedDeviceTypeID) { _, _ in
            if platform == .ios && !didManuallyEditName, let model = selectedDeviceType {
                deviceName = model.name
            }
        }
    }
}

extension SimulatorCreateSheet {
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
                get: { deviceName },
                set: { newValue in
                    deviceName = newValue
                    didManuallyEditName = true
                }),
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

    private func loadCatalog() async {
        isLoading = true
        errorMessage = nil
        async let loadedAndroidImages: [AndroidSystemImage] = Task.detached(priority: .userInitiated) {
            AndroidSDKLocator.locate().map { AndroidSDKLocator.installedSystemImages(in: $0.sdkRoot) } ?? []
        }.value

        do {
            async let runtimesTask = SimctlManager.listRuntimes()
            async let typesTask = SimctlManager.listDeviceTypes()
            let (loadedRuntimes, loadedTypes) = try await (runtimesTask, typesTask)
            runtimes = loadedRuntimes
            allDeviceTypes = loadedTypes
            if !loadedRuntimes.contains(where: { $0.identifier == selectedRuntimeID }) {
                selectedRuntimeID = loadedRuntimes.first?.identifier ?? ""
            }
            ensureValidDeviceTypeSelection()
        } catch {
            if await loadedAndroidImages.isEmpty {
                errorMessage = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
        }

        androidImages = await loadedAndroidImages
        if !androidImages.contains(where: { $0.id == selectedAndroidImageID }) {
            selectedAndroidImageID = androidImages.first?.id ?? ""
        }
        if runtimes.isEmpty && !androidImages.isEmpty {
            platform = .android
        }
        if !didManuallyEditName {
            deviceName = platform == .android ? selectedAndroidPreset.name : (selectedDeviceType?.name ?? "")
        }
        isLoading = false
    }

    private func ensureValidDeviceTypeSelection() {
        let supported = availableDeviceTypes
        if !supported.contains(where: { $0.identifier == selectedDeviceTypeID }) {
            let preferred = supported.first(where: { $0.productFamily == "iPhone" }) ?? supported.first
            selectedDeviceTypeID = preferred?.identifier ?? ""
            if platform == .ios && !didManuallyEditName, let preferred {
                deviceName = preferred.name
            }
        }
    }

    private func createSimulator() {
        let nameToCreate = effectiveName
        isCreating = true
        errorMessage = nil
        if platform == .android {
            guard let image = selectedAndroidImage else {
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
                    errorMessage = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
            return
        }
        guard let runtime = selectedRuntime, let model = selectedDeviceType else {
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
                errorMessage = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
        }
    }
}
