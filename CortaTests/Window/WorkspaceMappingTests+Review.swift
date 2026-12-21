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

import Darwin
import Foundation
import Synchronization
import Testing

@testable import Corta

extension WorkspaceMappingTests {
    private func openReview(
        _ record: Workspace, relocating: Bool = false, store customized: WorkspaceStore? = nil
    ) throws -> WorkspaceMappingReview {
        let manager = WorkspaceCoordinator(store: customized ?? store)
        manager.install(store.load())
        manager.finishStartup()
        return try #require(WorkspaceMappingReview(record, coordinator: manager, relocating: relocating))
    }

    private func preview(_ form: WorkspaceMappingReview) async throws {
        #expect(form.source.isEmpty && form.target.isEmpty && !form.canCheck && !form.canSubmit)
        form.source = source
        form.target = target
        #expect(form.canCheck && form.mapping == nil)
        await form.preview()
        try #require(form.mapping != nil)
    }

    @Test func deferRemainingPreservesMatchesAndExplicitDecisionsUntilCommit() async throws {
        try prepare()
        defer { cleanup() }
        let saved = folders([source, other, source + "/new-module", source + "/missing"])
        let before = try store.replace([saved], reviewing: store.load())
        let review = try openReview(saved)
        try await preview(review)
        review.choose(.original, for: other)
        await review.replace(source + "/new-module", with: target + "/docs")
        #expect(!review.canSubmit)
        review.deferRemaining()
        #expect(review.canSubmit && store.load() == before)
        let once = review.mapping
        review.deferRemaining()
        #expect(review.mapping == once)
        let result = try await review.commit()
        #expect(result.panes.map(\.start) == [
            .mapped(.local, target), .mapped(.local, other), .mapped(.local, target + "/docs"), .chooseDirectory,
        ])
        #expect(store.load() == before)
        await review.replace(source + "/missing", with: target)
        #expect(review.mapping?.rows.last?.confirmed?.path == target)
        review.cancel()
        review.deferRemaining()
        #expect(!review.canSubmit && review.mapping == nil)
    }

    @Test func deferringFallbacksKeepsManualPanesManual() async throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let before = try store.replace([saved], reviewing: store.load())
        let review = try openReview(saved, relocating: true)
        review.source = other
        review.target = target
        await review.preview()
        review.deferRemaining()
        #expect(review.canSubmit && store.load() == before)
        let result = try await review.commit()
        #expect(result.panes.map(\.start) == [
            .chooseDirectory, .manualRemote(fallbackDirectory: nil),
            .manualPreset(fallbackDirectory: nil), .chooseDirectory,
        ])
    }

    @Test func temporaryByDefaultThenSaveAsWithASeparateNameAndIdentity() async throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let library = try store.replace([saved], reviewing: store.load())
        let form = try openReview(saved)
        try await preview(form)
        #expect(form.canSubmit && form.temporary && !form.saveCopy)
        let ephemeral = try await form.commit()
        #expect(ephemeral.id != saved.id && ephemeral.startPaths == [target, target + "/docs"])
        #expect(store.load() == library && form.coordinator.snapshot == library)
        form.saveCopy = true
        for name in ["", "   ", " Dev ", "deV", "bad\nname", String(repeating: "字", count: 200)] {
            form.name = name
            #expect(!form.canSubmit && form.nameError != nil)
        }
        form.name = "  Test copy  "
        #expect(form.canSubmit && form.nameError == nil && !form.temporary)
        let copy = try await form.commit()
        #expect(copy.name == "Test copy" && copy.id != saved.id && copy.id != ephemeral.id)
        #expect(form.coordinator.owner(copy.id) == nil && store.load().records == [saved, copy])
        #expect(form.coordinator.snapshot == store.load())
        await #expect(throws: WorkspaceStore.Failure.stale) { try await form.commit() }
    }

    @Test func changesInvalidateTheTableAndCancellationNeverWrites() async throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let original = try store.replace([saved], reviewing: store.load())
        let review = try openReview(saved, relocating: true)
        try await preview(review)
        review.target = path("nonexistent")
        #expect(!review.canSubmit && review.mapping == nil)
        await review.preview()
        #expect(review.problem != nil && review.mapping == nil)
        review.target = target
        await review.preview()
        #expect(review.canSubmit && review.problem == nil)
        review.source = other
        #expect(review.mapping == nil && !review.canSubmit)
        await review.preview()
        #expect(review.mapping?.rows.allSatisfy { $0.assessment == .outsideSource } == true && !review.canSubmit)
        review.choose(.original, for: source)
        await review.replace(source + "/docs", with: path("missing"))
        #expect(!review.canSubmit && review.problem != nil)
        await review.replace(source + "/docs", with: target + "/docs")
        #expect(review.canSubmit && review.problem == nil)
        review.cancel()
        #expect(review.cancelled && !review.canCheck && !review.canSubmit)
        await #expect(throws: Mapping.Problem.incomplete) { try await review.commit() }
        #expect(store.load() == original && review.coordinator.snapshot == original)
    }

    @Test func relocateTouchesOnlyTheSourceRecordPreservingOrder() async throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let after = folders([other])
        _ = try store.replace([saved, after], reviewing: store.load())
        let review = try openReview(saved, relocating: true)
        try await preview(review)
        #expect(review.canSubmit && !review.temporary)
        let relocated = try await review.commit()
        #expect(relocated.id == saved.id && relocated.name == saved.name)
        #expect(relocated.panes.map(\.id) == saved.panes.map(\.id))
        #expect(relocated.startPaths == [target, target + "/docs"])
        #expect(store.load().records == [relocated, after] && review.coordinator.snapshot == store.load())
    }

    @Test(arguments: [true, false])
    func concurrentWriterInvalidatesPreviewEvenForTemporaryOpen(temporary: Bool) async throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let original = try store.replace([saved], reviewing: store.load())
        let review = try openReview(saved, relocating: !temporary)
        try await preview(review)
        var changed = saved
        changed.name = "Renamed"
        let successor = try store.replace([changed], reviewing: original)
        await #expect(throws: WorkspaceStore.Failure.stale) { try await review.commit() }
        #expect(store.load() == successor && review.coordinator.snapshot == original)
    }

    @Test func changesDuringTheFinalScanCannotLaunchAStaleTemporaryCopy() async throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let before = try store.replace([saved], reviewing: store.load())
        let reads = Mutex(0)
        var external = store
        let load = external.read
        external.read = { url, size in
            let number = reads.withLock { counter in
                counter += 1
                return counter
            }
            return number == 1 ? try load(url, size) : nil
        }
        let form = try openReview(saved, store: external)
        try await preview(form)
        await #expect(throws: WorkspaceStore.Failure.stale) { try await form.commit() }
        #expect(reads.withLock { $0 } == 2)
        form.explain(WorkspaceStore.Failure.stale)
        #expect(form.stale && !form.canCheck && !form.canSubmit && form.problem != nil)
        form.explain(Mapping.Problem.timedOut)
        #expect(form.problem == L10n.text("workspace.timeout"))
        form.explain(Mapping.Problem.unavailableTarget)
        #expect(form.problem == L10n.text("workspace.unavailableTarget"))
        #expect(store.load() == before)
    }

    @Test func diskFullAndChangedTargetAtCommitPreservePriorBytes() async throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let original = try store.replace([saved], reviewing: store.load())
        let bytes = try PrivateFile.read(store.fileURL)
        var failing = store
        failing.prepare = { _ in ENOSPC }
        let review = try openReview(saved, relocating: true, store: failing)
        try await preview(review)
        await #expect(throws: WorkspaceStore.Failure.writeFailed) { try await review.commit() }
        #expect(try PrivateFile.read(store.fileURL) == bytes)
        #expect(review.coordinator.snapshot == original && review.canSubmit)
        let leaf = target + "/docs"
        let replacement = other
        var changing = store
        changing.prepare = { _ in
            guard rename(leaf, leaf + "-old") == 0, symlink(replacement, leaf) == 0 else { return errno }
            return 0
        }
        let second = try openReview(saved, relocating: true, store: changing)
        try await preview(second)
        await #expect(throws: WorkspaceStore.Failure.stale) { try await second.commit() }
        #expect(try PrivateFile.read(store.fileURL) == bytes)
        #expect(second.coordinator.snapshot == original && !second.submitting)
    }
}
