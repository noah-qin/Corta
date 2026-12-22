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

import SwiftUI

extension SettingsModel {
    func refreshDroppedCopiesStatus(clean: Bool = false) {
        droppedTask?.cancel()
        droppedCopiesStatus = RowStatus(message: L10n.text("settings.status.droppedCopiesMeasuring"))
        droppedTask = Task(priority: .utility) { [weak self, dropRoots] in
            let usage = await Self.measureDrops(dropRoots, clean: clean)
            guard !Task.isCancelled, let self else { return }
            guard let usage else {
                droppedCopiesStatus = RowStatus(kind: .failed, message: L10n.text("settings.copies.unknown"))
                return
            }
            droppedCopiesStatus = RowStatus(
                message: Self.usage(usage.count, bytes: usage.bytes),
                actionTitle: usage.count > 0 ? L10n.text("settings.action.cleanNow") : nil)
        }
    }

    @concurrent
    private static func measureDrops(_ roots: [URL], clean: Bool) async -> FileDropStorage.Usage? {
        if clean { FileDropStorage.removeUnpinned(in: roots) }
        return FileDropStorage.measure(in: roots)
    }

    func revealCopies(_ urls: [URL], select: ([URL]) -> Void) {
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            select(existing)
        } else if let parent = urls.first?.deletingLastPathComponent(),
                  FileManager.default.fileExists(atPath: parent.path) {
            select([parent])
        }
    }

    func cleanDroppedCopies() {
        refreshDroppedCopiesStatus(clean: true)
    }

    func cancelLocalData() {
        droppedTask?.cancel()
        if !remoteCleaning { remoteTask?.cancel() }
    }

    func refreshLocalData() {
        refreshDroppedCopiesStatus()
        if !remoteCleaning { measureRemote() }
    }

    func measureRemote(clean preview: RemoteEditStore.Inventory? = nil) {
        guard !remoteCleaning else { return }
        remoteTask?.cancel()
        remoteInventory = nil
        remoteResult = nil
        remoteMeasuring = true
        remoteCleaning = preview != nil
        remoteTask = Task(priority: .utility) { [weak self, remoteStore] in
            let store = remoteStore ?? RemoteEditStore.shared
            if let preview { self?.remoteResult = await store.clean(preview) }
            let inventory = await store.inventory()
            guard !Task.isCancelled, let self else { return }
            remoteInventory = inventory
            remoteMeasuring = false
            remoteCleaning = false
        }
    }

    static func usage(_ count: Int, bytes: Int64?) -> String {
        let size = bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return L10n.format("settings.copies.count", count) + " · " + (size ?? L10n.text("settings.copies.unknown"))
    }

    var remoteSummary: String {
        if remoteMeasuring { return L10n.text("settings.status.droppedCopiesMeasuring") }
        guard let item = remoteInventory else { return L10n.text("settings.copies.unknown") }
        return Self.usage(item.count, bytes: item.bytes)
    }
}

struct LocalDataSection: View {
    let model: SettingsModel
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    @State private var savedLayouts = WorkspaceStore.Snapshot()
    @State private var confirmDrops = false
    @State private var preview: RemoteEditStore.Inventory?

    var body: some View {
        SettingsSection(L10n.text("settings.section.localData")) {
            workspaces
            dropped.settingTarget(.droppedCopies)
            remote.settingTarget(.remoteCopies)
            Button {
                model.refreshLocalData()
                Task { await (NSApp.delegate as? AppDelegate)?.workspaces.refreshFromDisk() }
            } label: {
                Label(L10n.text("sftp.action.refresh"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(.glass)
            .keyboardShortcut("r")
            .disabled(model.remoteCleaning)
            .accessibilityIdentifier("local-data-refresh")
        }
    }

    private var workspaces: some View {
        let app = NSApp.delegate as? AppDelegate
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    workspaceSummary.fixedSize()
                    Spacer(minLength: 12)
                    workspaceActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    workspaceSummary
                    workspaceActions
                }
            }
            if !savedLayouts.isWritable {
                Text(L10n.text("workspace.readOnly")).foregroundStyle(.secondary)
            }
            HStack {
                Text(L10n.text("project.localDataHelp")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(L10n.text("project.command")) { app?.showRemoteProjects(for: nil) }
                    .buttonStyle(.glass)
                    .fixedSize().accessibilityIdentifier("project.manage")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.localData")
        .onAppear { if let app { savedLayouts = app.workspaces.snapshot } }
        .onReceive(NotificationCenter.default.publisher(for: WorkspaceCoordinator.didChange)) { note in
            guard let app, note.object as? WorkspaceCoordinator === app.workspaces else { return }
            if app.workspaces.snapshot != savedLayouts { savedLayouts = app.workspaces.snapshot }
        }
    }

    private var workspaceSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L10n.text("workspace.savedLayouts")).fontWeight(.medium)
            Text(L10n.format("workspace.savedCount", savedLayouts.records.count))
                .foregroundStyle(.secondary).accessibilityIdentifier("workspace.savedCount")
        }
    }

