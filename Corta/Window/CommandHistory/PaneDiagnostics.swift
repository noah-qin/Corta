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

/// An historic command's launch directory is authoritative for relative
/// local paths. Remote launch directories aren't recorded, so only absolute
/// paths on the still-matching host have a safe editor destination.
nonisolated struct DiagnosticOrigin: Equatable {
    let record: CommandRecord
    let state: PaneRemoteState
    let currentHost: String?

    enum Destination {
        case local(String)
        case remote(PaneRemote.ResolvedReference)

        func title(for reference: FileReferenceDetection.Reference) -> String {
            let path = switch self {
            case .local(let path): path
            case .remote(let remote): "\(remote.host):\(remote.remotePath)"
            }
            return "\(path):\(reference.line)" + (reference.column.map { ":\($0)" } ?? "")
        }
    }

    func destination(for reference: FileReferenceDetection.Reference) -> Destination? {
        if state == .local {
            guard record.host == nil, let directory = record.workingDirectory, directory.hasPrefix("/"),
                  !reference.path.hasPrefix("~") || reference.path.hasPrefix("~/"),
                  let path = PanePointer.candidatePath(reference, directory: directory),
                  path == ProgramText.clean(path, limit: 4_096) else { return nil }
            return .local(path)
        }
        guard let host = record.host, currentHost == host, reference.path.hasPrefix("/"),
              let remote = PaneRemote.resolve(reference, state: state) else { return nil }
        return .remote(remote)
    }
}

extension TerminalPaneViewController {
    private nonisolated struct DiagnosticItem: Sendable {
        let entry: FailureDiagnostics.Entry
        let destination: DiagnosticOrigin.Destination?
    }

    func inspectDiagnostics(for target: RecentFailures.Target) {
        guard RecentFailures.source(self) == target.source,
              let source = session.resolveFailure(for: target.failure) else { return }
        let origin = DiagnosticOrigin(record: source.record, state: remote.state,
                                      currentHost: session.remoteContext?.host)
        scanOutput {
            let report = FailureDiagnostics(grid: source.grid, record: source.record)
            let items = report.entries.map { entry in
                DiagnosticItem(entry: entry, destination: entry.reference.flatMap(origin.destination(for:)))
            }
            return (items: items, isPartial: report.isPartial)
        } completion: { pane, result in
            pane.reviewDiagnostics(result.items, isPartial: result.isPartial, origin: origin, target: target)
        }
    }

    private func reviewDiagnostics(
        _ items: [DiagnosticItem], isPartial: Bool, origin: DiagnosticOrigin, target: RecentFailures.Target
    ) {
        guard let window = view.window,
              currentFailure(target, origin: origin, content: nil) else { return }
        let scopeNote = isPartial ? L10n.text("arguments.partialScope") : nil
        guard !items.isEmpty else {
            terminalView?.showToast(scopeNote ?? L10n.text("diagnostics.empty"), kind: .warning)
            return
        }
        let editor = ConfigurationStore.shared.configuration.openFileCommand
        let rows = items.enumerated().map { index, item in
            let entry = item.entry
            let destination = entry.reference.flatMap { item.destination?.title(for: $0) }
            return PaneReview.Row(id: index, group: entry.reference?.path ?? L10n.text("diagnostics.other"),
                                  summary: entry.summary, preview: entry.context, destination: destination)
        }
        PaneReview.present(
            in: window, kind: .diagnostics, rows: rows, scopeNote: scopeNote
        ) { [weak self, weak window] choice in
            guard let self, let window, self.view.window === window else { return }
            switch choice {
            case .use(let index):
                let entry = items[index].entry
                guard self.currentFailure(target, origin: origin, content: entry.content) else { return }
                let pasteboard = AppPasteboard.clipboard
                pasteboard.prepareForNewContents(with: .currentHostOnly)
                if pasteboard.setString(entry.context, forType: .string) {
                    self.terminalView?.showToast(L10n.text("toast.copied"))
                }
            case .agent(let index):
                let entry = items[index].entry
                self.commands.offerDiagnosticToAgent(entry, status: target.failure.status) { [weak self] in
                    self?.currentFailure(target, origin: origin, content: entry.content) == true
                }
            case .open(let index):
                self.openDiagnostic(items[index], target: target, origin: origin, editor: editor)
            }
        }
    }

    private func currentFailure(
        _ target: RecentFailures.Target, origin: DiagnosticOrigin, content: SelectionContent?
    ) -> Bool {
        guard holdsWindowFocus, RecentFailures.source(self) == target.source,
              let resolved = session.resolveFailure(for: target.failure), resolved.record == origin.record,
              content.map({ Selection.isUnchanged($0, in: resolved.grid) }) ?? true else {
            terminalView?.showToast(L10n.text("failure.expired"), kind: .warning)
            return false
        }
        return true
    }

    private func openDiagnostic(
        _ item: DiagnosticItem, target: RecentFailures.Target, origin: DiagnosticOrigin, editor: String
    ) {
        guard let reference = item.entry.reference, let destination = item.destination,
              currentFailure(target, origin: origin, content: item.entry.content),
              remote.state == origin.state, session.remoteContext?.host == origin.currentHost,
              ConfigurationStore.shared.configuration.openFileCommand == editor else { return }
        switch destination {
        case .remote(let file):
            remote.open(file)
        case .local(let path):
            guard !editor.isEmpty else {
                let settings = SettingsWindowController.shared
                settings.navigation.open(.control(.openFileCommand))
                settings.show(nil)
                return
            }
            pointer.fileProbe.probe(path) { [weak self] exists in
                guard let self, self.currentFailure(target, origin: origin, content: item.entry.content),
                      self.remote.state == .local, ConfigurationStore.shared.configuration.openFileCommand == editor
                else { return }
                guard exists else {
                    self.terminalView?.showToast(L10n.text("failure.expired"), kind: .warning)
                    return
                }
                self.pointer.open(.init(url: URL(fileURLWithPath: path), line: reference.line,
                                        column: reference.column, range: reference.range))
            }
        }
    }
}
