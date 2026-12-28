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
import SwiftUI

struct WorkspacesSettingsView: View {
    @Bindable var model: SettingsModel
    @State private var snapshot = WorkspaceStore.Snapshot()
    @State private var items = [WorkspaceItem]()
    @State private var remoteProjects = RemoteProjectStore.Snapshot()
    @State private var inspectingID: UUID?

    private var app: AppDelegate? { NSApp.delegate as? AppDelegate }
    private var parentWindow: NSWindow? { SettingsWindowController.shared.window ?? NSApp.keyWindow }

    var body: some View {
        SettingsPage {
            savedWorkspacesSection
            remoteProjectsSection
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: WorkspaceCoordinator.didChange)) { note in
            guard let app, note.object as? WorkspaceCoordinator === app.workspaces else { return }
            syncFromCoordinator()
        }
        .sheet(item: Binding(
            get: { inspectingID.flatMap { id in items.first { $0.id == id } } },
            set: { inspectingID = $0?.id }
        )) { item in
            WorkspaceDetails(item: item, readOnly: !snapshot.isWritable) { intent in
                handleDetailIntent(intent, item: item)
            }
            .frame(width: 540, height: min(520, max(320, 120 + CGFloat(item.record.tabs.count) * 76)))
        }
    }

    private var savedWorkspacesSection: some View {
        SettingsSection(
            L10n.text("workspace.savedLayouts"),
            summary: L10n.text("workspace.explanation"),
            action: items.isEmpty ? nil : SettingsSectionAction(
                title: L10n.text("settings.action.new"),
                symbol: "plus.circle",
                identifier: "workspaces-settings-new",
                disabled: !snapshot.isWritable,
                handler: createWorkspace
            )
        ) {
            if !snapshot.isWritable {
                Label(L10n.text("workspace.readOnly"), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if items.isEmpty {
                VStack(spacing: CortaDesign.Spacing.row) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(L10n.text("workspace.empty"))
                        .foregroundStyle(.secondary)
                    Button(action: createWorkspace) {
                        Label(L10n.text("workspace.newAction"), systemImage: "plus")
                    }
                    .cortaSecondaryGlassButton()
                    .disabled(!snapshot.isWritable)
                    .accessibilityIdentifier("workspaces.new")
                    if !snapshot.isWritable {
                        Button(action: refreshAll) {
                            Label(L10n.text("sftp.action.refresh"), systemImage: "arrow.clockwise")
                        }
                        .cortaSecondaryGlassButton()
                        .accessibilityIdentifier("workspaces.refresh")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ForEach(items) { item in
                    row(item)
                }
                HStack(spacing: 10) {
                    Button(action: refreshAll) {
                        Label(L10n.text("sftp.action.refresh"), systemImage: "arrow.clockwise")
                    }
                    .accessibilityIdentifier("workspaces.refresh")

                    Spacer(minLength: 12)

                    Button(L10n.text("workspace.clearAction"), role: .destructive) {
                        guard let app, let window = parentWindow else { return }
                        WorkspaceManagement.clear(using: app.workspaces, in: window)
                    }
                    .disabled(!snapshot.isWritable || snapshot.records.isEmpty)
                    .accessibilityIdentifier("workspaces.clear")
                }
                .cortaSecondaryGlassButton()
            }
        }
        .settingTarget(.savedWorkspaces)
    }

    private var remoteProjectsSection: some View {
        SettingsSection(L10n.text("project.title"), summary: L10n.text("project.localDataHelp")) {
            HStack(spacing: CortaDesign.Spacing.row) {
                Text(L10n.format("workspace.linkedRemoteCount", remoteProjects.projects.count))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button(L10n.text("project.command")) {
                    app?.showRemoteProjects(for: nil)
                }
                .cortaSecondaryGlassButton()
                .accessibilityIdentifier("workspaces.remoteProjects")
            }
        }
        .settingTarget(.remoteProjects)
    }

    private func row(_ item: WorkspaceItem) -> some View {
        HStack(spacing: CortaDesign.Spacing.row) {
            Image(systemName: symbol(for: item))
                .foregroundStyle(item.action.isLive ? Color.accentColor : Color.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.record.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.tail)
                let meta = item.subtitle == item.countLabel
                    ? item.subtitle
                    : item.subtitle + "  ·  " + item.countLabel
                Text(verbatim: meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let linked = remoteProjects[item.id] {
                    Label(
                        linked.target.displayName + ":" + linked.directory,
                        systemImage: "network"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            Button(item.action.isLive ? L10n.text("workspace.switchTo") : L10n.text("workspace.open")) {
                app?.workspaces.request(item.id)
            }
            .cortaSecondaryGlassButton()
            .fixedSize()
            Menu {
                Button(L10n.text("workspace.inspect")) { inspectingID = item.id }
                WorkspaceEditActions(item: item, readOnly: !snapshot.isWritable) { intent in
                    performRowIntent(intent, item: item)
                }
            } label: {
                Image(systemName: "ellipsis.circle").cortaIconTarget()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L10n.format("workspace.more", item.record.name))
        }
    }

    private func symbol(for item: WorkspaceItem) -> String {
        switch item.action {
        case .current: "checkmark.circle"
        case .closing: "exclamationmark.circle"
        case .opening: "clock"
        case .focus: "macwindow"
        case .open: "square.grid.2x2"
        }
    }

    private func reload() {
        syncFromCoordinator()
        loadRemoteProjects()
    }

    private func refreshAll() {
        Task {
            await app?.workspaces.refreshFromDisk()
            loadRemoteProjects()
        }
    }

    private func syncFromCoordinator() {
        guard let app else { return }
        snapshot = app.workspaces.snapshot
        items = app.workspaces.items(from: nil)
        if let inspectingID, !items.contains(where: { $0.id == inspectingID }) {
            self.inspectingID = nil
        }
    }

    private func loadRemoteProjects() {
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                (try? RemoteProjectStore().load()) ?? RemoteProjectStore.Snapshot()
            }.value
            remoteProjects = loaded
        }
    }

    private func createWorkspace() {
        guard snapshot.isWritable else { return }
        app?.presentNewWorkspace(over: parentWindow, source: nil)
    }

    private func performRowIntent(_ intent: WorkspaceBrowser.Intent, item: WorkspaceItem) {
        guard let app, let window = parentWindow else { return }
        switch intent {
        case .inspect:
            inspectingID = item.id
        case .rename:
            WorkspaceManagement.rename(item, using: app.workspaces, in: window)
        case .remove:
            WorkspaceManagement.remove(item, using: app.workspaces, in: window)
        case .reuse:
            presentMapping(item, relocating: false, in: window, coordinator: app.workspaces)
        case .relocate:
            presentMapping(item, relocating: true, in: window, coordinator: app.workspaces)
        case .project:
            app.showRemoteProjects(for: item.id)
        default:
            break
        }
    }

    private func handleDetailIntent(_ intent: WorkspaceBrowser.Intent, item: WorkspaceItem) {
        switch intent {
        case .back, .dismiss:
            inspectingID = nil
        default:
            inspectingID = nil
            DispatchQueue.main.async {
                performRowIntent(intent, item: item)
            }
        }
    }

    private func presentMapping(
        _ item: WorkspaceItem, relocating: Bool, in window: NSWindow, coordinator: WorkspaceCoordinator
    ) {
        guard window.attachedSheet == nil,
            let review = WorkspaceMappingReview(item.record, coordinator: coordinator, relocating: relocating)
        else { return }
        let panel = WorkspaceMappingPanel(review: review, parent: window)
        coordinator.suspendAutoSave()
        window.beginSheet(panel) { _ in
            coordinator.resumeAutoSave()
            guard panel.result != nil else { review.cancel(); return }
            if let temporary = panel.temporaryWindow {
                temporary.window?.makeKeyAndOrderFront(nil)
            } else {
                let key = relocating ? "workspace.updatedNotice" : "workspace.savedNotice"
                WorkspaceNotice.show(L10n.text(key), in: window)
            }
        }
    }
}
