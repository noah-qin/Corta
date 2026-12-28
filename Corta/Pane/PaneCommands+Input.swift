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
import CortaTerminal

extension PaneCommands {
    // MARK: - Pinch, paste, drops, Services and Look Up

    func installNativeIntegrations(on view: TerminalView) {
        view.onMagnify = { [weak self] magnification in
            self?.magnify(by: magnification)
        }
        view.onMagnifyEnded = { [weak self] in
            self?.endMagnification()
        }
        view.onPaste = { [weak self] in
            self?.pasteFromClipboard()
        }
        view.onCycleTab = { [weak view] step in
            guard let controller = view?.window?.windowController as? TerminalWindowController,
                controller.tabs.count > 1
            else { return false }
            controller.selectAdjacentTab(offset: step)
            return true
        }
        view.onFileDrop = { [weak self] pasteboard in
            self?.receiveFileDrop(pasteboard) ?? false
        }
        view.onLookUp = { [weak self] point in
            self?.wordForLookUp(at: point)
        }
        view.canProvideServicesSelection = { [weak self] in
            self?.selectionForServices() != nil
        }
        view.onServicesSelection = { [weak self] in
            guard let (grid, range) = self?.selectionForServices() else { return nil }
            let text = Selection.text(of: range, in: grid)
            return text.isEmpty ? nil : text
        }
        view.onServicesInsert = { [weak self] text in
            self?.insertAsPaste(text)
        }
    }

    /// One reception per pane, the newest: two would fill their paths with
    /// nothing between them, and a stalled provider must not hold the pane
    /// until its deadline. A drop that cannot start replaces nothing.
    func receiveFileDrop(_ pasteboard: NSPasteboard) -> Bool {
        guard let context = dropInputContext else {
            host?.terminalView?.showToast(L10n.text("drop.targetChanged"), kind: .warning)
            return false
        }
        let request = FileDropRequest.start(pasteboard) { [weak self] result in
            guard let self else { FileDropStorage.remove(result.directory); return }
            self.fileDropRequest = nil
            self.completeFileDrop(result, context: context)
        }
        guard let request else {
            let notice = fileDropRequest == nil ? "drop.failed" : "drop.notStarted"
            host?.terminalView?.showToast(L10n.text(notice), kind: .warning)
            return false
        }
        if let earlier = fileDropRequest {
            earlier.cancel()
            host?.terminalView?.showToast(L10n.text("drop.replaced"), kind: .warning)
        }
        fileDropRequest = request
        return true
    }

    func completeFileDrop(_ result: FileDropRequest.Result, context: FileDropInputContext) {
        guard context == self.dropInputContext else {
            FileDropStorage.remove(result.directory)
            self.host?.terminalView?.showToast(L10n.text("drop.targetChanged"), kind: .warning)
            return
        }
        if let notice = result.notice { self.host?.terminalView?.showToast(notice, kind: .warning) }
        let text = Self.quotedDropText(result.urls.map(\.path))
        guard !text.isEmpty else { FileDropStorage.remove(result.directory); return }
        if let directory = result.directory { droppedCopies.insert(directory) }
        insertAsPaste(text, validate: { [weak self] in
            guard context == self?.dropInputContext else {
                self?.host?.terminalView?.showToast(L10n.text("drop.targetChanged"), kind: .warning)
                return false
            }
            return true
        }, onDiscard: { [weak self] in
            // remove also unpins. A close during the warning may already
            // have taken ownership of cleanup.
            guard let directory = result.directory else { return }
            guard self?.droppedCopies.remove(directory) != nil else { return }
            FileDropStorage.remove(directory)
        }, onSent: {
            // Pinned until now: Clean Now must not take the copies out from
            // under a warning that is still asking whether to name them.
            if let directory = result.directory { FileDropStorage.release(directory) }
        })
    }

    var dropInputContext: FileDropInputContext? {
        guard let session = host?.session, let group = session.pty.foregroundProcessGroup else { return nil }
        return FileDropInputContext(session: session.id, foregroundGroup: group)
    }

    /// One space-separated, quoted run. Each path is sanitised first (a name
    /// can hold ESC or a newline); an emptied path is dropped.
    static func quotedDropText(_ paths: [String]) -> String {
        paths.map { Paste.sanitized($0) }
            .filter { !$0.isEmpty }
            .map(Self.shellQuoted)
            .joined(separator: " ")
    }

