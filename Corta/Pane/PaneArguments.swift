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

extension TerminalPaneViewController {
    var canReuseArgument: Bool {
        isOperable && !didTeardown && sessionEndedPanel == nil && !outputReviewPending && !keyboardCopy.isActive
            && terminalView?.hasMarkedText() == false && composer.textView?.hasMarkedText() != true
            && session?.isAlternateScreenActive == false
    }

    @objc func reuseArgument(_: Any?) {
        guard canReuseArgument, let session else { return }
        let grid = session.snapshot()
        scanOutput { RecentArguments.scan(in: grid) } completion: { pane, result in
            pane.reviewArguments(result)
        }
    }

    private func reviewArguments(_ result: RecentArguments.ScanResult) {
        guard canReuseArgument, let window = view.window, let session else { return }
        let entries = result.entries
        guard !entries.isEmpty else {
            let key = (result.hasOlderOutput || result.skippedLines) ? "arguments.emptyPartial" : "arguments.empty"
            terminalView?.showToast(L10n.text(key), kind: .warning)
            return
        }
        let scopeNote: String? = (result.hasOlderOutput || result.skippedLines || result.reachedLimit)
            ? L10n.text("arguments.partialScope") : nil
        let generation = taskNotifier.sessionGeneration
        let rows = entries.enumerated().map { index, entry in
            let argument = entry.argument
            return PaneReview.Row(id: index, group: argument.kind.title,
                                  summary: argument.value, preview: PaneCommands.shellQuoted(argument.value))
        }
        PaneReview.present(
            in: window, kind: .arguments, rows: rows, scopeNote: scopeNote
        ) { [weak self, weak session, weak window] choice in
            guard case let .use(index) = choice, let self, let session, let window else { return }
            let entry = entries[index]
            guard self.canReuseArgument, self.holdsWindowFocus, self.view.window === window,
                  self.session === session, generation == self.taskNotifier.sessionGeneration,
                  Selection.isUnchanged(entry.content, in: session.snapshot()),
                  self.composer.offerArgument(entry.argument.value)
            else {
                self.terminalView?.showToast(L10n.text("arguments.changed"), kind: .warning)
                return
            }
        }
    }
}

private extension RecentArguments.Kind {
    @MainActor
    var title: String {
        switch self {
        case .path: L10n.text("arguments.path")
        case .sha: L10n.text("arguments.sha")
        case .branch: L10n.text("arguments.branch")
        case .container: L10n.text("arguments.container")
        case .port: L10n.text("arguments.port")
        case .request: L10n.text("arguments.request")
        }
    }
}
