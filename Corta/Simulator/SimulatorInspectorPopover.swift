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

/// Lightweight Liquid Glass popover with high-signal UI and environment
/// toggles for a booted iOS/iPadOS simulator or Android emulator.
struct SimulatorInspectorPopover: View {
    let udid: String
    let isAndroid: Bool
    @Binding var isSlowAnimationsEnabled: Bool
    @Binding var activeLocationID: String
    @Binding var customLocationText: String
    let onToggleSlowAnimations: (Bool) -> Void
    let onAfterChange: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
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

    private var locationButtonTitle: String {
        if activeLocationID == "none" {
            return L10n.text(isAndroid ? "simulator.inspector.locationSelect" : "simulator.inspector.locationNone")
        }
        if activeLocationID == "custom" {
            return L10n.text("simulator.inspector.locationCustom")
        }
        return SimulatorLocationPreset.presets.first(where: { $0.id == activeLocationID })?.displayName
            ?? L10n.text(isAndroid ? "simulator.inspector.locationSelect" : "simulator.inspector.locationNone")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CortaDesign.Spacing.row) {
            HStack {
                Text(L10n.text("simulator.inspector.title"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if isLoading || isApplying {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            CortaGlassFormCard {
                HStack {
                    Text(L10n.text("simulator.inspector.appearance"))
                        .font(.system(size: 12))
                    Spacer()
                    CortaGlassSegmentedControl(
                        selection: Binding(
                            get: { state.appearance },
                            set: { newValue in
                                guard newValue != state.appearance else { return }
                                state.appearance = newValue
                                applyAppearance(newValue)
                            }),
                        options: [
                            .init(selection: .light, title: L10n.text("simulator.inspector.light")),
                            .init(selection: .dark, title: L10n.text("simulator.inspector.dark")),
                        ],
                        accessibilityLabel: L10n.text("simulator.inspector.appearance"),
                        height: 20,
                        font: .system(size: 11.5, weight: .medium)
                    )
                    .frame(width: 124)
                }
                .padding(.horizontal, CortaDesign.Spacing.row)
                .padding(.vertical, 10)

                Divider().padding(.horizontal, CortaDesign.Spacing.row)

                VStack(alignment: .leading, spacing: 6) {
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
                            .cortaSecondaryGlassButton()
                            .controlSize(.mini)
                        }
                    }
                    Slider(
                        value: contentSizeIndex,
                        in: 0...Double(SimulatorContentSize.allCases.count - 1),
                        step: 1)
                    .accessibilityLabel(L10n.text("simulator.inspector.textSize"))
                    .accessibilityValue(state.contentSize.shortLabel)
                    .controlSize(.small)
                }
                .padding(.horizontal, CortaDesign.Spacing.row)
                .padding(.vertical, 10)
            }

            CortaGlassFormCard {
                inspectorToggle(
                    title: L10n.text("simulator.inspector.increaseContrast"),
                    isOn: Binding(
                        get: { state.increaseContrast },
                        set: { newValue in
                            state.increaseContrast = newValue
                            applyIncreaseContrast(newValue)
                        }))
                Divider().padding(.horizontal, CortaDesign.Spacing.row)
                inspectorToggle(
                    title: L10n.text("simulator.inspector.reduceMotion"),
                    isOn: Binding(
                        get: { state.reduceMotion },
                        set: { newValue in
                            state.reduceMotion = newValue
                            applyReduceMotion(newValue)
                        }))
                Divider().padding(.horizontal, CortaDesign.Spacing.row)
                inspectorToggle(
                    title: L10n.text("simulator.inspector.slowAnimations"),
                    isOn: Binding(
                        get: { isSlowAnimationsEnabled },
                        set: { newValue in
                            isSlowAnimationsEnabled = newValue
                            onToggleSlowAnimations(newValue)
                        }))
            }

            CortaGlassFormCard {
                VStack(alignment: .leading, spacing: CortaDesign.Spacing.item) {
                    HStack {
                        Text(L10n.text("simulator.inspector.location"))
                            .font(.system(size: 12))
                        Spacer()
                        locationMenu
                    }

                    if activeLocationID == "custom" {
                        HStack(spacing: 6) {
                            TextField("37.3346, -122.0090", text: $customLocationText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(
                                    Color(nsColor: .controlBackgroundColor).opacity(0.65),
                                    in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)
                                        .strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.75)
                                }
                                .accessibilityLabel(L10n.text("simulator.inspector.locationCustom"))
                                .onSubmit { if customLocationValid { applyCustomLocation() } }
                            Button(L10n.text("simulator.inspector.locationApply")) {
                                applyCustomLocation()
                            }
                            .cortaPrimaryGlassButton()
                            .controlSize(.small)
                            .disabled(!customLocationValid)
                        }
                        if !customLocationText.isEmpty && !customLocationValid {
                            Text(L10n.text("simulator.inspector.locationInvalid"))
                                .font(.caption).foregroundStyle(CortaDesign.Colors.statusError)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, CortaDesign.Spacing.row)
                .padding(.vertical, 10)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(CortaDesign.Colors.statusError)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(CortaDesign.Spacing.section)
        .frame(width: 316)
        .task(id: udid) {
            isLoading = true
            errorMessage = nil
            state = isAndroid
                ? await AndroidEmulatorManager.fetchInspectorState(udid: udid)
                : await SimctlManager.fetchInspectorState(udid: udid)
            isLoading = false
        }
    }

    private var locationMenu: some View {
        Menu {
            if !isAndroid {
                Button {
                    activeLocationID = "none"
                    applyLocationSelection("none")
                } label: {
                    locationMenuLabel(
                        title: L10n.text("simulator.inspector.locationNone"),
                        selected: activeLocationID == "none")
                }
                Divider()
            }
            ForEach(SimulatorLocationPreset.presets) { preset in
                Button {
                    activeLocationID = preset.id
                    applyLocationSelection(preset.id)
                } label: {
                    locationMenuLabel(
                        title: preset.displayName,
                        selected: activeLocationID == preset.id)
                }
            }
            Divider()
            Button {
                activeLocationID = "custom"
            } label: {
                locationMenuLabel(
                    title: L10n.text("simulator.inspector.locationCustom"),
                    selected: activeLocationID == "custom")
            }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: locationButtonTitle)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .cortaInteractiveGlass(
            in: .capsule,
            opaque: reduceTransparency,
            increaseContrast: contrast == .increased)
    }
}

extension SimulatorInspectorPopover {
    @ViewBuilder
    private func locationMenuLabel(title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(verbatim: title)
        }
    }

    private func inspectorToggle(title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, CortaDesign.Spacing.row)
        .padding(.vertical, CortaDesign.Spacing.item)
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
        runUpdate {
            if isAndroid {
                try await AndroidEmulatorManager.setAppearance(udid: udid, appearance: appearance)
            } else {
                try await SimctlManager.setAppearance(udid: udid, appearance: appearance)
            }
        }
    }

    private func applyContentSize(_ size: SimulatorContentSize) {
        runUpdate {
            if isAndroid {
                try await AndroidEmulatorManager.setContentSize(udid: udid, size: size)
            } else {
                try await SimctlManager.setContentSize(udid: udid, size: size)
            }
        }
    }

    private func applyIncreaseContrast(_ enabled: Bool) {
        runUpdate {
            if isAndroid {
                try await AndroidEmulatorManager.setIncreaseContrast(udid: udid, enabled: enabled)
            } else {
                try await SimctlManager.setIncreaseContrast(udid: udid, enabled: enabled)
            }
        }
    }

    private func applyReduceMotion(_ enabled: Bool) {
        runUpdate {
            if isAndroid {
                try await AndroidEmulatorManager.setReduceMotion(udid: udid, enabled: enabled)
            } else {
                try await SimctlManager.setReduceMotion(udid: udid, enabled: enabled)
            }
        }
    }

    private func applyLocationSelection(_ id: String) {
        if id == "none" {
            guard !isAndroid else { return }
            runUpdate {
                try await SimctlManager.clearLocation(udid: udid)
            }
            return
        }
        if id == "custom" {
            return
        }
        guard let preset = SimulatorLocationPreset.presets.first(where: { $0.id == id }) else { return }
        runUpdate {
            if isAndroid {
                try await AndroidEmulatorManager.setLocation(
                    udid: udid, latitude: preset.latitude, longitude: preset.longitude)
            } else {
                try await SimctlManager.setLocation(
                    udid: udid, latitude: preset.latitude, longitude: preset.longitude)
            }
        }
    }

    private var customLocationValid: Bool {
        SimctlManager.parseCoordinates(customLocationText) != nil
    }

    private func applyCustomLocation() {
        guard let coords = SimctlManager.parseCoordinates(customLocationText) else {
            errorMessage = L10n.text("simulator.inspector.locationInvalid")
            return
        }
        runUpdate {
            if isAndroid {
                try await AndroidEmulatorManager.setLocation(
                    udid: udid, latitude: coords.latitude, longitude: coords.longitude)
            } else {
                try await SimctlManager.setLocation(
                    udid: udid, latitude: coords.latitude, longitude: coords.longitude)
            }
        }
    }
}