    /// Single-quoted for any shell the pane may be running. Filenames can
    /// carry `;`, backticks or `$(…)`, and this text goes to a shell, so
    /// quoting makes the printable remainder inert (controls are already
    /// gone). Not POSIX's `'\''`: inside fish's single quotes `\'` and `\\`
    /// are escapes, so `x\'; cmd; \'` broke out and ran `cmd`. `'` and `\`
    /// are each written double-quoted between single-quoted runs — `"'"` and
    /// `"\\"` read the same in sh, bash, zsh and fish.
    ///
    /// The walk is by scalar, not `Character`: a shell reads bytes, and `'`
    /// followed by a combining mark (U+0301, a ZWJ) is one grapheme cluster
    /// that compares unequal to `"'"` — matched by `Character`, its quote went
    /// out raw and closed the run.
    static func shellQuoted(_ path: String) -> String {
        // A deliberately narrow set may go unquoted.
        let safe = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-/@:+")
        if !path.isEmpty, path.unicodeScalars.allSatisfy({ safe.contains($0) }) { return path }
        var quoted = String.UnicodeScalarView()
        quoted.append("'")
        for scalar in path.unicodeScalars {
            switch scalar {
            case "'": quoted.append(contentsOf: #"'"'"'"#.unicodeScalars)
            case "\\": quoted.append(contentsOf: #"'"\\"'"#.unicodeScalars)
            default: quoted.append(scalar)
            }
        }
        quoted.append("'")
        return String(quoted)
    }

    enum PasteRejection {
        case tooLarge
        case backpressured
        case discarded
    }

    /// One paste on its way from the pasteboard to its original session.
    struct PasteDelivery {
        let session: TerminalSession
        /// Read once, with the risks. Output can change the mode before the
        /// bytes go; `deliver` asks again rather than sending unmarked newlines.
        let bracketed: Bool
        let warns: Bool
        let validate: (() -> Bool)?
        let onRejection: (PasteRejection) -> Void
        /// The whole paste entered the queue. The child may never read it.
        let onSent: (() -> Void)?
        var protectedTarget: ServerEnvironments.Destination?
        var protectedContext: FileDropInputContext?
    }

    /// Two unverified SSH jobs can have the same label in one session.
    /// Consent stays with the foreground group that requested the paste.
    private func sameDestination(_ delivery: PasteDelivery) -> Bool {
        guard delivery.protectedTarget == host?.protectedDestination else { return false }
        guard delivery.protectedTarget != nil else { return true }
        guard let original = delivery.protectedContext else { return false }
        return original == dropInputContext
    }

    /// Drops and Services go down the ⌘V path (`SECURITY.md` §2.3): C0
    /// stripped, bracketed paste when asked, and the configured risk warning
    /// — service text and filenames can hold newlines or concealed scalars.
    ///
    /// Too large is refused before any of it is walked. Small text is judged
    /// here, keeping its place among the keystrokes around it; larger text off
    /// the main thread, where a newer paste replaces it.
    func insertAsPaste(
        _ text: String, validate: (() -> Bool)? = nil, onDiscard: (() -> Void)? = nil, onSent: (() -> Void)? = nil
    ) {
        insertAsPaste(text, validate: validate, onRejection: { [weak self] reason in
            switch reason {
            case .tooLarge:
                self?.host?.terminalView?.showToast(L10n.text("toast.pasteTooLarge"), kind: .warning)
            case .backpressured:
                self?.host?.terminalView?.showToast(L10n.text("toast.pasteStopped"), kind: .warning)
            case .discarded:
                break
            }
            onDiscard?()
        }, onSent: onSent)
    }

    /// A caller retaining the original text supplies its own recovery notice.
    func insertAsPaste(
        _ text: String, validate: (() -> Bool)?, onRejection: @escaping (PasteRejection) -> Void,
        onSent: (() -> Void)? = nil
    ) {
        cancelPasteScan()
        guard validate?() != false, let session = host?.session, !session.isStopped else {
            onRejection(.discarded)
            return
        }
        // UTF-16 first: O(1) on the pasteboard's bridged string, and never more
        // than the UTF-8 count it stands in for.
        let utf16Count = text.utf16.count
        guard utf16Count <= Paste.maximumBytes else {
            onRejection(.tooLarge)
            return
        }
        let target = host?.protectedDestination
        let policy = target == nil ? ConfigurationStore.shared.configuration.pasteWarning : .always
        let delivery = PasteDelivery(
            session: session, bracketed: session.isBracketedPasteEnabled,
            warns: target != nil || (!suppressPasteWarnings && policy != .off),
            validate: validate, onRejection: onRejection, onSent: onSent, protectedTarget: target,
            protectedContext: target == nil ? nil : dropInputContext)
        // UTF-8 is at most three bytes per UTF-16 unit, so this bound keeps
        // the synchronous walk under the scan limit. A larger paste counts
        // its UTF-8 off the main thread.
        if utf16Count <= Paste.synchronousScanLimit / 3 {
            let risks =
                delivery.warns
                ? Paste.warningRisks(in: text, bracketedPasteEnabled: delivery.bracketed, policy: policy) : []
            decide(Paste.sanitized(text), risks: risks, delivery: delivery)
            return
        }
        scanPaste(text, policy: policy, delivery: delivery)
    }

    /// The scan off the main thread. Nothing comes back of one this has since
    /// replaced, and what does come back is checked against its session again.
    private func scanPaste(_ text: String, policy: Configuration.PasteWarning, delivery: PasteDelivery) {
        nextPasteScanID += 1
        let id = nextPasteScanID
        let (warns, bracketed) = (delivery.warns, delivery.bracketed)
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard text.utf8.count <= Paste.maximumBytes else {
                await self?.rejectOversizedPasteScan(id, delivery: delivery)
                return
            }
            guard !Task.isCancelled else { return }
            let sanitized = Paste.sanitized(text)
            let risks =
                warns
                ? Paste.warningRisks(
                    in: text, bracketedPasteEnabled: bracketed, policy: policy,
                    shouldStop: { Task.isCancelled }) : []
            guard !Task.isCancelled else { return }
            let chunks = Paste.PreparedChunks(
                bracketed: bracketed,
                chunks: Paste.chunks(for: sanitized, bracketedPasteEnabled: bracketed))
            await self?.finishPasteScan(id, sanitized: sanitized, risks: risks, delivery: delivery, chunks: chunks)
        }
        pasteScan = PasteScan(id: id, task: task, onDiscard: { delivery.onRejection(.discarded) })
        // Silence for a moment, then an explanation of what is taking so long.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.pasteScanNoticeDelay, clock: .suspending)
            guard let self, self.pasteScan?.id == id else { return }
            self.host?.terminalView?.showToast(L10n.text("toast.pasteChecking"))
        }
    }

