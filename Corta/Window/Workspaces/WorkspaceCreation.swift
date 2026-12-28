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
import Observation
import SwiftUI

@MainActor
@Observable
final class WorkspaceCreationModel {
    let coordinator: WorkspaceCoordinator
    var library: WorkspaceStore.Snapshot
    var name: String = ""
    var folder: String = NSHomeDirectory()
    var openAfterCreating = true
    var isChecking = false
    var folderAvailable = true
    var isSaving = false
    var errorMessage: String?
    private var userEditedName = false
    @ObservationIgnored private var checkGeneration = 0
    @ObservationIgnored var checkTask: Task<Void, Never>?

    init(coordinator: WorkspaceCoordinator) {
        self.coordinator = coordinator
        self.library = coordinator.snapshot
    }

    var expandedFolder: String {
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return (trimmed as NSString).expandingTildeInPath
    }

    var normalizedName: String { Workspace.normalizedName(name) }

    var nameProblem: String? {
        let value = normalizedName
        guard !value.isEmpty else { return nil }
        guard Workspace.isPlainText(value), value.utf8.count <= 512 else {
            return L10n.text("workspace.invalidName")
        }
        return library.nameAvailable(value) ? nil : L10n.text("workspace.duplicateName")
    }

    var folderValid: Bool { WorkspacePaneStart.validPath(expandedFolder) }

    var canCreate: Bool {
        library.isWritable && !isSaving && !isChecking && !normalizedName.isEmpty
            && nameProblem == nil && folderValid && folderAvailable
    }

    func editName(_ value: String) {
        name = value
        userEditedName = !Workspace.normalizedName(value).isEmpty
        errorMessage = nil
    }

    func pickFolder(_ path: String) {
        folder = path
        errorMessage = nil
        if !userEditedName {
            let leaf = Workspace.normalizedName((path as NSString).lastPathComponent)
            let base = leaf.isEmpty || leaf == "/" ? L10n.text("workspace.defaultName") : leaf
            if library.nameAvailable(base) {
                name = base
            } else {
                var suffix = 2
                while !library.nameAvailable("\(base) \(suffix)") { suffix += 1 }
                name = "\(base) \(suffix)"
            }
        }
        scheduleFolderCheck()
    }

    func scheduleFolderCheck() {
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            await self?.checkFolder()
        }
    }

    func checkFolder() async {
        checkGeneration += 1
        let generation = checkGeneration
        let target = expandedFolder
        guard WorkspacePaneStart.validPath(target) else {
            folderAvailable = false
            isChecking = false
            return
        }
        isChecking = true
        defer { if generation == checkGeneration { isChecking = false } }
        let available = await WorkspaceReview.verifyAsync([target])
        guard generation == checkGeneration, !Task.isCancelled else { return }
        folderAvailable = available.contains(target)
    }

    func commit(windowSize: Workspace.Size = .init(width: 960, height: 600)) async throws -> Workspace {
        guard library.isWritable else { throw WorkspaceStore.Failure.unreadable }
        let cleanedName = normalizedName
        guard !cleanedName.isEmpty, Workspace.isPlainText(cleanedName), cleanedName.utf8.count <= 512 else {
            throw WorkspaceStore.Failure.invalid
        }
        guard library.nameAvailable(cleanedName) else { throw WorkspaceStore.Failure.duplicateName }
        let targetFolder = expandedFolder
        guard WorkspacePaneStart.validPath(targetFolder) else { throw WorkspaceReview.Problem.unavailable }
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        let available = await WorkspaceReview.verifyAsync([targetFolder])
        guard available.contains(targetFolder) else {
            folderAvailable = false
            throw WorkspaceReview.Problem.unavailable
        }
        let pane = WorkspacePane(isFocused: true, start: .localDirectory(targetFolder))
        let tab = WorkspaceTab(customTitle: nil, layout: .pane(pane))
        let record = try Workspace(
            id: UUID(), name: cleanedName, size: windowSize, tabs: [tab], selectedTabIndex: 0
        ).checked()
        do {
            try await coordinator.apply(.create(record), reviewing: library)
            return record
        } catch WorkspaceStore.Failure.stale {
            await coordinator.refreshFromDisk()
            library = coordinator.snapshot
            throw WorkspaceStore.Failure.stale
        }
    }

    func explain(_ error: Error) {
        switch error {
        case WorkspaceReview.Problem.unavailable:
            errorMessage = L10n.text("workspace.unavailableTarget")
        case WorkspaceStore.Failure.duplicateName:
            errorMessage = L10n.text("workspace.duplicateName")
        case WorkspaceStore.Failure.invalid:
            errorMessage = L10n.text("workspace.invalidName")
        case WorkspaceStore.Failure.tooLarge:
            errorMessage = L10n.text("workspace.cannotSave")
        case WorkspaceStore.Failure.stale:
            errorMessage = L10n.text("workspace.changed")
        default:
            errorMessage = L10n.text("workspace.writeFailed")
        }
    }
}

