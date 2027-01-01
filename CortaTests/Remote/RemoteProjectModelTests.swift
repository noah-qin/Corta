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
import Testing

@testable import Corta

@MainActor
struct RemoteProjectModelTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Corta-project-\(UUID())")
    let dev = WorkspaceDirectoryTests.workspace("Dev", paths: ["/tmp/My Project"])
    let other = WorkspaceDirectoryTests.workspace("Search")

    func fresh() async throws -> RemoteProjectModel {
        let store = WorkspaceStore(directory: root)
        let manager = WorkspaceCoordinator(store: store)
        manager.install(try store.replace([dev, other], reviewing: store.load()))
        manager.finishStartup()
        let model = RemoteProjectModel(coordinator: manager, store: RemoteProjectStore(directory: root))
        model.loadAliases = { ["test-box", "other-box"] }
        model.load(prefer: dev.id)
        await waitUntil("project list loaded") { model.activity == nil }
        return model
    }

    func finish() { try? FileManager.default.removeItem(at: root) }

    @Test func onlyExplicitActionsSaveOrConnect() async throws {
        defer { finish() }
        let model = try await fresh()
        let manual = try Data(contentsOf: model.coordinator.store.fileURL)
        var connections: [(RemoteProjectModel.Operation, RemoteProject)] = []
        model.open = { connections.append(($0, $1)) }
        #expect(model.selection == dev.id)
        #expect(model.selected?.startPaths == ["/tmp/My Project"])
        #expect(model.draft.fields.isEmpty && model.draft.directory.isEmpty)
        model.pick("test-box")
        model.draft.directory = "/srv/My Project"
        let files = try #require(model.propose(.sftp))
        #expect(files.project.usesAlias)
        model.cancel(files)
        let shell = try #require(model.propose(.ssh))
        model.cancel(shell)
        #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path))
        #expect(connections.isEmpty)
        model.save()
        await waitUntil("linked") { model.activity == nil }
        let saved = try #require(model.saved)
        #expect(saved.directory == "/srv/My Project")
        #expect(saved.target == SSHTarget(host: "test-box") && saved.usesAlias)
        #expect(try model.store.load().projects == [saved])
        #expect(connections.isEmpty)
        try await checkReopenedPanel(model, saved: saved)
        model.select(other.id)
        #expect(model.draft.fields.isEmpty && model.saved == nil)
        model.select(dev.id)
        let pending = try #require(model.propose(.sftp))
        model.draft.directory = "/srv/New Folder"
        model.approve(pending)
        #expect(connections.isEmpty)
        model.approve(try #require(model.propose(.ssh)))
        await waitUntil("deliberate SSH") { model.activity == nil }
        #expect(connections.map(\.0) == [.ssh])
        #expect(connections.first?.1.directory == "/srv/New Folder")
        #expect(try model.store.load()[dev.id] == saved)
        #expect(try Data(contentsOf: model.coordinator.store.fileURL) == manual)
        #expect(model.coordinator.owner(dev.id) == nil)
    }

    private func checkReopenedPanel(_ model: RemoteProjectModel, saved: RemoteProject) async throws {
        // RE04-N / RE05-B: install the observer before a new panel reads
        // the persisted link. Neither restoration nor a second proposal
        // while the first is pending may dispatch a connection.
        let reopened = RemoteProjectModel(
            coordinator: model.coordinator, store: RemoteProjectStore(directory: root))
        reopened.loadAliases = model.loadAliases
        var opened = false
        reopened.open = { _, _ in opened = true }
        reopened.load(prefer: dev.id)
        await waitUntil("saved project restored") { reopened.activity == nil }
        #expect(reopened.saved == saved)
        #expect(reopened.selected?.startPaths == model.selected?.startPaths)
        let proposal = try #require(reopened.propose(.ssh))
        #expect(proposal.project == saved)
        #expect(reopened.propose(.sftp) == nil)
        reopened.cancel(proposal)
        let next = try #require(reopened.propose(.sftp))
        #expect(next.project == saved)
        reopened.cancel(next)
        #expect(!opened)
    }

    @Test func selectionChangesAndClosedPanelsInvalidateLateAnswers() async throws {
        defer { finish() }
        let model = try await fresh()
        var calls = 0
        model.open = { _, _ in calls += 1 }
        model.pick("test-box")
        model.draft.directory = "/srv/app"
        model.save()
        await waitUntil("saved before switching") { model.activity == nil }
        var release: CheckedContinuation<[String], Never>?
        model.loadAliases = { await withCheckedContinuation { release = $0 } }
        model.approve(try #require(model.propose(.sftp)))
        await waitUntil("checking host again") { release != nil }
        model.select(other.id)
        release?.resume(returning: ["test-box"])
        release = nil
        await Task.yield()
        #expect(calls == 0)
        #expect(model.selected?.id == other.id)
        model.pick("test-box")
        model.draft.directory = "/tmp/project"
        model.approve(try #require(model.propose(.ssh)))
        await waitUntil("late check") { release != nil }
        model.invalidate()
        release?.resume(returning: ["test-box"])
        await Task.yield()
        #expect(calls == 0 && model.activity == nil)
    }

    @Test func removedAliasRequiresADeliberateReplacement() async throws {
        defer { finish() }
        let model = try await fresh()
        var connections: [RemoteProject] = []
        model.open = { _, project in connections.append(project) }
        model.pick("test-box")
        model.draft.directory = "/srv/app"
        model.save()
        await waitUntil("saved destination") { model.activity == nil }
        let proposal = try #require(model.propose(.sftp))
        model.loadAliases = { ["new-box"] }
        model.approve(proposal)
        await waitUntil("alias rechecked") { model.activity == nil }
        #expect(connections.isEmpty)
        #expect(model.message == L10n.text("project.aliasUnavailable"))
        #expect(model.aliases == ["new-box"])
        model.save()
        await waitUntil("saving a removed alias refused") { model.activity == nil }
        #expect(model.isError && model.saved?.target.host == "test-box")
        model.pick("new-box")
        model.approve(try #require(model.propose(.sftp)))
        await waitUntil("confirmed replacement") { model.activity == nil }
        #expect(connections.map(\.target.host) == ["new-box"])
        #expect(model.saved?.target.host == "test-box")
    }

    @Test func explicitEntryDoesNotPersistSecretsOrImplicitlyAdoptAnotherWorkspace() async throws {
        defer { finish() }
        let model = try await fresh()
        model.draft.fields = SSHTargetFields(host: "tester@box", port: "2222")
        model.draft.directory = "/srv/app"
        model.save()
        await waitUntil("explicit destination written") { model.activity == nil }
        let project = try #require(model.saved)
        #expect(!project.usesAlias && project.target.key == "tester@box:2222")
        let action = try #require(model.propose(.ssh))
        let replacement = WorkspaceDirectoryTests.workspace(dev.name)
        let manager = model.coordinator
        let updated = try manager.store.replace([replacement], reviewing: manager.snapshot)
        manager.install(updated)
        model.layoutsChanged()
        var launches = 0
        model.open = { _, _ in launches += 1 }
        model.approve(action)
        #expect(launches == 0)
        #expect(model.selected == nil && model.saved == project)
        #expect(model.propose(.ssh) == nil)
        model.select(replacement.id)
        #expect(model.saved == nil && model.draft.fields.host.isEmpty)
        model.select(dev.id)
        model.approve(try #require(model.propose(.remove)))
        await waitUntil("orphan link removed") { model.activity == nil }
        #expect(try model.store.load().projects.isEmpty)
        #expect(manager.store.load() == updated)
        #expect(launches == 0)
    }
}

extension RemoteProjectModelTests {
    @Test func returningFromTheFailedBrowserRestoresTheTriedFolderAsAnUnsavedDraft() async throws {
        defer { finish() }
        let model = try await fresh()
        let tried = RemoteProject(workspaceID: other.id, target: SSHTarget(host: "test-box"),
                                  directory: "/srv/renamed", usesAlias: true)
        model.load(prefer: other.id, editing: tried)
        await waitUntil("editing a failed connection") { model.activity == nil }
        let proposal = try #require(model.propose(.sftp))
        #expect(proposal.project == tried)
        model.cancel(proposal)
        #expect(model.saved == nil && model.selected?.id == other.id)
        model.select(dev.id, editing: tried)
        #expect(model.draft.directory == tried.directory && model.selection == other.id)
        model.cancelEditing()
        model.select(dev.id, editing: tried)
        #expect(model.draft.directory.isEmpty && model.draft.fields.isEmpty)
        model.draft.directory = "/srv/stale"
        model.select(other.id, editing: tried)
        #expect(model.draft.directory == "/srv/stale" && model.selection == dev.id)
        model.cancelEditing()
        model.select(other.id, editing: tried)
        #expect(model.draft.directory == "/srv/renamed")
        #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path))
    }

    @Test func typedAliasIsRecheckedAndLayoutChangesKeepTheDraft() async throws {
        defer { finish() }
        let model = try await fresh()
        var connections: [RemoteProject] = []
        model.open = { _, project in connections.append(project) }
        model.draft.fields.host = "test-box"
        model.draft.directory = "/srv/app"
        model.save()
        await waitUntil("typed alias saved") { model.activity == nil }
        #expect(model.saved?.usesAlias == true)
        let proposal = try #require(model.propose(.sftp))
        model.loadAliases = { ["new-box"] }
        model.approve(proposal)
        await waitUntil("typed alias rechecked") { model.activity == nil }
        #expect(connections.isEmpty)
        #expect(model.message == L10n.text("project.aliasUnavailable"))
        model.draft.directory = "/srv/keep"
        let renamed = Workspace(
            id: dev.id, name: "Dev renamed", size: dev.size, tabs: dev.tabs,
            selectedTabIndex: dev.selectedTabIndex)
        let manager = model.coordinator
        manager.install(try manager.store.replace([renamed, other], reviewing: manager.snapshot))
        model.layoutsChanged()
        #expect(model.draft.directory == "/srv/keep")
        #expect(model.selected?.name == "Dev renamed")
    }

    @Test func missingInventoryAndEmptyInventoryHaveDifferentResults() async throws {
        defer { finish() }
        let model = try await fresh()
        model.draft.fields = SSHTargetFields(host: "test-box")
        model.draft.directory = "/srv/app"
        model.inspect = { _ in nil }
        model.review()
        await waitUntil("inventory unavailable") { model.activity == nil }
        #expect(model.copies == nil && model.message == L10n.text("project.unknown"))
        #expect(model.copyCheckFailed && !model.showingCopies)
        model.inspect = { _ in [] }
        model.review()
        await waitUntil("empty inventory") { model.activity == nil }
        #expect(model.copies == [] && model.message == nil)
        #expect(!model.copyCheckFailed && !model.showingCopies)
        model.draft.directory = "/srv/app-old"
        #expect(model.copies == nil && model.message == nil)
        #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path))
    }

    @Test func overviewAndCopyDetailsFollowTheSelectedProject() async throws {
        defer { finish() }
        let model = try await fresh()
        #expect(model.editingTarget)
        model.pick("test-box")
        model.draft.directory = "/srv/app"
        model.save()
        await waitUntil("saved target") { model.activity == nil }
        let saved = try #require(model.saved)
        #expect(!model.editingTarget && !model.showingCopies)
        model.inspect = { _ in
            [.init(id: "file", path: "/srv/app/file", content: .localChanges, conflict: true,
                   awaitingApproval: false, inUse: false, transferring: false)]
        }
        model.review()
        await waitUntil("copy results") { model.activity == nil }
        #expect(model.showingCopies)
        model.select(other.id)
        #expect(!model.showingCopies && model.copies == nil && model.editingTarget)
        model.select(dev.id, editing: saved)
        #expect(model.editingTarget)
        model.select(dev.id)
        #expect(!model.editingTarget && model.draft == RemoteProjectModel.Draft(saved))
        model.loadAliases = { ["replacement"] }
        model.load()
        await waitUntil("reloaded aliases") { model.activity == nil }
        #expect(model.missingAlias && !model.editingTarget && model.saved == saved)
    }

    @Test func aFreshPanelShowsTheFormBeforeOrAfterItsAsyncLoad() async throws {
        defer { finish() }
        let model = try await fresh()
        let panel = RemoteProjectsPanel(model: model)
        defer { panel.close() }
        let content = try #require(panel.contentView)
        #expect(content.bounds.width >= panel.contentMinSize.width)
        #expect(content.bounds.height >= panel.contentMinSize.height)

        // The unexpanded form should show the copy review above the fixed actions.
        func form(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = form(in: child) { return scroll }
            }
            return nil
        }
        await waitUntil("remote project form laid out") {
            content.layoutSubtreeIfNeeded()
            return (form(in: content)?.documentView?.frame.height ?? 0) > 0
        }
        let scroll = try #require(form(in: content))
        let document = try #require(scroll.documentView)
        #expect(document.frame.height <= scroll.contentSize.height + 1)
    }

    @Test func commandAndPaletteAreUnboundByDefault() {
        let command = TerminalCommand.remoteProjects
        #expect(command.rawValue == "remote-projects")
        #expect(command.defaultShortcut == nil)
        #expect(command.action == #selector(AppDelegate.remoteProjects(_:)))
        let palette = CommandPaletteModel(agents: { [] })
        palette.query = command.title
        #expect(palette.selectedCommand == command)
    }

    @Test func privateAndRegularPanelsKeepSeparateDraftsAndConnectionScopes() {
        let app = AppDelegate()
        let regular = app.projectPanel(for: .regular)
        let isolated = app.projectPanel(for: .privateWindow)
        defer { regular.close(); isolated.close() }
        #expect(!regular.isVisible && !isolated.isVisible)
        #expect(RemoteProjectsPanel.Scope(window: regular) == .regular)
        #expect(RemoteProjectsPanel.Scope(window: isolated) == .privateWindow)
        #expect(isolated.title.contains(L10n.text("privacy.tab")))
        isolated.model.draft.fields.host = "private.example"
        #expect(regular.model.draft.fields.host.isEmpty)
        #expect(app.projectPanel(for: .privateWindow) === isolated)
        #expect(app.projectPanel(for: .regular) === regular)
    }

    @Test func reusingPanelsOnlySwitchesTheCleanScope() async throws {
        defer { finish() }
        let app = AppDelegate()
        let regular = try await fresh()
        let isolated = RemoteProjectModel(coordinator: regular.coordinator, store: regular.store)
        isolated.loadAliases = { ["test-box"] }
        isolated.load(prefer: dev.id)
        await waitUntil("private panel ready") { isolated.activity == nil }
        let first = RemoteProjectsPanel(model: regular)
        let second = RemoteProjectsPanel(model: isolated, scope: .privateWindow)
        app.projectPanels = [.regular: first, .privateWindow: second]
        defer { first.close(); second.close() }
        var calls = 0
        regular.open = { _, _ in calls += 1 }
        isolated.open = { _, _ in calls += 1 }
        regular.pick("test-box")
        regular.draft.fields.user = "alice"
        regular.draft.fields.port = "2222"
        regular.draft.directory = "/srv/work"
        let draft = regular.draft
        let incoming = RemoteProject(workspaceID: other.id, target: SSHTarget(host: "incoming"),
                                     directory: "/incoming", usesAlias: false)
        app.showRemoteProjects(for: other.id)
        app.showRemoteProjects(for: dev.id)
        app.showRemoteProjects(for: other.id, editing: incoming)
        #expect(regular.draft == draft && regular.selection == dev.id && regular.editingTarget)
        let proposal = try #require(regular.propose(.ssh))
        app.showRemoteProjects(for: other.id, editing: incoming)
        app.showRemoteProjects(for: other.id, editing: incoming, scope: .privateWindow)
        #expect(regular.pending?.id == proposal.id && isolated.pending == nil)
        #expect(isolated.selection == other.id && isolated.draft == RemoteProjectModel.Draft(incoming))
        #expect(regular.draft == draft && regular.selection == dev.id)
        regular.cancel(proposal)
        regular.save()
        await waitUntil("regular saved") { regular.activity == nil }
        app.showRemoteProjects(for: other.id)
        app.showRemoteProjects(for: dev.id, scope: .privateWindow)
        #expect(regular.selection == other.id && regular.draft == RemoteProjectModel.Draft())
        #expect(isolated.draft == RemoteProjectModel.Draft(incoming) && isolated.editingTarget)
        #expect(try regular.store.load().projects.map(\.id) == [dev.id])
        #expect(calls == 0)
    }

    @Test func privateProjectFilesKeepDirectoryWithoutSharingHostsOrManagedCopies() throws {
        let project = RemoteProject(workspaceID: dev.id, target: SSHTarget(host: "test-box"),
                                    directory: "/srv/Private Project", usesAlias: true)
        let files = try #require(SFTPBrowserController.projectBrowser(project, isPrivate: true))
        defer { files.close() }
        let model = files.model
        #expect(files.window?.isVisible == false)
        #expect(RemoteProjectsPanel.Scope(window: files.window) == .privateWindow)
        #expect(model.isPrivate && model.client == nil)
        #expect(model.projectSelection == project && model.projectDirectory == project.directory)
        #expect(model.shouldStartConnection == nil && model.onConnected == nil)
        #expect(model.onEditFile == nil && model.onEditProject != nil)
        let invalid = RemoteProject(workspaceID: dev.id, target: project.target,
                                    directory: "/../escape", usesAlias: true)
        #expect(SFTPBrowserController.projectBrowser(invalid, isPrivate: true) == nil)
    }

    @Test func removedTypedAliasStaysBlockedOnRepeatedAttempt() async throws {
        defer { finish() }
        let model = try await fresh()
        model.draft.fields.host = "test-box"
        model.draft.directory = "/srv/app"
        model.draft.alias = nil
        model.loadAliases = { [] }
        model.save()
        await waitUntil("first save rejected") { model.activity == nil && model.isError }
        #expect(model.missingAlias)
        #expect(model.propose(.ssh) == nil)
        #expect(model.saved == nil)
        model.draft.fields.host = "other.example"
        #expect(!model.missingAlias)
    }
}
