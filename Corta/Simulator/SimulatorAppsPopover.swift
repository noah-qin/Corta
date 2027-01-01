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
import UniformTypeIdentifiers

/// Compact Liquid Glass popover listing installed apps on the active simulator
/// or emulator with quick launch, uninstall, search, system-app filtering, and
/// `.app` / `.apk` installation.
struct SimulatorAppsPopover: View {
    let target: SimulatorActionTarget
    let deviceLabel: String
    let isCurrent: @MainActor @Sendable () -> Bool
    private var udid: String { target.udid }
    private var isAndroid: Bool { target.isAndroid }
    let onLaunchedBundle: (String) -> Void
    let onToast: (String) -> Void
    let onAfterChange: () -> Void

    @State private var inventory = SimulatorAppInventory()
    @State private var searchText = ""
    @FocusState private var searching: Bool
    @State private var showSystemApps = false
    @State private var isLoading = true
    @State private var busyBundleID: String?
    @State private var isInstalling = false
    @State private var pendingUninstall: SimulatorInstalledApp?
    private var isBusy: Bool { busyBundleID != nil || isInstalling || isLoading }
    @State private var receipt: String?
    @State private var issue: SimulatorIssue?

    private var filteredApps: [SimulatorInstalledApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return inventory.apps.filter { app in
            if !showSystemApps && app.isSystem { return false }
            guard !query.isEmpty else { return true }
            return app.name.lowercased().contains(query) || app.bundleID.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(L10n.text("simulator.apps.title"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if isInstalling {
                    ProgressView()
                        .controlSize(.small)
                }
                Toggle(isOn: $showSystemApps) {
                    Text(L10n.text("simulator.apps.showSystem"))
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)

                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        CortaCircularGlassButton(
                            symbol: "plus",
                            help: L10n.text(isAndroid ? "simulator.apps.installAPK" : "simulator.apps.install"),
                            size: CortaDesign.Metrics.circularButtonSmall,
                            iconSize: 11,
                            disabled: isBusy,
                            action: pickAndInstallApp)

                        CortaCircularGlassButton(
                            symbol: "arrow.trianglehead.2.clockwise",
                            help: L10n.text("simulator.apps.refresh"),
                            size: CortaDesign.Metrics.circularButtonSmall,
                            iconSize: 11,
                            disabled: isBusy
                        ) {
                            Task { await reloadApps() }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(L10n.text("simulator.apps.searchPlaceholder"), text: $searchText)
                    .accessibilityLabel(L10n.text("simulator.apps.searchPlaceholder"))
                    .focused($searching)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !searchText.isEmpty {
                    CortaContentIconButton(
                        symbol: "xmark.circle.fill", help: L10n.text("settings.search.clear"),
                        size: CortaDesign.Metrics.compactTarget, iconSize: 11.5
                    ) {
                        searchText = ""
                        searching = true
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(CortaDesign.Colors.surfaceFill, in: .capsule)
            .overlay(Capsule().strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.5))

            Divider()

            Group {
                if isLoading {
                    VStack {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else if filteredApps.isEmpty {
                    Self.emptyState(message: L10n.text("simulator.apps.empty"))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(filteredApps) { app in
                                appRow(app).disabled(isBusy)
                            }
                        }
                    }
                }
            }
            .frame(height: 224)

            Divider()

            if let issue {
                SimulatorIssueView(issue: issue)
            } else {
                Text(receipt ?? L10n.text(isAndroid ? "simulator.apps.dropHintAPK" : "simulator.apps.dropHint"))
                    .textSelection(.enabled)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 332)
        .alert(
            L10n.text("simulator.apps.uninstall"),
            isPresented: Binding(
                get: { pendingUninstall != nil },
                set: { if !$0 { pendingUninstall = nil } }
            ),
            presenting: pendingUninstall
        ) { app in
            Button(L10n.text("simulator.apps.uninstall"), role: .destructive) {
                guard !isBusy, isCurrent(), inventory.canUninstall(app) else { return }
                uninstall(app)
            }
            Button(L10n.text("common.cancel"), role: .cancel) {}
        } message: { app in
            Text(L10n.format("simulator.apps.uninstallConfirm", app.name, app.bundleID, deviceLabel))
        }
        .task(id: target) {
            pendingUninstall = nil
            await reloadApps()
        }
    }
}

extension SimulatorAppsPopover {
    static func emptyState(message: String) -> some View {
        CortaEmptyState(symbol: "square.stack.3d.up", message: message)
    }

    private func appRow(_ app: SimulatorInstalledApp) -> some View {
        let isBusy = busyBundleID == app.bundleID
        return HStack(spacing: 8) {
            appLabel(app)
            Spacer(minLength: 4)
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 24, height: 24)
            } else {
                HStack(spacing: CortaDesign.Spacing.item) {
                    CortaContentIconButton(
                        symbol: "play.fill",
                        help: L10n.text("simulator.apps.launch") + " " + app.name,
                        size: CortaDesign.Metrics.target,
                        iconSize: 9.5
                    ) {
                        launch(app)
                    }

                    if !app.isSystem {
                        CortaContentIconButton(
                            symbol: "trash",
                            help: L10n.text("simulator.apps.uninstall") + " " + app.name,
                            size: CortaDesign.Metrics.target,
                            iconSize: 9.5,
                            role: .destructive
                        ) {
                            pendingUninstall = app
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            CortaDesign.Colors.surfaceFill,
            in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
    }

    private func appLabel(_ app: SimulatorInstalledApp) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(app.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if let version = app.version {
                    Text(verbatim: version)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Text(verbatim: app.bundleID)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func reloadApps() async {
        pendingUninstall = nil
        inventory.beginReload()
        isLoading = true
        receipt = nil
        issue = nil
        do {
            let loaded = isAndroid
                ? try await AndroidEmulatorManager.listInstalledApps(udid: udid)
                : try await SimctlManager.listInstalledApps(udid: udid)
            guard isCurrent(), !Task.isCancelled else { return }
            inventory.apps = loaded
        } catch {
            guard isCurrent() else { return }
            issue = SimulatorIssue(error, context: .apps)
        }
        isLoading = false
    }

    private func launch(_ app: SimulatorInstalledApp) {
        busyBundleID = app.bundleID
        receipt = nil
        issue = nil
        Task {
            guard isCurrent() else { return }
            do {
                if isAndroid {
                    let serial = try await target.confirmedAppSerial(isCurrent: isCurrent)
                    try await AndroidEmulatorManager.launchApp(
                        udid: udid, bundleId: app.bundleID, expectedSerial: serial)
                } else {
                    try await SimctlManager.launchApp(udid: udid, bundleId: app.bundleID)
                }
                guard isCurrent() else { return }
                onLaunchedBundle(app.bundleID)
                onAfterChange()
            } catch {
                guard isCurrent() else { return }
                issue = SimulatorIssue(error, context: .apps)
            }
            busyBundleID = nil
        }
    }

    private func uninstall(_ app: SimulatorInstalledApp) {
        busyBundleID = app.bundleID
        receipt = nil
        issue = nil
        Task {
            defer { busyBundleID = nil }
            guard isCurrent(), inventory.canUninstall(app) else { return }
            do {
                if isAndroid {
                    let serial = try await target.confirmedAppSerial(isCurrent: isCurrent)
                    guard inventory.canUninstall(app) else { return }
                    try await AndroidEmulatorManager.uninstallApp(
                        udid: udid, bundleId: app.bundleID, expectedSerial: serial)
                } else {
                    try await SimctlManager.uninstallApp(udid: udid, bundleId: app.bundleID)
                }
                guard isCurrent() else { return }
                inventory.apps.removeAll { $0.bundleID == app.bundleID }
                let message = L10n.format("simulator.apps.uninstalledToast", app.name, app.bundleID, deviceLabel)
                receipt = message
                onToast(message)
                onAfterChange()
            } catch {
                guard isCurrent() else { return }
                issue = SimulatorIssue(error, context: .apps)
            }
        }
    }

    private func pickAndInstallApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if isAndroid {
            panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        } else {
            panel.allowedContentTypes = [UTType.applicationBundle]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isInstalling = true
        receipt = nil
        issue = nil
        Task {
            guard isCurrent() else { return }
            do {
                let bundleID = try await target.install(url, isCurrent: isCurrent)
                guard isCurrent() else { return }
                onLaunchedBundle(bundleID)
                onToast(L10n.format("simulator.apps.installedToast", url.lastPathComponent))
                onAfterChange()
                await reloadApps()
            } catch {
                guard isCurrent() else { return }
                let failure = SimulatorIssue(error, context: .apps)
                if failure.installedWithoutLaunch {
                    onAfterChange()
                    await reloadApps()
                    guard isCurrent() else { return }
                }
                issue = failure
            }
            isInstalling = false
        }
    }
}

struct SimulatorAppInventory {
    var apps: [SimulatorInstalledApp] = []

    mutating func beginReload() {
        // A failed or cancelled request must leave no actionable rows.
        apps.removeAll()
    }

    func canUninstall(_ app: SimulatorInstalledApp) -> Bool {
        !app.isSystem && apps.contains(app)
    }

    static func label(for device: CortaIPCDevice, among devices: [CortaIPCDevice]) -> String {
        let peers = devices.filter { $0.name == device.name && $0.udid != device.udid }
        guard !peers.isEmpty else { return device.name }
        let label = "\(device.name) · \(device.runtime)"
        guard let suffix = distinguishingID(for: device, among: peers) else { return label }
        return "\(label) · \(suffix)"
    }

    /// Use the shortest suffix that distinguishes devices sharing a name and runtime.
    static func distinguishingID(for device: CortaIPCDevice, among devices: [CortaIPCDevice]) -> String? {
        let twins = devices.filter {
            $0.udid != device.udid && $0.name == device.name && $0.runtime == device.runtime
        }
        guard !twins.isEmpty else { return nil }
        var length = 4
        while length < device.udid.count && twins.contains(where: { $0.udid.hasSuffix(device.udid.suffix(length)) }) {
            length += 1
        }
        return "…\(device.udid.suffix(length))"
    }
}
