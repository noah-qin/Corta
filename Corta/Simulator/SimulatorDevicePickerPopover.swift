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
import CortaIPC
import SwiftUI

nonisolated struct SimulatorPickerSearch {
    let devices: [CortaIPCDevice]
    let text: String

    var isVisible: Bool { devices.count > 6 }
    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    var isSearching: Bool { isVisible && !query.isEmpty }

    var results: [CortaIPCDevice] {
        guard isSearching else { return devices }
        let term = query
        return devices.filter {
            $0.name.lowercased().contains(term) || $0.runtime.lowercased().contains(term)
        }
    }
}

/// Collapsible Liquid Glass popover listing iOS simulators and Android
/// emulators with instant search, booted-first sorting, refined status dots,
/// and circular/capsule Liquid Glass management controls.
struct SimulatorDevicePickerPopover: View {
    let devices: [CortaIPCDevice]
    let selectedDevice: CortaIPCDevice?
    let isActiveBooted: Bool
    let isLoading: Bool
    let onSelect: (CortaIPCDevice) -> Void
    let onCreate: () -> Void
    let onRestart: () -> Void
    let onShowInFinder: () -> Void
    let onErase: () -> Void
    let onDelete: () -> Void
    let onRefresh: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var searchText = ""
    @State private var iosExpanded = true
    @State private var androidExpanded = true
    @State private var didInitializeExpansion = false

    private var search: SimulatorPickerSearch {
        SimulatorPickerSearch(devices: devices, text: searchText)
    }

    private var inventory: SimulatorInventoryStatus {
        SimulatorDeviceRegistry.shared.inventoryStatus
    }

