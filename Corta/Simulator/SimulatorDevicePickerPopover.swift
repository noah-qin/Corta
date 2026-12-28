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

    @FocusState private var searchFocused: Bool
    @State private var searchText = ""
    @State private var iosExpanded = true
    @State private var androidExpanded = true
    @State private var didInitializeExpansion = false

    private var showsSearch: Bool { devices.count > 6 }

    private var filteredDevices: [CortaIPCDevice] {
        guard isSearching else { return devices }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return devices.filter {
            $0.name.lowercased().contains(query) || $0.runtime.lowercased().contains(query)
        }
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
        sortedSection(filteredDevices.filter { $0.platform == "ios" })
    }

    private var androidDevices: [CortaIPCDevice] {
        sortedSection(filteredDevices.filter { $0.platform == "android" })
    }

    private var isSearching: Bool {
        showsSearch && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var deleteTitle: String {
        selectedDevice.map { L10n.format("simulator.sidebar.deleteDevice", $0.name) }
            ?? L10n.text("simulator.sidebar.deleteConfirmAction")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsSearch {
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

            if filteredDevices.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(L10n.text("simulator.sidebar.noDevices"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 120)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if !iosDevices.isEmpty {
                            platformSection(
                                title: "iOS",
                                symbol: "iphone",
                                items: iosDevices,
                                isExpanded: isSearching ? true : iosExpanded
                            ) {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    iosExpanded.toggle()
                                }
                            }
                        }

                        if !androidDevices.isEmpty {
                            platformSection(
                                title: "Android",
                                symbol: "smartphone",
                                items: androidDevices,
                                isExpanded: isSearching ? true : androidExpanded
                            ) {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    androidExpanded.toggle()
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 320)
            }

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
                        disabled: !isActiveBooted,
                        action: onRestart)

                    CortaCircularGlassButton(
                        symbol: "folder",
                        help: L10n.text("simulator.sidebar.showInFinder"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 11,
                        disabled: selectedDevice == nil,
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
                    .disabled(selectedDevice == nil || selectedDevice?.state == "Booting")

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
        .onChange(of: showsSearch) { _, visible in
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

    private func platformSection(
        title: String,
        symbol: String,
        items: [CortaIPCDevice],
        isExpanded: Bool,
        onToggle: @escaping () -> Void
    ) -> some View {
        let bootedCount = items.filter { $0.state == "Booted" }.count
        return VStack(alignment: .leading, spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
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

            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(items) { item in
                        DeviceRow(
                            item: item,
                            isSelected: selectedDevice?.udid == item.udid,
                            onSelect: { onSelect(item) })
                    }
                }
            }
        }
    }
}

private struct DeviceRow: View {
    let item: CortaIPCDevice
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    private var isBooted: Bool { item.state == "Booted" }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                CortaStatusDot(state: item.state == "Booting" ? .booting : (isBooted ? .running : .idle))

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.name)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(verbatim: item.runtime)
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