    private var workspaceActions: some View {
        let app = NSApp.delegate as? AppDelegate
        return HStack {
            Button(L10n.text("workspace.manageShort")) {
                if let navigation {
                    navigation.go(to: .workspaces)
                } else {
                    SettingsWindowController.shared.open(.workspaces)
                }
            }
            .accessibilityIdentifier("workspace.manage")
            Button(L10n.text("workspace.clearAction"), role: .destructive) {
                guard let app, let window = NSApp.keyWindow else { return }
                WorkspaceManagement.clear(using: app.workspaces, in: window)
            }
            .disabled(!savedLayouts.isWritable || savedLayouts.records.isEmpty)
            .accessibilityIdentifier("workspace.clear")
        }
        .buttonStyle(.glass)
    }

    private func reveal(_ urls: [URL], identifier: String) -> some View {
        Button(L10n.text("sftp.transfer.showInFinder")) {
            model.revealCopies(urls) { NSWorkspace.shared.activateFileViewerSelecting($0) }
        }
        .buttonStyle(.glass)
        .disabled(urls.isEmpty)
        .accessibilityIdentifier(identifier)
    }

    private var dropped: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("settings.label.droppedCopies")).fontWeight(.medium)
            Text(model.droppedCopiesStatus.message)
            Text(L10n.text("settings.help.droppedCopies")).foregroundStyle(.secondary)
            HStack {
                reveal(model.dropRoots, identifier: "dropped-copies-reveal")
                if let action = model.droppedCopiesStatus.actionTitle {
                    Button(action) { confirmDrops = true }
                        .buttonStyle(.glass)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dropped-copies")
        .alert(L10n.text("settings.droppedCopies.confirmTitle"), isPresented: $confirmDrops) {
            Button(L10n.text("settings.droppedCopies.confirmAction"), role: .destructive) {
                model.cleanDroppedCopies()
            }
            Button(L10n.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("settings.droppedCopies.confirmMessage"))
        }
    }

    private var remote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("settings.label.remoteCopies")).fontWeight(.medium)
            Text(model.remoteSummary).accessibilityIdentifier("remote-copies-status")
            if let inventory = model.remoteInventory {
                review(inventory)
            }
            Text(L10n.text("settings.copies.help")).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack { remoteActions }
                VStack(alignment: .leading) { remoteActions }
            }
            if let result = model.remoteResult {
                Text(L10n.format("settings.copies.removed", SettingsModel.usage(result.count, bytes: result.bytes))
                    + " · " + L10n.format("settings.copies.skipped", result.skipped))
                    .accessibilityIdentifier("remote-copies-result")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remote-copies")
        .alert(L10n.text("settings.copies.clean"), isPresented: Binding(
            get: { preview != nil }, set: { if !$0 { preview = nil } }), presenting: preview
        ) { item in
            let actions = confirmationActions(item)
            actions.clean
            actions.cancel
        } message: { item in
            let estimate = SettingsModel.usage(item.eligible.count, bytes: item.estimated)
            Text(L10n.format("settings.copies.estimate", estimate) + "\n"
                + L10n.format("settings.copies.excluded", item.count - item.eligible.count) + "\n"
                + L10n.text("settings.copies.help"))
        }
    }

    func confirmationActions(_ item: RemoteEditStore.Inventory) -> (clean: Button<Text>, cancel: Button<Text>) {
        let clean = Button(L10n.text("settings.copies.clean"), role: .destructive) {
            model.measureRemote(clean: item)
        }
        return (clean, Button(L10n.text("common.cancel"), role: .cancel) {})
    }

    @ViewBuilder private func review(_ inventory: RemoteEditStore.Inventory) -> some View {
        let title = L10n.format("settings.copies.pending", inventory.pending)
        if inventory.review.isEmpty {
            Text(title).foregroundStyle(.secondary)
        } else {
            DisclosureGroup(title) {
                LazyVStack(alignment: .leading) {
                    ForEach(inventory.review) { copy in
                        let host = SSHTarget.displayName(forKey: copy.host)
                        Text(verbatim: SFTPBrowserModel.peerText(host + ":" + copy.remotePath))
                            .font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
            }
            .accessibilityIdentifier("remote-copies-pending")
        }
    }

    @ViewBuilder private var remoteActions: some View {
        reveal([model.remoteStore?.rootURL ?? RemoteEditStore.defaultRootURL], identifier: "remote-copies-reveal")
        Button(L10n.text("settings.copies.clean")) { preview = model.remoteInventory }
            .buttonStyle(.glass)
            .disabled(model.remoteInventory?.eligible.isEmpty != false)
            .accessibilityIdentifier("remote-copies-clean")
    }
}