    private func sortedSection(_ list: [CortaIPCDevice]) -> [CortaIPCDevice] {
        list.sorted { lhs, rhs in
            let lhsBooted = lhs.state == "Booted"
            let rhsBooted = rhs.state == "Booted"
            if lhsBooted != rhsBooted { return lhsBooted }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private var iosDevices: [CortaIPCDevice] {
        sortedSection(search.results.filter { $0.platform == "ios" })
    }

    private var androidDevices: [CortaIPCDevice] {
        sortedSection(search.results.filter { $0.platform == "android" })
    }

    private var deleteTitle: String {
        selectedDevice.map { L10n.format("simulator.sidebar.deleteDevice", $0.name) }
            ?? L10n.text("simulator.sidebar.deleteConfirmAction")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if search.isVisible {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(L10n.text("simulator.picker.searchPlaceholder"), text: $searchText)
                        .accessibilityLabel(L10n.text("simulator.picker.searchPlaceholder"))
                        .focused($searchFocused)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !searchText.isEmpty {
                        CortaContentIconButton(
                            symbol: "xmark.circle.fill", help: L10n.text("settings.search.clear"),
                            size: CortaDesign.Metrics.compactTarget, iconSize: 11.5
                        ) {
                            searchText = ""
                            searchFocused = true
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(CortaDesign.Colors.surfaceFill, in: .capsule)
                .overlay(Capsule().strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.5))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: CortaDesign.Spacing.item) {
                    let showEmpty = !search.isSearching && !(inventory.ios == .empty && inventory.android == .empty)
                    SimulatorInventoryNotice(
                        title: "iOS", status: inventory.ios,
                        cached: hasStaleRows("ios"), showEmpty: showEmpty)
                    SimulatorInventoryNotice(
                        title: "Android", status: inventory.android,
                        cached: hasStaleRows("android"), showEmpty: showEmpty)
                    if search.results.isEmpty {
                        if search.isSearching || isLoading || (inventory.ios.isCurrent && inventory.android.isCurrent) {
                            CortaEmptyState(
                                symbol: search.isSearching ? "magnifyingglass" : "iphone.slash",
                                message: isLoading ? nil : L10n.text(
                                    search.isSearching ? "search.noResults" : "simulator.sidebar.noDevices"),
                                busy: isLoading)
                                .frame(height: 120)
                        }
                    } else {
                        if !iosDevices.isEmpty {
                            platformSection(title: "iOS", symbol: "iphone", items: iosDevices, expanded: $iosExpanded)
                        }
                        if !androidDevices.isEmpty {
                            platformSection(
                                title: "Android", symbol: "smartphone",
                                items: androidDevices, expanded: $androidExpanded)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 320)

            Divider()

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        onCreate()
                    } label: {
                        Label(L10n.text("simulator.sidebar.createDevice"), systemImage: "plus")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .cortaPrimaryGlassButton()
                    .controlSize(.small)

                    Spacer(minLength: 4)

                    CortaCircularGlassButton(
                        symbol: "arrow.clockwise",
                        help: L10n.text("simulator.sidebar.restart"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 11,
                        disabled: !isActiveBooted || !selectionIsCurrent,
                        action: onRestart)

                    CortaCircularGlassButton(
                        symbol: "folder",
                        help: L10n.text("simulator.sidebar.showInFinder"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 11,
                        disabled: !selectionIsCurrent,
                        action: onShowInFinder)

                    Menu {
                        Button(L10n.text("simulator.sidebar.eraseDevice"), systemImage: "eraser",
                               role: .destructive, action: onErase)
                        Button(deleteTitle, systemImage: "trash", role: .destructive, action: onDelete)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(width: CortaDesign.Metrics.target, height: CortaDesign.Metrics.target)
                            .contentShape(.rect)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(L10n.text("simulator.preview.more"))
                    .help(L10n.text("simulator.preview.more"))
                    .disabled(!selectionIsCurrent || selectedDevice?.state == "Booting")

                    CortaCircularGlassButton(
                        symbol: "arrow.trianglehead.2.clockwise",
                        help: L10n.text("simulator.sidebar.refreshDevices"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 11,
                        disabled: isLoading,
                        action: onRefresh)
                }
            }
        }
        .padding(14)
        .frame(width: 344)
        .background(Color(nsColor: .windowBackgroundColor))
        .presentationBackground(Color(nsColor: .windowBackgroundColor))
        .onChange(of: search.isVisible) { _, visible in
            if !visible { searchText = "" }
        }
        .onAppear {
            guard !didInitializeExpansion else { return }
            didInitializeExpansion = true
            let allIOS = devices.filter { $0.platform == "ios" }
            let allAndroid = devices.filter { $0.platform == "android" }
            if devices.count <= 10 {
                iosExpanded = true
                androidExpanded = true
            } else {
                let selectedPlatform = selectedDevice?.platform ?? "ios"
                iosExpanded = (selectedPlatform == "ios") || allIOS.count <= 8
                androidExpanded = (selectedPlatform == "android") || allAndroid.count <= 4
            }
        }
    }

    private func hasStaleRows(_ platform: String) -> Bool {
        devices.contains { $0.platform == platform && $0.state != "Booting" && !inventory.isSelectable($0) }
    }

    private var selectionIsCurrent: Bool {
        selectedDevice.map { inventory.isSelectable($0) } ?? false
    }

    private func toggle(_ expanded: Binding<Bool>) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
            expanded.wrappedValue.toggle()
        }
    }

    private func platformSection(
        title: String,
        symbol: String,
        items: [CortaIPCDevice],
        expanded: Binding<Bool>
    ) -> some View {
        let isExpanded = search.isSearching || expanded.wrappedValue
        let bootedCount = items.filter { $0.state == "Booted" }.count
        return VStack(alignment: .leading, spacing: 4) {
            Button { toggle(expanded) } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(verbatim: title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(verbatim: "\(items.count)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if bootedCount > 0 {
                        HStack(spacing: 3) {
                            CortaStatusDot(state: .running, size: 5)
                            Text(verbatim: "\(bootedCount)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(CortaDesign.Colors.statusRunning)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(CortaDesign.Colors.statusRunning.opacity(0.12), in: .capsule)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(search.isSearching)

            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(items) { item in
                        DeviceRow(item: item,
                            identifier: SimulatorAppInventory.distinguishingID(for: item, among: items),
                            isSelected: selectedDevice?.udid == item.udid, onSelect: { onSelect(item) })
                            .disabled(!inventory.isSelectable(item))
                    }
                }
            }
        }
    }
}

struct SimulatorInventoryNotice: View {
    let title: String
    let status: SimulatorCatalogStatus
    let cached: Bool
    var showEmpty = false

    var body: some View {
        switch status {
        case .idle, .available:
            if cached { notice(message: L10n.text("simulator.inventory.stale")) }
        case .empty:
            if showEmpty || cached {
                notice(message: L10n.text("simulator.inventory.empty"))
            }
        case .missingTools:
            let key = title == "iOS" ? "simulator.inventory.missingIOS" : "simulator.error.sdk"
            notice(message: L10n.text(key))
        case .failed(let detail, _):
            let key = cached ? "simulator.inventory.stale" : "simulator.inventory.failed"
            notice(message: L10n.text(key), detail: detail)
        }
    }

    private func notice(message: String, detail: String = "") -> some View {
        VStack(alignment: .leading, spacing: CortaDesign.Spacing.tight) {
            Text(verbatim: title).font(.caption.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: message)
            if cached && (status == .missingTools || status == .empty) {
                Text(L10n.text("simulator.inventory.stale"))
            }
            if !detail.isEmpty {
                DisclosureGroup(L10n.text("simulator.error.details")) {
                    ScrollView {
                        Text(verbatim: detail)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 84)
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(CortaDesign.Spacing.item)
    }
}

private struct DeviceRow: View {
    let item: CortaIPCDevice
    let identifier: String?
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    private var isBooted: Bool { item.state == "Booted" }

    var body: some View {
        if identifier != nil {
            button.help(Text(verbatim: item.udid))
        } else {
            button
        }
    }

    private var button: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                CortaStatusDot(state: item.state == "Booting" ? .booting : (isBooted ? .running : .idle))

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(verbatim: item.runtime)
                        if let identifier {
                            Text(verbatim: "· \(identifier)").layoutPriority(1)
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
                if item.state == "Booting" {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(L10n.format("simulator.sidebar.booting", item.name))
                } else if isBooted {
                    Text(L10n.text("simulator.picker.runningBadge"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(CortaDesign.Colors.statusRunning)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(CortaDesign.Colors.statusRunning.opacity(0.12), in: .capsule)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(rowBackground, in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)
                        .strokeBorder(CortaDesign.Colors.accent.opacity(0.28), lineWidth: 0.75)
                }
            }
            .contentShape(.rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isSelected { return CortaDesign.Colors.accent.opacity(0.12) }
        if isHovered { return CortaDesign.Colors.surfaceFill }
        return .clear
    }
}