    private func rejectOversizedPasteScan(_ id: Int, delivery: PasteDelivery) {
        guard pasteScan?.id == id else { return }
        pasteScan = nil
        delivery.onRejection(host?.session === delivery.session ? .tooLarge : .discarded)
    }

    private func finishPasteScan(
        _ id: Int, sanitized: String, risks: [Paste.PasteRisk], delivery: PasteDelivery,
        chunks: Paste.PreparedChunks
    ) {
        guard pasteScan?.id == id else { return }
        pasteScan = nil
        decide(sanitized, risks: risks, delivery: delivery, chunks: chunks)
    }

    /// A scan still running gives way: its text is not sent, and whoever asked
    /// for it hears so.
    func cancelPasteScan() {
        guard let scan = pasteScan else { return }
        pasteScan = nil
        scan.task.cancel()
        scan.onDiscard?()
    }

    /// Sends the text, or asks first when it has risks to name.
    private func decide(
        _ sanitized: String, risks: [Paste.PasteRisk], delivery: PasteDelivery,
        chunks: Paste.PreparedChunks? = nil
    ) {
        guard !sanitized.isEmpty else { delivery.onRejection(.discarded); return }
        guard sameDestination(delivery) else { delivery.onRejection(.discarded); return }
        let challenge = delivery.protectedTarget?.challenge
        guard challenge != nil || !risks.isEmpty, let host else {
            deliver(sanitized, risks: risks, delivery: delivery, chunks: chunks)
            return
        }
        if let answer = pasteWarningAnswer {
            guard answer(risks) else { delivery.onRejection(.discarded); return }
            deliver(sanitized, risks: risks, delivery: delivery, chunks: chunks)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = challenge ?? L10n.text("paste.warning.title")
        alert.informativeText = risks.map { L10n.text($0.localizationKey) }.joined(separator: "\n")
        if challenge == nil {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L10n.text("paste.warning.suppress")
        }
        let paste = alert.addButton(withTitle: L10n.text("common.paste"))
        let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
        // The app language can differ from the system's Cancel title.
        cancel.keyEquivalent = "\u{1B}"
        alert.accessoryView = Self.pastePreview(sanitized, cancel: cancel)
        if challenge != nil {
            paste.hasDestructiveAction = true
            alert.requireExplicitChoice(cancel: cancel)
        }
        alert.present(for: host.view.window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { delivery.onRejection(.discarded); return }
            if alert.suppressionButton?.state == .on { self.suppressPasteWarnings = true }
            self.deliver(sanitized, risks: risks, delivery: delivery, chunks: chunks)
        }
    }

    /// The last check before the bytes go. The pane may have closed, or been
    /// rebuilt with a new session. And `?2004` is the child's to change: text
    /// judged while it was on must not go unmarked, so a newline is asked
    /// about again.
    func deliver(
        _ sanitized: String, risks: [Paste.PasteRisk], delivery: PasteDelivery,
        chunks: Paste.PreparedChunks? = nil
    ) {
        guard let host, !host.didTeardown, host.session === delivery.session, !delivery.session.isStopped,
            sameDestination(delivery), delivery.validate?() != false
        else { delivery.onRejection(.discarded); return }
        let live = delivery.session.isBracketedPasteEnabled
        if delivery.warns, delivery.bracketed, !live, Paste.containsNewline(sanitized) {
            let judgedAgain = PasteDelivery(
                session: delivery.session, bracketed: false, warns: true, validate: delivery.validate,
                onRejection: delivery.onRejection, onSent: delivery.onSent,
                protectedTarget: delivery.protectedTarget, protectedContext: delivery.protectedContext)
            decide(
                sanitized, risks: risks.filter { $0 != .multiline } + [.multiline], delivery: judgedAgain,
                chunks: chunks)
            return
        }
        let bracketed = delivery.warns ? delivery.bracketed : live
        let prepared = chunks?.bracketed == bracketed ? chunks?.chunks : nil
        switch sendPaste(sanitized, bracketed: bracketed, chunks: prepared, to: delivery.session) {
        case .accepted:
            (host as? TerminalPaneViewController)?.updateReaderPriority(input: true)
            host.pointer.returnToBottomOnInput()
            host.terminalView?.noteUserInput()
            delivery.onSent?()
        case .backpressured:
            delivery.onRejection(.backpressured)
        case .stopped, .failed:
            delivery.onRejection(.discarded)
        }
    }

    /// The text about to be pasted, its concealed scalars made visible, in a
    /// rounded scrolling box for the warning's accessory view.
    static func pastePreview(_ text: String, cancel: NSButton? = nil) -> NSBox {
        let preview = PastePreviewTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 160))
        preview.cancelButton = cancel
        preview.isEditable = false
        preview.drawsBackground = false
        preview.textColor = .labelColor
        preview.textContainerInset = NSSize(width: 12, height: 10)
        preview.isVerticallyResizable = true
        preview.isHorizontallyResizable = false
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        preview.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        let scroll = PastePreviewScrollView(frame: preview.frame)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = preview
        // Let AppKit resolve semantic colours for the sheet's appearance.
        // The transparent document and clip view keep the rounded surface
        // continuous while its text scrolls.
        let previewBox = NSBox(frame: scroll.frame)
        previewBox.boxType = .custom
        previewBox.titlePosition = .noTitle
        previewBox.contentViewMargins = .zero
        previewBox.cornerRadius = CortaDesign.Radius.control
        previewBox.borderWidth = 0.5
        previewBox.borderColor = .separatorColor
        previewBox.fillColor = .quaternaryLabelColor.withAlphaComponent(0.06)
        previewBox.wantsLayer = true
        previewBox.layer?.cornerRadius = CortaDesign.Radius.control
        previewBox.layer?.masksToBounds = true
        previewBox.contentView = scroll
        // Let the document grow only after the viewport has its fixed size.
        preview.string = Paste.visiblePreview(text)
        return previewBox
    }

    /// The selection's text, or nil when there is none or it is empty.
    func selectedText() -> String? {
        guard let (grid, range) = selectionSnapshot() else { return nil }
        let text = Selection.text(of: range, in: grid)
        return text.isEmpty ? nil : text
    }

    func selectionSnapshot() -> (Grid, SelectionRange)? {
        guard let host, host.selection != nil, let session = host.session else { return nil }
        let grid = session.snapshot()
        host.pointer.dropSelectionIfRewritten(in: grid)
        guard let selection = host.selection else { return nil }
        return (grid, host.pointer.selectionRange(for: selection, in: grid))
    }

    private func selectionForServices() -> (Grid, SelectionRange)? {
        guard let (grid, range) = selectionSnapshot() else { return nil }
        // AppKit requests Services text synchronously. Bound the work here;
        // Copy and Export can build a larger selection in the background.
        let rows = range.end.row - range.start.row
        let cells = rows * grid.columns + range.end.column - range.start.column + 1
        return cells <= 16_384 ? (grid, range) : nil
    }

    /// The word under a force touch, anchored at the cell's origin so the
    /// popover points at the word.
    func wordForLookUp(at point: CGPoint) -> (String, CGPoint)? {
        guard let host, let session = host.session, let terminalRenderer = host.terminalRenderer,
            let terminalView = host.terminalView
        else { return nil }
        let grid = session.snapshot()
        let metrics = terminalRenderer.pointMetrics
        let position = PanePointer.documentPosition(
            for: point, grid: grid, scrollOffset: host.scrollOffset,
            in: GridGeometry(viewHeight: terminalView.bounds.height, metrics: metrics, topInset: host.topInset))
        let range = Selection.range(at: position, unit: .word, in: grid)
        let text = Selection.text(of: range, in: grid)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let origin = CGPoint(
            x: TerminalLayout.insets.left + CGFloat(range.start.column) * metrics.cellWidth,
            y: point.y)
        return (text, origin)
    }

    // MARK: - Paste

    /// ⌘V: the one paste path drops and Services also take
    /// (`insertAsPaste`).
    func pasteFromClipboard() {
        guard let text = pasteboard.string(forType: .string) else { return }
        insertAsPaste(text)
    }

    /// Queues a sanitised paste whole, or not at all — admitted part-way, a
    /// backlog stopped it after `ESC[200~` and before `ESC[201~`, and the
    /// shell stayed in paste mode, taking every later Return as pasted text.
    /// Once queued, Ctrl-C may drop the rest (`TerminalView.onKeyBytes`);
    /// a paste the child started reading is then closed with `ESC[201~`.
    private func sendPaste(
        _ sanitized: String, bracketed: Bool, chunks: [[UInt8]]? = nil, to session: TerminalSession
    ) -> TerminalSession.WriteOutcome {
        session.write(
            paste: chunks ?? Paste.chunks(for: sanitized, bracketedPasteEnabled: bracketed),
            closing: Paste.closing(bracketedPasteEnabled: bracketed))
    }

    /// ⌘V, and the context menu.
    @objc func paste(_: Any?) {
        pasteFromClipboard()
    }

    /// ?2004: wrap pastes in `ESC[200~`…`ESC[201~`; content risks still warn.
    func bracketedPasteEnabled() -> Bool {
        host?.session?.isBracketedPasteEnabled ?? false
    }
}

/// A long document can move the clip view while the alert installs its
/// accessory. Position it once, leaving later layouts to the reader.
private final class PastePreviewScrollView: NSScrollView {
    private var positioned = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, !positioned { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard !positioned, window != nil, !contentView.bounds.isEmpty,
            let preview = documentView as? NSTextView else { return }
        positioned = true
        preview.setSelectedRange(NSRange(location: 0, length: 0))
        preview.scrollToBeginningOfDocument(nil)
    }
}

/// A kernel foreground-group sample and session identity, never a process name.
/// Missing samples fail closed; an unrelated new session cannot inherit a drop.
nonisolated struct FileDropInputContext: Equatable {
    /// `TerminalSession.id`, never reused: an address can be, by the session
    /// that replaced this one.
    let session: UUID
    let foregroundGroup: Int32
}
