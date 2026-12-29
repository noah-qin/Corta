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

import Foundation
import Testing

@testable import Corta

extension RemoteProjectModelTests {
    private func linked() async throws -> RemoteProjectModel {
        let model = try await fresh()
        model.pick("test-box")
        model.draft.directory = "/srv/original"
        model.save()
        await waitUntil("original saved") { model.activity == nil }
        #expect(model.saved?.id == dev.id && !model.editingTarget)
        return model
    }

    private func edit(_ model: RemoteProjectModel) {
        model.editingTarget = true
        model.pick("other-box")
        model.draft.fields.user = "alice"
        model.draft.fields.port = "02222"
        model.draft.directory = "/srv/My Draft"
    }

    @Test func byteDistinctDirectoryEditRevokesApprovalAndSurvivesReentry() async throws {
        defer { finish() }
        let model = try await linked()
        var calls = 0
        model.open = { _, _ in calls += 1 }
        model.editingTarget = true
        model.draft.directory = "/srv/é"
        model.save()
        await waitUntil("composed path saved") { model.activity == nil }
        let original = try #require(model.saved?.directory)
        try #require(original.utf8.elementsEqual("/srv/é".utf8))
        let proposal = try #require(model.propose(.sftp))

        let changed = "/srv/e\u{301}"
        model.editingTarget = true
        model.draft.directory = changed
        #expect(model.hasChanges && model.pending == nil)
        model.approve(proposal)
        await waitUntil("stale connection ignored") { model.activity == nil }
        model.reopen(other.id)
        #expect(model.selection == dev.id && model.editingTarget)
        #expect(model.draft.directory.utf8.elementsEqual(changed.utf8))
        let persisted = try #require(model.store.load()[dev.id])
        #expect(persisted.directory.utf8.elementsEqual(original.utf8))
        #expect(calls == 0)
    }

    @Test func editsInvalidateRemovalEvenAfterReturningToTheSavedTarget() async throws {
        defer { finish() }
        let model = try await linked()
        let before = try Data(contentsOf: model.store.fileURL)
        let saved = try #require(model.saved)
        let stale = try #require(model.propose(.remove))
        edit(model)
        let draft = model.draft
        #expect(model.pending == nil && model.hasChanges)
        #expect(model.propose(.remove) == nil)
        model.approve(stale)
        await waitUntil("stale removal ignored") { model.activity == nil }
        #expect(model.draft == draft && model.editingTarget)
        #expect(model.saved == saved)

        model.cancelEditing()
        #expect(!model.hasChanges && model.draft == RemoteProjectModel.Draft(saved))
        let current = try #require(model.propose(.remove))
        model.approve(stale)
        #expect(model.pending?.id == current.id)
        model.cancel(current)
        #expect(try Data(contentsOf: model.store.fileURL) == before)
    }

    @Test func repeatedRequestsPreserveEveryFieldUntilSave() async throws {
        defer { finish() }
        let model = try await linked()
        var calls = 0
        model.open = { _, _ in calls += 1 }
        let before = try Data(contentsOf: model.store.fileURL)
        let incoming = RemoteProject(workspaceID: other.id, target: SSHTarget(host: "incoming"),
                                     directory: "/incoming", usesAlias: false)
        edit(model)
        let unsaved = model.draft
        model.select(other.id)
        model.select(dev.id)
        model.select(other.id, editing: incoming)
        model.select(dev.id, editing: model.snapshot?[dev.id])
        #expect(model.draft == unsaved && model.editingTarget)
        #expect(model.selection == dev.id)
        #expect(try Data(contentsOf: model.store.fileURL) == before)
        #expect(calls == 0)
        model.save()
        await waitUntil("edited destination saved") { model.activity == nil }
        #expect(model.saved?.target.key == "alice@other-box:2222")
        #expect(model.saved?.directory == unsaved.directory && !model.editingTarget)
        model.select(other.id, editing: incoming)
        #expect(model.selection == other.id && model.editingTarget)
        #expect(model.draft == RemoteProjectModel.Draft(incoming))
        #expect(try model.store.load()[other.id] == nil)
        #expect(calls == 0)
    }

