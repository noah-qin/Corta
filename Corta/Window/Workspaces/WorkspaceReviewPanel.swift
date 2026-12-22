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

extension WorkspaceCoordinator {
    /// The source is chosen by the invoking command, never by a row in
    /// the switcher or the window that becomes key while checking paths.
    @discardableResult
    func review(_ source: TerminalWindowController, mode: WorkspaceReview.Mode) -> WorkspaceReviewPanel? {
        guard let parent = source.window, parent.isVisible, parent.attachedSheet == nil,
            !source.isConfirmingWorkspaceClose else { return nil }
        guard let review = WorkspaceReview(source, mode: mode, coordinator: self) else {
            let alert = NSAlert()
            alert.messageText = L10n.text(snapshot.isWritable ? "workspace.cannotSave" : "workspace.readOnly")
            alert.present(for: parent) { _ in }
            return nil
        }
        let panel = WorkspaceReviewPanel(review: review, parent: parent)
        parent.beginSheet(panel) { [weak parent] response in
            panel.review.obsolete = true
            panel.review.directoryCheckTask?.cancel()
            guard response == .OK, let window = parent else { return }
            let message = L10n.text(mode == .update ? "workspace.updatedNotice" : "workspace.savedNotice")
            if let terminal = source.selectedTab?.split.focusedPane?.terminalView {
                terminal.showToast(message)
            } else {
                WorkspaceNotice.show(message, in: window)
            }
        }
        review.scheduleDirectoryCheck()
        return panel
    }
}

final class WorkspaceReviewPanel: NSPanel {
    let review: WorkspaceReview
    weak var nameField: NSTextField?
    private var isCommitting = false

    init(review: WorkspaceReview, parent: NSWindow) {
        self.review = review
        let available = parent.contentLayoutRect.size
        let screen = parent.screen?.visibleFrame.size ?? available
        let decisions = review.rows.filter(\.showInSummary).count
        let compact = review.mode == .update && review.removed.isEmpty && review.removedTabs.isEmpty
        let height = compact ? min(610, 260 + CGFloat(decisions) * 98) : 650
        let size = NSSize(width: min(compact ? 560 : 680, max(380, available.width - 12), screen.width),
                          height: min(height, max(370, available.height - 10), screen.height - 36))
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        identifier = .init("Corta.WorkspaceReview")
        title = review.heading
        let sheet = WorkspaceReviewSheet(
            review: review, fieldReady: { [weak self] field in self?.makeInitialField(field) },
            choose: { [weak self] index, kind in self?.chooseFolder(row: index, kind: kind) },
            focusStart: { [weak self] id in self?.focusStart(for: id) },
            cancel: { [weak self] in self?.dismissReview() }, save: { [weak self] in self?.save() })
        let host = NSHostingController(rootView: sheet)
        host.sizingOptions = []
        contentViewController = host
        setContentSize(size)
    }