final class WorkspaceCreationPanel: NSPanel, NSWindowDelegate {
    let model: WorkspaceCreationModel
    weak var source: TerminalWindowController?
    weak var nameField: NSTextField?
    var didDismiss: (() -> Void)?
    private var dismissed = false
    private var isCommitting = false
    private var createdRecord: Workspace?

    init(model: WorkspaceCreationModel, source: TerminalWindowController?, parent: NSWindow?) {
        self.model = model
        self.source = source
        let size = NSSize(width: 480, height: 316)
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: parent == nil ? [.titled, .closable] : [.titled],
            backing: .buffered, defer: false)
        delegate = self
        isReleasedWhenClosed = false
        identifier = .init("Corta.NewWorkspace")
        title = L10n.text("workspace.newTitle")
        let canSaveLayoutAs = source?.workspaceID != nil
        let view = WorkspaceCreationSheet(
            model: model,
            canSaveLayoutAs: canSaveLayoutAs,
            fieldReady: { [weak self] field in self?.makeInitialField(field) },
            chooseFolder: { [weak self] in self?.chooseFolder() },
            saveLayoutAs: { [weak self] in self?.saveCurrentLayoutAs() },
            cancel: { [weak self] in self?.dismiss() },
            create: { [weak self] in self?.create() })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        contentViewController = host
        setContentSize(size)
    }

    func present(over parent: NSWindow?) {
        model.coordinator.suspendAutoSave()
        if let parent, parent.isVisible, parent.attachedSheet == nil {
            parent.beginSheet(self) { [weak self] _ in
                self?.finish(in: parent)
            }
        } else {
            center()
            makeKeyAndOrderFront(nil)
        }
        model.scheduleFolderCheck()
    }

    private func makeInitialField(_ field: NSTextField) {
        nameField = field
        initialFirstResponder = field
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field, field.window === self, !self.dismissed else { return }
            self.makeFirstResponder(field)
            field.selectText(nil)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if [36, 76, 53].contains(event.keyCode) {
            if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            if event.isARepeat { return true }
            if event.keyCode == 53, attachedSheet == nil {
                dismiss()
                return true
            }
            if event.keyCode != 53,
                event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                attachedSheet == nil {
                WorkspaceKeys.consumeUntilRelease(event)
                create()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func chooseFolder() {
        guard !model.isSaving, attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if model.folderValid {
            panel.directoryURL = URL(fileURLWithPath: model.expandedFolder, isDirectory: true)
        }
        panel.beginSheetModal(for: self) { [weak self] response in
            guard let self, response == .OK, let path = panel.url?.path, !self.dismissed else { return }
            self.model.pickFolder(path)
        }
    }

    private func saveCurrentLayoutAs() {
        guard !model.isSaving, attachedSheet == nil, let source else { return }
        let coordinator = model.coordinator
        dismiss()
        DispatchQueue.main.async {
            coordinator.review(source, mode: .saveAs)
        }
    }

    private func create() {
        guard !isCommitting, model.canCreate, attachedSheet == nil,
            (firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        isCommitting = true
        let size = (source?.window?.frame.size).map {
            Workspace.Size(width: Double($0.width), height: Double($0.height))
        } ?? Workspace.Size(width: 960, height: 600)
        Task { [weak self] in
            guard let self else { return }
            defer { self.isCommitting = false }
            do {
                let record = try await self.model.commit(windowSize: size)
                self.createdRecord = record
                self.dismiss()
            } catch {
                self.model.explain(error)
                if error as? WorkspaceStore.Failure == .stale {
                    await self.model.coordinator.refreshFromDisk()
                    self.model.library = self.model.coordinator.snapshot
                }
            }
        }
    }

    func dismiss() {
        guard !dismissed else { return }
        model.checkTask?.cancel()
        if let sheetParent {
            sheetParent.endSheet(self)
        } else {
            let parent = sheetParent
            orderOut(nil)
            finish(in: parent)
        }
    }

    private func finish(in parent: NSWindow?) {
        guard !dismissed else { return }
        dismissed = true
        model.coordinator.resumeAutoSave()
        model.checkTask?.cancel()
        let created = createdRecord
        createdRecord = nil
        didDismiss?()
        didDismiss = nil
        guard let created else { return }
        if model.openAfterCreating {
            model.coordinator.request(created.id)
        } else if let parent, parent.isVisible {
            WorkspaceNotice.show(L10n.text("workspace.savedNotice"), in: parent)
        }
    }

    func windowWillClose(_ notification: Notification) {
        finish(in: sheetParent)
    }
}

struct WorkspaceCreationSheet: View {
    @Bindable var model: WorkspaceCreationModel
    let canSaveLayoutAs: Bool
    let fieldReady: (NSTextField) -> Void
    let chooseFolder: () -> Void
    let saveLayoutAs: () -> Void
    let cancel: () -> Void
    let create: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: CortaDesign.Spacing.tight) {
                Text(L10n.text("workspace.newTitle")).font(.title3.weight(.semibold))
                Text(L10n.text("workspace.newSubtitle"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, CortaDesign.Spacing.compactSheet).padding(.top, 18).padding(.bottom, 14)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                if !model.library.isWritable {
                    Label(L10n.text("workspace.readOnly"), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("workspace.name")).font(.subheadline.weight(.medium))
                    WorkspaceNameField(
                        text: Binding(get: { model.name }, set: { model.editName($0) }),
                        fieldReady: { field in
                            field.placeholderString = L10n.text("workspace.namePlaceholder")
                            fieldReady(field)
                        },
                        save: create)
                    if let problem = model.nameProblem {
                        Text(problem).font(.caption).foregroundStyle(.red)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("workspace.startFolder")).font(.subheadline.weight(.medium))
                    HStack(spacing: CortaDesign.Spacing.item) {
                        TextField("", text: $model.folder)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                            .accessibilityLabel(L10n.text("workspace.startFolder"))
                            .accessibilityIdentifier("workspace.folder")
                            .onChange(of: model.folder) { _, _ in
                                model.errorMessage = nil
                                model.scheduleFolderCheck()
                            }
                        Button(L10n.text("workspace.chooseFolderAction"), action: chooseFolder)
                            .cortaSecondaryGlassButton()
                            .fixedSize()
                    }
                    if !model.folderValid || (!model.isChecking && !model.folderAvailable) {
                        Text(L10n.text("workspace.unavailableTarget"))
                            .font(.caption).foregroundStyle(.orange)
                    }
                }

                Toggle(L10n.text("workspace.openAfterCreate"), isOn: $model.openAfterCreating)
                    .toggleStyle(.checkbox)

                if let errorMessage = model.errorMessage {
                    Text(errorMessage).font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, CortaDesign.Spacing.compactSheet).padding(.vertical, CortaDesign.Spacing.section)

            Spacer(minLength: 0)
            Divider()

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    if canSaveLayoutAs {
                        Button(L10n.text("workspace.saveAsTitle"), action: saveLayoutAs)
                            .cortaSecondaryGlassButton()
                            .disabled(model.isSaving || !model.library.isWritable)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button(L10n.text("common.cancel"), action: cancel)
                        .cortaSecondaryGlassButton()
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.isSaving)
                    Button(L10n.text("workspace.newCreate"), action: create)
                        .cortaPrimaryGlassButton()
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canCreate)
                        .accessibilityIdentifier("workspace.create")
                }
            }
            .padding(.horizontal, CortaDesign.Spacing.compactSheet).padding(.vertical, CortaDesign.Spacing.row)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
