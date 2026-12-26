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

/// Snapshot the membership as well as the counts. A replacement tab with
/// the same title and a replacement window of the same size are different
/// merge decisions. No view or session is retained by the preview.
struct WorkspaceMerge: Equatable {
    enum Choice: Equatable { case cancel, ordinaryOnly, all }

    struct Member: Equatable {
        let window: ObjectIdentifier
        let workspace: UUID?
        let name: String
        let tabs: [ObjectIdentifier]

        init(_ controller: TerminalWindowController, index: Int) {
            window = ObjectIdentifier(controller)
            workspace = controller.workspaceID
            name = controller.workspaceName ?? L10n.format("workspace.ordinaryNumber", index + 1)
            tabs = controller.tabs.map(ObjectIdentifier.init)
        }
    }

    let receiver: Member
    let sources: [Member]
    let skipped: [Member]

    init?(receiver: TerminalWindowController, windows: [TerminalWindowController]) {
        guard !receiver.busyForMerge else { return nil }
        self.receiver = Member(receiver, index: 0)
        var moving = [Member]()
        var busy = [Member]()
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(receiver)]
        for (index, item) in windows.enumerated() where seen.insert(ObjectIdentifier(item)).inserted {
            guard item.isPrivate == receiver.isPrivate, !item.tabs.isEmpty, item.window != nil else { continue }
            let member = Member(item, index: index)
            if item.busyForMerge { busy.append(member) } else { moving.append(member) }
        }
        sources = moving
        skipped = busy
    }

    var choices: [Choice] {
        guard !sources.isEmpty else { return [.cancel] }
        if receiver.workspace != nil { return [.cancel, .all] }
        guard sources.contains(where: { $0.workspace != nil }) else { return [.all] }
        return sources.contains { $0.workspace == nil } ? [.ordinaryOnly, .cancel, .all] : [.cancel, .all]
    }

    var skippedMessage: String {
        L10n.format("workspace.skipped", Self.names(skipped))
    }

    private static func names(_ members: [Member]) -> String {
        ListFormatter.localizedString(byJoining: members.map { "“\($0.name)”" })
    }

    func alert(options: [Choice]) -> NSAlert {
        let alert = NSAlert()
        let shortName = WorkspaceAlert.inlineName(receiver.name)
        let destination = receiver.workspace == nil ? L10n.text("workspace.thisWindow") : "“\(shortName)”"
        let count = sources.reduce(0) { $0 + $1.tabs.count }
        alert.messageText = count == 1
            ? L10n.format("workspace.mergeSingleTitle", destination)
            : L10n.format("workspace.mergeTitle", count, destination)
        let closing = sources.filter { $0.workspace != nil }
        var notes = [String]()
        if options.first == .ordinaryOnly {
            let ordinary = sources.filter { $0.workspace == nil }.reduce(0) { $0 + $1.tabs.count }
            notes.append(ordinary == 1
                ? L10n.text("workspace.mergeOrdinarySingle")
                : L10n.format("workspace.mergeOrdinaryCount", ordinary))
        }
        var affected = [String]()
        if shortName != receiver.name { affected.append(L10n.text("workspace.name") + " · " + receiver.name) }
        if !closing.isEmpty { affected.append(L10n.format("workspace.mergeClosing", Self.names(closing))) }
        if !skipped.isEmpty { affected.append(skippedMessage) }
        let list = affected.joined(separator: "\n\n")
        if list.count > 220 || shortName != receiver.name {
            alert.accessoryView = WorkspaceAlert.list(list, label: L10n.text("workspace.savedLayouts"))
        } else if !list.isEmpty {
            notes.append(list)
        }
        notes.append(L10n.text(receiver.workspace == nil ? "workspace.mergeTasks" : "workspace.mergeBound"))
        alert.informativeText = notes.joined(separator: "\n\n")
        for option in options {
            switch option {
            case .cancel: alert.addButton(withTitle: L10n.text("common.cancel"))
            case .ordinaryOnly: alert.addButton(withTitle: L10n.text("workspace.ordinaryOnly"))
            case .all: alert.addButton(withTitle: L10n.text("menu.mergeAllWindows"))
            }
        }
        // AppKit gives a button titled Cancel the Escape equivalent.
        // Providing it first alone does not make it the Return default.
        if let recommended = alert.buttons.first {
            recommended.keyEquivalent = "\r"
            alert.window.defaultButtonCell = recommended.cell as? NSButtonCell
            alert.window.initialFirstResponder = recommended
        }
        return alert
    }
}

extension TerminalWindowController {
    var workspaceName: String? {
        workspaceID.flatMap { workspaceCoordinator?.snapshot[$0]?.name }
    }

    var busyForMerge: Bool {
        window == nil || window?.attachedSheet != nil || isConfirmingWorkspaceClose || tabs.isEmpty
    }

    func previewMerge(changed: Bool = false, windows: @escaping () -> [TerminalWindowController]) {
        guard let window, let plan = WorkspaceMerge(receiver: self, windows: windows()) else {
            NSSound.beep()
            return
        }
        guard !plan.sources.isEmpty else {
            if !plan.skipped.isEmpty { WorkspaceNotice.show(plan.skippedMessage, in: window) }
            return
        }
        if !changed && plan.choices == [.all] {
            _ = completeMerge(plan, choice: .all, windows: windows())
            if !plan.skipped.isEmpty { WorkspaceNotice.show(plan.skippedMessage, in: window) }
            return
        }
        let choices: [WorkspaceMerge.Choice] = plan.choices == [.all] ? [.cancel, .all] : plan.choices
        plan.alert(options: choices).present(for: window) { [weak self] response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard choices.indices.contains(index), choices[index] != .cancel else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.isVisible == true, !self.busyForMerge else { return }
                if !self.completeMerge(plan, choice: choices[index], windows: windows()) {
                    self.previewMerge(changed: true, windows: windows)
                }
            }
        }
    }

    @discardableResult
    func completeMerge(
        _ plan: WorkspaceMerge, choice: WorkspaceMerge.Choice, windows: [TerminalWindowController]
    ) -> Bool {
        guard choice != .cancel, plan.choices.contains(choice),
            WorkspaceMerge(receiver: self, windows: windows) == plan else { return false }
        let selected = plan.sources.filter { choice == .all || $0.workspace == nil }
        for member in selected {
            guard let source = windows.first(where: { ObjectIdentifier($0) == member.window }) else { continue }
            let tabs = source.releaseAllTabs()
            source.workspaceCoordinator?.detach(source)
            for tab in tabs { receive(tab, select: false) }
            source.window?.close()
        }
        refreshTabStrip()
        refreshWorkspaceCards()
        window?.makeKeyAndOrderFront(nil)
        AgentDirectory.refresh()
        return true
    }
}
