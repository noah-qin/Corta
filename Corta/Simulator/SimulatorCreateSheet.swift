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

/// Native macOS sheet for creating a new iPhone or iPad simulator via `xcrun simctl create`.
struct SimulatorCreateSheet: View {
    let onCreated: (String) -> Void
    let onCancel: () -> Void

    @State private var runtimes: [SimulatorRuntime] = []
    @State private var allDeviceTypes: [SimulatorDeviceType] = []
    @State private var selectedRuntimeID: String = ""
    @State private var selectedDeviceTypeID: String = ""
    @State private var deviceName: String = ""
    @State private var didManuallyEditName = false
    @State private var isLoading = true
    @State private var isCreating = false
    @State private var errorMessage: String?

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
        return trimmed.isEmpty ? (selectedDeviceType?.name ?? "") : trimmed
    }

    private var canCreate: Bool {
        !isLoading && !isCreating && !effectiveName.isEmpty
            && selectedRuntime != nil && selectedDeviceType != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("simulator.create.title"))
                .font(.headline)

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.text("simulator.create.loading"))
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 24)
            } else if runtimes.isEmpty {
                Text(L10n.text("simulator.create.noRuntimes"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                Form {
                    TextField(
                        L10n.text("simulator.create.name"),
                        text: Binding(
                            get: { deviceName },
                            set: { newValue in
                                deviceName = newValue
                                didManuallyEditName = true
                            }),
                        prompt: Text(selectedDeviceType?.name ?? ""))

                    Picker(L10n.text("simulator.create.osVersion"), selection: $selectedRuntimeID) {
                        ForEach(runtimes) { runtime in
                            Text(runtime.name).tag(runtime.identifier)
                        }
                    }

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
                }
                .formStyle(.grouped)
                .disabled(isCreating)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }

            HStack {
                Spacer()
                Button(L10n.text("common.cancel")) {
                    onCancel()
                }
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(width: 400)
        .task {
            await loadCatalog()
        }
        .onChange(of: selectedRuntimeID) { _, _ in
            ensureValidDeviceTypeSelection()
        }
        .onChange(of: selectedDeviceTypeID) { _, _ in
            if !didManuallyEditName, let model = selectedDeviceType {
                deviceName = model.name
            }
        }
    }

    private func loadCatalog() async {
        isLoading = true
        errorMessage = nil
        do {
            async let runtimesTask = SimctlManager.listRuntimes()
            async let typesTask = SimctlManager.listDeviceTypes()
            let (loadedRuntimes, loadedTypes) = try await (runtimesTask, typesTask)
            runtimes = loadedRuntimes
            allDeviceTypes = loadedTypes
            if selectedRuntimeID.isEmpty {
                selectedRuntimeID = loadedRuntimes.first?.identifier ?? ""
            }
            ensureValidDeviceTypeSelection()
            if !didManuallyEditName, let model = selectedDeviceType {
                deviceName = model.name
            }
        } catch {
            errorMessage = (error as? CortaIPCError)?.message ?? error.localizedDescription
        }
        isLoading = false
    }

    private func ensureValidDeviceTypeSelection() {
        let supported = availableDeviceTypes
        if !supported.contains(where: { $0.identifier == selectedDeviceTypeID }) {
            let preferred = supported.first(where: { $0.productFamily == "iPhone" }) ?? supported.first
            selectedDeviceTypeID = preferred?.identifier ?? ""
            if !didManuallyEditName, let preferred {
                deviceName = preferred.name
            }
        }
    }

    private func createSimulator() {
        guard let runtime = selectedRuntime, let model = selectedDeviceType else { return }
        let nameToCreate = effectiveName
        isCreating = true
        errorMessage = nil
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
