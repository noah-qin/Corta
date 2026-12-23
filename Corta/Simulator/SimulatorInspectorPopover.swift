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

/// Lightweight popover with high-signal UI and environment toggles for a
/// booted iOS/iPadOS simulator (Appearance, Dynamic Type, Accessibility,
/// Slow Animations, and Simulated Location).
struct SimulatorInspectorPopover: View {
    let udid: String
    @Binding var isSlowAnimationsEnabled: Bool
    @Binding var activeLocationID: String
    @Binding var customLocationText: String
    let onToggleSlowAnimations: (Bool) -> Void
    let onAfterChange: () -> Void

    @State private var state = SimulatorInspectorState()
    @State private var isLoading = true
    @State private var isApplying = false
    @State private var errorMessage: String?

    private var contentSizeIndex: Binding<Double> {
        Binding(
            get: {
                Double(SimulatorContentSize.allCases.firstIndex(of: state.contentSize) ?? 3)
            },
            set: { raw in
                let cases = SimulatorContentSize.allCases
                let idx = min(max(Int(raw.rounded()), 0), cases.count - 1)
                let chosen = cases[idx]
                guard chosen != state.contentSize else { return }
                state.contentSize = chosen
                applyContentSize(chosen)
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("simulator.inspector.title"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if isLoading || isApplying {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Divider()

            HStack {
                Text(L10n.text("simulator.inspector.appearance"))
                    .font(.system(size: 12))
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { state.appearance },
                        set: { newValue in
                            guard newValue != state.appearance else { return }
                            state.appearance = newValue
                            applyAppearance(newValue)
                        })
                ) {
                    Text(L10n.text("simulator.inspector.light")).tag(SimulatorAppearance.light)
                    Text(L10n.text("simulator.inspector.dark")).tag(SimulatorAppearance.dark)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L10n.text("simulator.inspector.textSize"))
                        .font(.system(size: 12))
                    Spacer()
                    Text(state.contentSize.shortLabel)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if state.contentSize != .large {
                        Button(L10n.text("simulator.inspector.reset")) {
                            state.contentSize = .large
                            applyContentSize(.large)
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 10.5))
                    }
                }
                Slider(
                    value: contentSizeIndex,
                    in: 0...Double(SimulatorContentSize.allCases.count - 1),
                    step: 1)
                .controlSize(.small)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                inspectorToggle(
                    title: L10n.text("simulator.inspector.increaseContrast"),
                    isOn: Binding(
                        get: { state.increaseContrast },
                        set: { newValue in
                            state.increaseContrast = newValue
                            applyIncreaseContrast(newValue)
                        }))
                inspectorToggle(
                    title: L10n.text("simulator.inspector.reduceMotion"),
                    isOn: Binding(
                        get: { state.reduceMotion },
                        set: { newValue in
                            state.reduceMotion = newValue
                            applyReduceMotion(newValue)
                        }))
                inspectorToggle(
                    title: L10n.text("simulator.inspector.slowAnimations"),
                    isOn: Binding(
                        get: { isSlowAnimationsEnabled },
                        set: { newValue in
                            isSlowAnimationsEnabled = newValue
                            onToggleSlowAnimations(newValue)
                        }))
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.text("simulator.inspector.location"))
                        .font(.system(size: 12))
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { activeLocationID },
                            set: { newID in
                                activeLocationID = newID
                                applyLocationSelection(newID)
                            })
                    ) {
                        Text(L10n.text("simulator.inspector.locationNone")).tag("none")
                        Divider()
                        ForEach(SimulatorLocationPreset.presets) { preset in
                            Text(verbatim: preset.displayName).tag(preset.id)
                        }
                        Divider()
                        Text(L10n.text("simulator.inspector.locationCustom")).tag("custom")
                    }
                    .labelsHidden()
                    .frame(width: 148, alignment: .trailing)
                }

                if activeLocationID == "custom" {
                    HStack(spacing: 6) {
                        TextField("37.3346, -122.0090", text: $customLocationText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .onSubmit { applyCustomLocation() }
                        Button(L10n.text("simulator.inspector.locationApply")) {
                            applyCustomLocation()
                        }
                        .controlSize(.small)
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .frame(width: 300)
        .task(id: udid) {
            isLoading = true
            errorMessage = nil
            state = await SimctlManager.fetchInspectorState(udid: udid)
            isLoading = false
        }
    }

    private func inspectorToggle(title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private func runUpdate(_ operation: @escaping () async throws -> Void) {
        isApplying = true
        errorMessage = nil
        Task {
            do {
                try await operation()
                onAfterChange()
            } catch {
                errorMessage = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
            isApplying = false
        }
    }

    private func applyAppearance(_ appearance: SimulatorAppearance) {
        runUpdate { try await SimctlManager.setAppearance(udid: udid, appearance: appearance) }
    }

    private func applyContentSize(_ size: SimulatorContentSize) {
        runUpdate { try await SimctlManager.setContentSize(udid: udid, size: size) }
    }

    private func applyIncreaseContrast(_ enabled: Bool) {
        runUpdate { try await SimctlManager.setIncreaseContrast(udid: udid, enabled: enabled) }
    }

    private func applyReduceMotion(_ enabled: Bool) {
        runUpdate { try await SimctlManager.setReduceMotion(udid: udid, enabled: enabled) }
    }

    private func applyLocationSelection(_ id: String) {
        if id == "none" {
            runUpdate { try await SimctlManager.clearLocation(udid: udid) }
            return
        }
        if id == "custom" {
            return
        }
        guard let preset = SimulatorLocationPreset.presets.first(where: { $0.id == id }) else { return }
        runUpdate {
            try await SimctlManager.setLocation(
                udid: udid, latitude: preset.latitude, longitude: preset.longitude)
        }
    }

    private func applyCustomLocation() {
        guard let coords = SimctlManager.parseCoordinates(customLocationText) else {
            errorMessage = L10n.text("simulator.inspector.locationInvalid")
            return
        }
        runUpdate {
            try await SimctlManager.setLocation(
                udid: udid, latitude: coords.latitude, longitude: coords.longitude)
        }
    }
}
