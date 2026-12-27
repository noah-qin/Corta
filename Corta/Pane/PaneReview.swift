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

/// A snapshot presented to one pane. Rows contain display strings only.
/// Completing the sheet hands back an index into that same snapshot, never
/// an index into a new scan or the pane that happens to be key by then.
struct PaneReview: View {
    struct Row: Identifiable {
        let id: Int
        let group: String
        let summary: String
        let preview: String
        var destination: String?
    }

    enum Choice: Equatable { case use(Int), open(Int), agent(Int) }

    enum Kind: Equatable { case diagnostics, arguments }

    let rows: [Row]
    let kind: Kind
    var scopeNote: String?
    private var note: String { L10n.text(kind == .diagnostics ? "diagnostics.note" : "arguments.note") }
    private var action: String { L10n.text(kind == .diagnostics ? "diagnostics.copy" : "arguments.add") }
    let choose: (Choice?) -> Void
    @State private var selection: Int?
    @State private var query = ""

    private var filtered: [Row] {
        guard !query.isEmpty else { return rows }
        return rows.filter {
            $0.group.localizedCaseInsensitiveContains(query)
                || $0.summary.localizedCaseInsensitiveContains(query)
        }
    }

    private var current: Row? { filtered.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L10n.text("search.placeholder"), text: $query)
                .accessibilityLabel(L10n.text("search.placeholder"))
                .textFieldStyle(.roundedBorder)
            results
            Text(verbatim: note).foregroundStyle(.secondary)
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: current?.preview ?? "")
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
            }
            .id(selection)
            .background(.quaternary, in: .rect(cornerRadius: CortaDesign.Radius.control))
            .frame(height: 90)
            if let destination = current?.destination {
                Text(verbatim: destination)
                    .font(.callout).lineLimit(3).truncationMode(.middle).help(destination)
            }
            controls
        }
        .padding(16)
        .onChange(of: query, initial: true) { _, _ in selection = filtered.first?.id }
    }

    private var results: some View {
        let visible = filtered
        let groups = Dictionary(grouping: visible, by: \.group)
        let names = groups.keys.sorted { (groups[$0]?.first?.id ?? 0) < (groups[$1]?.first?.id ?? 0) }
        return List(selection: $selection) {
            ForEach(names, id: \.self) { name in
                Section {
                    ForEach(groups[name] ?? []) { row in
                        Text(verbatim: row.summary)
                            .font(.system(.body, design: .monospaced))
                            .lineLimit(2).truncationMode(.middle)
                            .help(row.summary).tag(row.id)
                    }
                } header: {
                    Text(verbatim: name).textCase(nil).truncationMode(.middle).help(name)
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if visible.isEmpty {
                VStack(spacing: 8) {
                    Text(verbatim: L10n.text("search.noResults"))
                        .fontWeight(.medium)
                    if let scopeNote {
                        Text(verbatim: scopeNote)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if !query.isEmpty {
                        Button(L10n.text("settings.search.clear")) { query = "" }
                            .cortaSecondaryGlassButton()
                    }
                }
                .padding()
            }
        }
    }

    private var controls: some View {
        HStack {
            Button(L10n.text("common.cancel")) { choose(nil) }
                .cortaSecondaryGlassButton().keyboardShortcut(.cancelAction)
            Spacer()
            if kind == .diagnostics, let current {
                Button(L10n.text("diagnostics.agent")) { choose(.agent(current.id)) }
                    .cortaSecondaryGlassButton()
                    .accessibilityIdentifier("diagnostics.agent")
            }
            if let current, current.destination != nil {
                Button(L10n.text("diagnostics.open")) { choose(.open(current.id)) }
                    .cortaSecondaryGlassButton()
            }
            Button(action) {
                if let current { choose(.use(current.id)) }
            }
            .cortaPrimaryGlassButton()
            .keyboardShortcut(.defaultAction)
            .disabled(current == nil)
        }
    }

    static func present(
        in parent: NSWindow, kind: Kind, rows: [Row], scopeNote: String? = nil,
        completion: @escaping (Choice) -> Void
    ) {
        guard parent.attachedSheet == nil else { return }
        let screen = parent.screen?.visibleFrame.size ?? parent.frame.size
        let size = NSSize(width: min(660, screen.width), height: min(520, screen.height - 40))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = L10n.text(kind == .diagnostics ? "diagnostics.inspect" : "arguments.action")
        var result: Choice?
        let review = Self(rows: rows, kind: kind, scopeNote: scopeNote) { [weak panel] choice in
            guard let panel, let parent = panel.sheetParent,
                  !WorkspaceKeys.isComposing(panel.firstResponder) else { return }
            if let event = NSApp.currentEvent, event.type == .keyDown {
                guard !event.isARepeat else { return }
                WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            }
            result = choice
            parent.endSheet(panel, returnCode: choice == nil ? .cancel : .OK)
        }
        let content = NSHostingController(rootView: review)
        content.sizingOptions = []
        panel.contentViewController = content
        panel.setContentSize(size)
        parent.beginSheet(panel) { response in
            guard response == .OK, let result else { return }
            completion(result)
        }
    }
}

extension TerminalPaneViewController {
    /// Bound the number of live grid snapshots to one per pane. The sheet
    /// retains the bounded result, never the grid used by the worker.
    func scanOutput<Value: Sendable>(
        _ work: @escaping @Sendable () -> Value,
        completion: @escaping (TerminalPaneViewController, Value) -> Void
    ) {
        guard !outputReviewPending, let window = view.window, window.attachedSheet == nil,
              let session, holdsWindowFocus else { return }
        outputReviewPending = true
        let generation = taskNotifier.sessionGeneration
        Task { [weak self, weak window, weak session] in
            let result = await Task.detached(priority: .userInitiated, operation: work).value
            guard let self else { return }
            self.outputReviewPending = false
            guard self.holdsWindowFocus, !self.didTeardown, self.isOperable, self.sessionEndedPanel == nil,
                  let window, self.view.window === window, window.attachedSheet == nil,
                  let session, self.session === session, generation == self.taskNotifier.sessionGeneration
            else { return }
            completion(self, result)
        }
    }
}