    @Test func onlyAnUnspecifiedInitialRequestDefaultsToTheFirstRow() async throws {
        defer { finish() }
        let original = try await linked()
        let model = RemoteProjectModel(coordinator: original.coordinator, store: original.store)
        model.loadAliases = { ["test-box"] }
        var calls = 0
        model.open = { _, _ in calls += 1 }
        let before = try Data(contentsOf: model.store.fileURL)
        model.load()
        await waitUntil("default workspace") { model.activity == nil }
        #expect(model.selection == dev.id && model.saved == original.saved)
        model.load(prefer: UUID())
        await waitUntil("unknown workspace") { model.activity == nil }
        #expect(model.selection == nil && !model.canEdit && !model.editingTarget)
        model.load()
        await waitUntil("reload after unknown workspace") { model.activity == nil }
        #expect(model.selection == nil && model.saved == nil)
        model.save()
        await waitUntil("no save") { model.activity == nil }
        for operation in [RemoteProjectModel.Operation.remove, .ssh, .sftp] {
            let proposal = model.propose(operation)
            #expect(proposal == nil)
            if let proposal { model.approve(proposal) }
            await waitUntil("no side effects") { model.activity == nil }
        }
        #expect(calls == 0)
        #expect(try Data(contentsOf: model.store.fileURL) == before)
        model.select(other.id)
        #expect(model.selection == other.id && model.editingTarget)
        model.select(UUID())
        #expect(model.selection == nil && !model.canEdit)
    }

    @Test func reloadKeepsRawTypedAliasAndBlocksFallbackToAHostname() async throws {
        defer { finish() }
        let model = try await fresh()
        model.draft.fields = SSHTargetFields(host: "alice@test-box", port: "02222")
        model.draft.directory = "/srv/My Folder"
        let draft = model.draft
        model.loadAliases = { ["other-box"] }
        model.load()
        await waitUntil("aliases refreshed") { model.activity == nil }
        #expect(model.aliases == ["other-box"] && model.missingAlias)
        #expect(model.draft == draft && model.selection == dev.id && model.editingTarget)
        #expect(model.propose(.ssh) == nil && model.propose(.sftp) == nil)
        model.save()
        await waitUntil("blocked save") { model.activity == nil }
        #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path))
    }

    @Test func aDeletedWorkspaceCannotRedirectAnUnsavedDraftOrALateLoad() async throws {
        defer { finish() }
        let model = try await linked()
        model.select(other.id)
        edit(model)
        let draft = model.draft
        var release: CheckedContinuation<[String], Never>?
        model.loadAliases = { await withCheckedContinuation { release = $0 } }
        model.load()
        await waitUntil("reload paused") { release != nil }
        let manager = model.coordinator
        manager.install(try manager.store.replace([dev], reviewing: manager.snapshot))
        model.layoutsChanged()
        release?.resume(returning: ["test-box", "other-box"])
        await waitUntil("reload resolved") { model.activity == nil }
        #expect(model.selection != dev.id && !model.canEdit)
        #expect(model.draft == draft && model.editingTarget)
        #expect(model.propose(.remove) == nil)
        #expect(model.propose(.ssh) == nil && model.propose(.sftp) == nil)
        #expect(try model.store.load().projects.map(\.id) == [dev.id])
    }
}

extension RemoteProjectModelTests {
    @Test func reentryCannotReplaceAProposalAndCancellationCannotBeReplayed() async throws {
        defer { finish() }
        let model = try await linked()
        let saved = try #require(model.saved)
        let before = try Data(contentsOf: model.store.fileURL)
        let incoming = RemoteProject(workspaceID: other.id, target: SSHTarget(host: "incoming"),
                                     directory: "/incoming", usesAlias: false)
        var calls: [RemoteProject] = []
        model.open = { _, project in calls.append(project) }
        for operation in [RemoteProjectModel.Operation.remove, .ssh, .sftp] {
            let pending = try #require(model.propose(operation))
            model.reopen(other.id, editing: incoming)
            model.load(prefer: other.id)
            model.select(other.id)
            model.save()
            #expect(model.propose(.remove) == nil)
            #expect(model.pending?.id == pending.id && model.pending?.project == saved)
            #expect(model.pending?.operation == operation && model.activity == nil)
            #expect(model.selection == dev.id && !model.editingTarget)
            model.cancel(pending)
            #expect(model.pending == nil)
            let next = try #require(model.propose(operation))
            model.approve(pending)
            model.cancel(pending)
            #expect(model.pending?.id == next.id)
            model.cancel(next)
        }
        #expect(calls.isEmpty)
        #expect(try Data(contentsOf: model.store.fileURL) == before)
        model.reopen(other.id)
        #expect(model.selection == other.id && model.editingTarget)
    }