    private func makeInitialField(_ field: NSTextField) {
        nameField = field
        initialFirstResponder = field
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field, field.window === self, self.sheetParent != nil else { return }
            self.makeFirstResponder(field)
            field.selectText(nil)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if popUpMenuIsOpen { return super.sendEvent(event) }
        if handleReturn(event) { return }
        if event.type == .keyDown, event.keyCode == 48,
            event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
            attachedSheet == nil, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            let backwards = event.modifierFlags.contains(.shift)
            if let field = nameField, let editor = field.currentEditor(), firstResponder === editor {
                // The shared field editor has no next key view of its own.
                if backwards { selectKeyView(preceding: field) } else { selectKeyView(following: field) }
            } else if backwards {
                selectPreviousKeyView(nil)
            } else {
                selectNextKeyView(nil)
            }
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if popUpMenuIsOpen { return super.performKeyEquivalent(with: event) }
        if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
            if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            if event.isARepeat { return true }
        }
        return handleReturn(event) || super.performKeyEquivalent(with: event)
    }

    /// A pulled-down start menu owns Return and Tab until it closes.
    private var popUpMenuIsOpen: Bool {
        (firstResponder as? NSPopUpButton)?.cell?.isHighlighted == true
    }

    // Return can activate the default button while a start menu has
    // focus too. Its repeats must never reach the running terminal.
    private func handleReturn(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
            event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
            attachedSheet == nil, !popUpMenuIsOpen,
            (firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if !event.isARepeat {
            WorkspaceKeys.consumeUntilRelease(event)
            save()
        }
        return true
    }

    func dismissReview() {
        guard !review.isSaving, attachedSheet == nil else { return }
        makeFirstResponder(nil)
        review.obsolete = true
        review.directoryCheckTask?.cancel()
        sheetParent?.endSheet(self, returnCode: .cancel)
    }

    func save() {
        guard !isCommitting, review.canSave, attachedSheet == nil, sheetParent != nil,
            (firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        isCommitting = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isCommitting = false }
            guard self.review.canSave else { return }
            // Disabling a focused menu during a view update moves focus
            // recursively. Finish editing before the controls disable.
            if self.firstResponder is NSPopUpButton { self.makeFirstResponder(nil) }
            do {
                try await self.review.commit()
                self.sheetParent?.endSheet(self, returnCode: .OK)
            } catch {
                self.review.explain(error)
            }
        }
    }

    func focusStart(for id: UUID) {
        guard let label = review.rows.first(where: { $0.id == id })?.place.label,
            let root = contentView else { return }
        let menus = Self.popUpButtons(in: root)
        guard let menu = menus.first(where: {
            $0.cell?.accessibilityLabel()?.contains(label) == true
        }) else { return }
        makeFirstResponder(menu)
    }

    private static func popUpButtons(in view: NSView) -> [NSPopUpButton] {
        if let menu = view as? NSPopUpButton { return [menu] }
        return view.subviews.flatMap { popUpButtons(in: $0) }
    }

    private func chooseFolder(row: Int, kind: WorkspacePaneStart.Kind) {
        guard attachedSheet == nil, !review.isSaving, !review.obsolete else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: self) { [weak self] response in
            guard let self, response == .OK, let path = panel.url?.path,
                !self.review.obsolete, self.sheetParent != nil else { return }
            self.review.useFolder(path, row: row, kind: kind)
            self.review.directoryCheckTask?.cancel()
            self.review.directoryCheckTask = Task { [weak self] in
                await self?.review.checkDirectory(at: row)
            }
        }
    }
}

extension WorkspaceReview {
    var heading: String {
        switch mode {
        case .save: L10n.text("workspace.saveTitle")
        case .saveAs: L10n.text("workspace.saveAsTitle")
        case .update: L10n.format("workspace.updateTitle", original?.name ?? "")
        }
    }

    func useFolder(_ path: String, row: Int, kind: WorkspacePaneStart.Kind) {
        guard WorkspacePaneStart.validPath(path), rows.indices.contains(row) else {
            errorMessage = L10n.text("workspace.verifyAgain")
            return
        }
        switch kind {
        case .local, .chooseDirectory: rows[row].select(.localDirectory(path))
        case .remote: rows[row].select(.manualRemote(fallbackDirectory: path))
        case .preset: rows[row].select(.manualPreset(fallbackDirectory: path))
        }
    }
}

/// The field editor owns selection and marked text. Reflecting a draft
/// back to it during Mandarin composition would commit that draft early.
struct WorkspaceNameField: NSViewRepresentable {
    @Binding var text: String
    let fieldReady: (NSTextField) -> Void
    let save: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: WorkspaceNameField
        init(_ parent: WorkspaceNameField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        @objc func accept(_ field: NSTextField) {
            guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            parent.text = field.stringValue
            parent.save()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.accept(_:))
        field.cell?.sendsActionOnEndEditing = false
        field.lineBreakMode = .byTruncatingMiddle
        field.usesSingleLineMode = true
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.font = .systemFont(ofSize: 14)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel(L10n.text("workspace.name"))
        field.setAccessibilityIdentifier("workspace.name")
        fieldReady(field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    }
}
