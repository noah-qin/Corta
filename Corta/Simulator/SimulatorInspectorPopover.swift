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
    let target: SimulatorActionTarget
    let model: SimulatorSidebarModel
    @State private var dragging = false

    private var session: SimulatorInspectorSession { model.inspector }
    private var udid: String { target.udid }
    private var isAndroid: Bool { target.isAndroid }
    private var isCurrent: Bool { model.isShowingInspector && model.actionTarget == target }
    private var busy: Bool { session.pending != nil || session.target != target || !isCurrent }
    private var unknown: String { L10n.text("simulator.inspector.unknown") }

    var body: some View {
        VStack(alignment: .leading, spacing: CortaDesign.Spacing.row) {
            HStack {
                Text(L10n.text("simulator.inspector.title"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if busy || session.isLoading {
                    if session.pending != nil {
                        Text(L10n.text("simulator.inspector.applying")).font(.caption)
                    } else if session.isLoading {
                        Text(L10n.text("simulator.inspector.refreshing")).font(.caption)
                    }
                    ProgressView().controlSize(.small)
                } else if session.needsRead {
                    Button(L10n.text("failure.button.retry")) { reload() }
                        .cortaSecondaryGlassButton()
                        .controlSize(.small)
                }
            }
            if session.target == target, isCurrent {
                Group {
                    CortaGlassFormCard {
                        appearance.disabled(session.waitingForFirstValue(.appearance))
                        Divider().padding(.horizontal, CortaDesign.Spacing.row)
                        textSize.disabled(session.waitingForFirstValue(.contentSize))
                    }
                    accessibility
                    location
                }
                .disabled(busy)
                if let failure = session.failure {
                    SimulatorIssueView(issue: SimulatorIssue(failure.error, context: .inspector))
                    Button(L10n.text("failure.button.retry")) { apply(failure.change) }
                        .cortaSecondaryGlassButton()
                        .controlSize(.small)
                        .disabled(busy)
                }
            }
        }
        .padding(CortaDesign.Spacing.section)
        .frame(width: 316)
        .onAppear { reload() }
    }

    private var appearance: some View {
        let title = L10n.text("simulator.inspector.appearance")
        let selection = session.confirmed.appearance.map {
            L10n.text($0 == .light ? "simulator.inspector.light" : "simulator.inspector.dark")
        } ?? unknown
        return HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            Menu {
                Button(L10n.text("simulator.inspector.light")) { apply(.appearance(.light)) }
                Button(L10n.text("simulator.inspector.dark")) { apply(.appearance(.dark)) }
            } label: {
                Text(selection)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(selection)
        }
        .padding(.horizontal, CortaDesign.Spacing.row)
        .padding(.vertical, 10)
    }

    private var textSize: some View {
        let title = L10n.text("simulator.inspector.textSize")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12))
                Spacer()
                if let size = session.sizeDraft ?? session.confirmed.contentSize {
                    Text(size.shortLabel)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if size != .large {
                        Button(L10n.text("simulator.inspector.reset")) { apply(.contentSize(.large)) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .controlSize(.mini)
                    }
                } else {
                    Menu(unknown) {
                        ForEach(SimulatorContentSize.allCases) { size in
                            Button(size.shortLabel) { apply(.contentSize(size)) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel(title)
                    .accessibilityValue(unknown)
                }
            }
            if let size = session.sizeDraft ?? session.confirmed.contentSize {
                Slider(
                    value: contentSizeIndex(size),
                    in: 0...Double(SimulatorContentSize.allCases.count - 1),
                    step: 1,
                    onEditingChanged: { editing in
                        dragging = editing
                        if !editing { submitSize() }
                    })
                .accessibilityLabel(title)
                .accessibilityValue(size.shortLabel)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, CortaDesign.Spacing.row)
        .padding(.vertical, 10)
    }

    private func contentSizeIndex(_ size: SimulatorContentSize) -> Binding<Double> {
        let sizes = SimulatorContentSize.allCases
        return Binding(
            get: { Double(sizes.firstIndex(of: session.sizeDraft ?? size) ?? 0) },
            set: { raw in
                guard !busy else { return }
                session.sizeDraft = sizes[min(max(Int(raw.rounded()), 0), sizes.count - 1)]
                if !dragging { submitSize() }
            })
    }

    private func submitSize() {
        guard !busy, let size = session.sizeDraft else { return }
        session.sizeDraft = nil
        if size != session.confirmed.contentSize { apply(.contentSize(size)) }
    }

    private var accessibility: some View {
        CortaGlassFormCard {
            inspectorToggle(
                title: L10n.text("simulator.inspector.increaseContrast"),
                value: session.confirmed.increaseContrast
            ) { apply(.contrast($0)) }
            .disabled(session.waitingForFirstValue(.contrast))
            Divider().padding(.horizontal, CortaDesign.Spacing.row)
            inspectorToggle(
                title: L10n.text("simulator.inspector.reduceMotion"),
                value: session.confirmed.reduceMotion
            ) { apply(.motion($0)) }
            .disabled(session.waitingForFirstValue(.motion))
            Divider().padding(.horizontal, CortaDesign.Spacing.row)
            inspectorToggle(
                title: L10n.text("simulator.inspector.slowAnimations"),
                value: isAndroid ? session.confirmed.slowAnimations : model.isSlowAnimationsEnabled
            ) { enabled in
                guard !busy else { return }
                if isAndroid {
                    apply(.slowAnimations(enabled))
                } else {
                    model.isSlowAnimationsEnabled = enabled
                    model.onToggleSlowAnimations?(enabled)
                }
            }
            .disabled(isAndroid && session.waitingForFirstValue(.motion))
        }
    }

    private func inspectorToggle(
        title: String, value: Bool?, set: @escaping @MainActor @Sendable (Bool) -> Void
    ) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            if let value {
                // Adapt the callback here. Passing it directly requires a
                // function isolation conversion that crashes Swift 6.3 IRGen.
                Toggle(title, isOn: Binding(get: { value }, set: { set($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            } else {
                Menu(unknown) {
                    Button(L10n.text("simulator.inspector.enable")) { set(true) }
                    Button(L10n.text("simulator.inspector.disable")) { set(false) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(title)
                .accessibilityValue(unknown)
            }
        }
        .padding(.horizontal, CortaDesign.Spacing.row)
        .padding(.vertical, CortaDesign.Spacing.item)
    }
}

extension SimulatorInspectorPopover {
    private var location: some View {
        CortaGlassFormCard {
            VStack(alignment: .leading, spacing: CortaDesign.Spacing.item) {
                HStack {
                    Text(locationLabel).font(.system(size: 12))
                    Spacer()
                    locationMenu
                }
                if let draft = session.locationDraft {
                    let valid = SimctlManager.parseCoordinates(draft) != nil
                    HStack(spacing: 6) {
                        TextField("37.3346, -122.0090", text: Binding(
                            get: { session.locationDraft ?? "" },
                            set: { if !busy { session.locationDraft = $0 } }))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                            .accessibilityLabel(L10n.text("simulator.inspector.locationCustom"))
                            .onSubmit { submitLocation() }
                        Button(L10n.text("simulator.inspector.locationApply")) {
                            submitLocation()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .disabled(!valid)
                    }
                    if !draft.isEmpty && !valid {
                        Text(L10n.text("simulator.inspector.locationInvalid"))
                            .font(.caption).foregroundStyle(CortaDesign.Colors.statusError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, CortaDesign.Spacing.row)
            .padding(.vertical, 10)
        }
    }

    private func submitLocation() {
        guard let draft = session.locationDraft, SimctlManager.parseCoordinates(draft) != nil else { return }
        apply(.location("custom", draft))
    }

    private var locationLabel: String {
        if session.locationID != nil {
            return L10n.text("simulator.inspector.locationLastSet")
        }
        return L10n.text("simulator.inspector.location")
    }

    private var locationButtonTitle: String {
        switch session.locationID {
        case "none": L10n.text("simulator.inspector.locationNone")
        case "custom": L10n.text("simulator.inspector.locationCustom")
        default: SimulatorLocationPreset.presets.first { $0.id == session.locationID }?.displayName
            ?? L10n.text("simulator.inspector.locationSelect")
        }
    }

    private var locationMenu: some View {
        Menu(locationButtonTitle) {
            if !isAndroid {
                Button(L10n.text("simulator.inspector.locationNone")) { apply(.location("none", nil)) }
                Divider()
            }
            ForEach(SimulatorLocationPreset.presets) { preset in
                Button(preset.displayName) { apply(.location(preset.id, nil)) }
            }
            Divider()
            Button(L10n.text("simulator.inspector.locationCustom")) {
                guard !busy else { return }
                session.locationDraft = session.customLocationText ?? ""
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(CortaDesign.Colors.surfaceFill, in: .capsule)
        .accessibilityLabel(locationLabel)
        .accessibilityValue(session.locationID == nil ? unknown : locationButtonTitle)
    }

    private func reload() {
        let current = { @MainActor [weak model, target] in
            model?.actionTarget == target && model?.isShowingInspector == true
        }
        session.load(target, isCurrent: current) { publish in
            if isAndroid {
                guard let serial = try? await target.confirmedAppSerial(isCurrent: current) else { return }
                await AndroidEmulatorManager.fetchInspectorState(serial: serial, publish: publish)
            } else {
                await SimctlManager.fetchInspectorState(udid: udid, publish: publish)
            }
        }
    }

    private func apply(_ change: SimulatorInspectorSession.Change) {
        session.apply(change, to: target) {
            if isAndroid {
                _ = try await target.confirmedAppSerial { isCurrent }
            }
            try await write(change)
        } didCommit: {
            model.onRefreshDevices?()
        }
    }

    private func write(_ change: SimulatorInspectorSession.Change) async throws {
        switch change {
        case .appearance(let value):
            if isAndroid {
                try await AndroidEmulatorManager.setAppearance(target: target, appearance: value)
            } else {
                try await SimctlManager.setAppearance(udid: udid, appearance: value)
            }
        case .contentSize(let value):
            if isAndroid {
                try await AndroidEmulatorManager.setContentSize(target: target, size: value)
            } else {
                try await SimctlManager.setContentSize(udid: udid, size: value)
            }
        case .contrast(let value):
            if isAndroid {
                try await AndroidEmulatorManager.setIncreaseContrast(target: target, enabled: value)
            } else {
                try await SimctlManager.setIncreaseContrast(udid: udid, enabled: value)
            }
        case .motion(let value):
            if isAndroid {
                try await AndroidEmulatorManager.setReduceMotion(target: target, enabled: value)
            } else {
                try await SimctlManager.setReduceMotion(udid: udid, enabled: value)
            }
        case .slowAnimations(let enabled):
            try await AndroidEmulatorManager.setSlowAnimations(target: target, enabled: enabled)
        case .location(let id, let draft):
            try await writeLocation(id, draft: draft)
        }
    }

    private func writeLocation(_ id: String, draft: String?) async throws {
        if id == "none", !isAndroid {
            try await SimctlManager.clearLocation(udid: udid)
            return
        }
        let preset = SimulatorLocationPreset.presets.first { $0.id == id }
        let coords = draft.flatMap { SimctlManager.parseCoordinates($0) }
        guard let latitude = coords?.latitude ?? preset?.latitude,
              let longitude = coords?.longitude ?? preset?.longitude
        else {
            throw CortaIPCError(code: "INVALID_LOCATION", message: L10n.text("simulator.inspector.locationInvalid"))
        }
        if isAndroid {
            try await AndroidEmulatorManager.setLocation(target: target, latitude: latitude, longitude: longitude)
        } else {
            try await SimctlManager.setLocation(udid: udid, latitude: latitude, longitude: longitude)
        }
    }
}
