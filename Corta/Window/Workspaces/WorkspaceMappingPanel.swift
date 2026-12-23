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

struct WorkspaceMappingActions: View {
    let item: WorkspaceItem
    let readOnly: Bool
    let act: (WorkspaceBrowser.Intent) -> Void

    var body: some View {
        if !item.paths.isEmpty {
            Button(L10n.text("workspace.reuse")) { act(.reuse(item)) }.disabled(readOnly)
            Button(L10n.text("workspace.relocate")) { act(.relocate(item)) }.disabled(readOnly)
        }
    }
}

extension WorkspaceBrowser {
    func presentMapping(_ item: WorkspaceItem, relocating: Bool) {
        guard attachedSheet == nil, let review = WorkspaceMappingReview(
            item.record, coordinator: coordinator, relocating: relocating) else { refresh(); return }
        let panel = WorkspaceMappingPanel(review: review, parent: self)
        coordinator.suspendAutoSave()
        beginSheet(panel) { [weak self] _ in
            self?.coordinator.resumeAutoSave()
            guard let self, let saved = panel.result else { review.cancel(); return }
            if let temporary = panel.temporaryWindow {
                self.dismiss(restore: false)
                temporary.window?.makeKeyAndOrderFront(nil)
            } else {
                self.selection.inspecting = nil
                self.selection.search("")
                self.selection.highlight(saved.id)
                let key = relocating ? "workspace.updatedNotice" : "workspace.savedNotice"
                WorkspaceNotice.show(L10n.text(key), in: self)
            }
        }
    }
}

final class WorkspaceMappingPanel: NSPanel {
    enum Picker { case source, target, replacement(String) }

    let review: WorkspaceMappingReview
    private(set) var result: Workspace?
    private(set) var temporaryWindow: TerminalWindowController?

    init(review: WorkspaceMappingReview, parent: NSWindow) {
        self.review = review
        let available = parent.screen?.visibleFrame.size ?? NSSize(width: 800, height: 680)
        let size = NSSize(width: min(602, available.width - 28), height: min(478, available.height - 62))
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        identifier = .init("Corta.WorkspaceMapping")
        title = L10n.text(review.relocating ? "workspace.relocate" : "workspace.reuse")
        let sheet = WorkspaceMappingSheet(
            review: review, pick: { [weak self] in self?.pick($0) },
            close: { [weak self] in self?.cancel() }, accept: { [weak self] in self?.accept() })
        let host = NSHostingController(rootView: sheet)
        host.sizingOptions = []
        contentViewController = host
        setContentSize(size)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if [36, 76, 53].contains(event.keyCode) {
            if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            if event.isARepeat { return true }
            if event.keyCode != 53, (firstResponder as? NSTextView)?.isFieldEditor == true,
                event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) {
                WorkspaceKeys.consumeUntilRelease(event)
                accept()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    func cancel() {
        guard !review.submitting, attachedSheet == nil else { return }
        review.cancel()
        sheetParent?.endSheet(self, returnCode: .cancel)
    }

    func accept() {
        guard sheetParent != nil, attachedSheet == nil, !review.busy, !review.cancelled,
            (firstResponder as? NSTextView)?.hasMarkedText() != true,
            review.mapping == nil ? review.canCheck : review.canSubmit else { return }
        if let event = NSApp.currentEvent, event.type == .keyDown {
            WorkspaceKeys.consumeUntilRelease(event)
        }
        Task {
            guard self.sheetParent != nil, !self.review.busy else { return }
            if self.review.mapping == nil {
                await self.review.preview()
                return
            }
            do {
                let record = try await self.review.commit()
                guard let parent = self.sheetParent else { return }
                if self.review.temporary {
                    guard let app = NSApp.delegate as? AppDelegate, let screen = parent.screen ?? NSScreen.main
                    else { throw WorkspaceMapping.Problem.cannotFit }
                    self.temporaryWindow = try app.openTemporaryLayout(record, on: screen)
                }
                self.result = record
                parent.endSheet(self, returnCode: .OK)
            } catch {
                self.review.explain(error)
                if error as? WorkspaceStore.Failure == .stale {
                    await self.review.coordinator.refreshFromDisk()
                }
            }
        }
    }

    private func pick(_ choice: Picker) {
        guard !review.busy, attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = false
        picker.allowsMultipleSelection = false
        picker.beginSheetModal(for: self) { [weak self] response in
            guard response == .OK, let self, self.sheetParent != nil,
                let path = picker.url?.path else { return }
            switch choice {
            case .source: self.review.source = path
            case .target: self.review.target = path
            case .replacement(let id): Task { await self.review.replace(id, with: path) }
            }
        }
    }
}