    @Test func renamingPreservesEditsButInvalidatesConfirmation() async throws {
        defer { finish() }
        let model = try await linked()
        var calls = 0
        model.open = { _, _ in calls += 1 }
        edit(model)
        let draft = model.draft
        let pending = try #require(model.propose(.sftp))
        let manager = model.coordinator
        var renamed = dev
        renamed.name = "New name"
        manager.install(try manager.store.replace([renamed, other], reviewing: manager.snapshot))
        model.layoutsChanged()
        model.approve(pending)
        #expect(model.pending == nil && model.activity == nil && calls == 0)
        #expect(model.selection == dev.id && model.selected?.name == renamed.name)
        #expect(model.draft == draft && model.editingTarget)
        model.cancelEditing()
        #expect(!model.hasChanges && !model.editingTarget)
        #expect(model.draft == RemoteProjectModel.Draft(model.saved))
        let removal = try #require(model.propose(.remove))
        manager.install(try manager.store.replace([other], reviewing: manager.snapshot))
        model.approve(removal)
        await waitUntil("stale removal rejected") { model.activity == nil }
        #expect(try model.store.load()[dev.id] != nil)
        model.layoutsChanged()
        model.reopen(dev.id)
        #expect(model.selection == nil && model.propose(.remove) == nil)
        model.load(prefer: dev.id)
        await waitUntil("deleted request rejected") { model.activity == nil }
        #expect(model.selection == nil && model.propose(.remove) == nil)
    }

    @Test func aNewAliasRequiresAnotherConfirmation() async throws {
        defer { finish() }
        let model = try await fresh()
        var opened: [RemoteProject] = []
        model.open = { _, project in opened.append(project) }
        model.draft.fields.host = "new-box"
        model.draft.directory = "/srv/new"
        let first = try #require(model.propose(.ssh))
        #expect(!first.project.usesAlias)
        model.loadAliases = { ["new-box"] }
        model.approve(first)
        await waitUntil("new alias detected") { model.activity == nil }
        #expect(opened.isEmpty && model.isError)
        let second = try #require(model.propose(.ssh))
        #expect(second.project.usesAlias)
        model.approve(second)
        await waitUntil("confirmed alias") { model.activity == nil }
        model.approve(second)
        await waitUntil("duplicate approval ignored") { model.activity == nil }
        #expect(opened == [second.project])
        #expect(!FileManager.default.fileExists(atPath: model.store.fileURL.path))
    }

    @Test func reentryDuringLoadAndLateAliasResultsCannotReplaceTheCurrentDraft() async throws {
        defer { finish() }
        let model = try await linked()
        var release: CheckedContinuation<[String], Never>?
        var returned = false
        model.loadAliases = {
            let aliases = await withCheckedContinuation { release = $0 }
            returned = true
            return aliases
        }
        model.load(prefer: other.id)
        await waitUntil("load paused") { release != nil }
        model.reopen(dev.id, editing: model.saved)
        #expect(model.activity == .loading && !model.editingTarget)
        model.loadAliases = { ["test-box", "other-box"] }
        model.load(prefer: dev.id)
        await waitUntil("newer load finished") { model.activity == nil }
        edit(model)
        let draft = model.draft
        release?.resume(returning: ["stale"])
        await waitUntil("old load returned") { returned }
        #expect(model.draft == draft && model.editingTarget && model.selection == dev.id)
        #expect(model.aliases == ["test-box", "other-box"])
    }

    @Test func removingTheSharedLinkWhileConfirmingCannotLaunchTheOldDestination() async throws {
        defer { finish() }
        let model = try await linked()
        var calls = 0
        model.open = { _, _ in calls += 1 }
        edit(model)
        let draft = model.draft
        let pending = try #require(model.propose(.sftp))
        let removed = try model.store.replace([], reviewing: model.store.load())
        model.approve(pending)
        await waitUntil("changed links checked") { model.activity == nil }
        #expect(calls == 0 && model.pending == nil)
        #expect(model.message == L10n.text("project.stale"))
        #expect(model.draft == draft && model.editingTarget)
        #expect(try model.store.load() == removed)
    }

    @Test func committingUnchangedFieldsKeepsThePendingSheetAndSave() async throws {
        defer { finish() }
        let model = try await fresh()
        edit(model)
        let draft = model.draft
        let proposal = try #require(model.propose(.ssh))
        model.draft.fields.host = draft.fields.host
        #expect(model.pending?.id == proposal.id)
        model.cancel(proposal)
        model.save()
        model.draft.directory = draft.directory
        await waitUntil("save after field commit") { model.activity == nil }
        #expect(try model.store.load()[dev.id] == proposal.project)
        #expect(!model.hasChanges && !model.editingTarget)
    }
}
