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

@MainActor
final class TerminalSettingsMigration {
    static let shared = TerminalSettingsMigration(store: .shared)
    static let didChange = Notification.Name("dev.noahqin.Corta.terminalSettingsMigrationDidChange")

    enum UndoResult: Equatable {
        case restored
        case unavailable
        case stale
        case writeFailed(String)
    }

    private struct Backup {
        let originalText: String
        let appliedText: String
        let revision: UInt64
    }

    private let store: ConfigurationStore
    private var backup: Backup?
    private var observers: [NSObjectProtocol] = []

    var canUndo: Bool {
        guard let backup else { return false }
        return store.textRevision == backup.revision && store.readError == nil
    }

    init(store: ConfigurationStore) {
        self.store = store
        observers.append(NotificationCenter.default.addObserver(
            forName: ConfigurationStore.textRevisionDidChange, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateIfRevisionChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: ConfigurationStore.writeStatusDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidateIfRevisionChanged()
                NotificationCenter.default.post(name: Self.didChange, object: self)
            }
        })
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func invalidateIfRevisionChanged() {
        guard let backup, store.textRevision != backup.revision else { return }
        self.backup = nil
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Keep only the previous Corta file in memory. The source may contain
    /// secrets and commands. Neither it nor any unsupported values are copied.
    func apply(_ preview: TerminalImport.Preview, to snapshot: ConfigurationStore.ImportSnapshot) -> Bool {
        applyResult(preview, to: snapshot) == .replaced
    }

    func applyResult(
        _ preview: TerminalImport.Preview, to snapshot: ConfigurationStore.ImportSnapshot
    ) -> ConfigurationStore.ReplaceResult? {
        guard !preview.changes.isEmpty else { return nil }
        let original = snapshot.text ?? ""
        let prefix = original.isEmpty || original.hasSuffix("\n") ? "" : "\n"
        let updated = original + prefix + "# Imported terminal settings\n"
            + preview.changes.joined(separator: "\n") + "\n"
        let result = store.replaceForImportResult(updated, expecting: snapshot.text)
        guard result == .replaced else { return result }
        backup = Backup(originalText: original, appliedText: updated, revision: store.textRevision)
        NotificationCenter.default.post(name: Self.didChange, object: self)
        return result
    }

    func undoResult() -> UndoResult {
        guard let backup else { return .unavailable }
        guard store.textRevision == backup.revision else {
            self.backup = nil
            NotificationCenter.default.post(name: Self.didChange, object: self)
            return .stale
        }
        switch store.replaceForImportResult(backup.originalText, expecting: backup.appliedText) {
        case .replaced:
            self.backup = nil
            NotificationCenter.default.post(name: Self.didChange, object: self)
            return .restored
        case .stale:
            self.backup = nil
            NotificationCenter.default.post(name: Self.didChange, object: self)
            return .stale
        case .writeFailed(let reason):
            NotificationCenter.default.post(name: Self.didChange, object: self)
            return .writeFailed(reason)
        }
    }

    func undo() -> Bool {
        undoResult() == .restored
    }
}

extension AppDelegate {
    @objc func importTerminalSettings(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.message = L10n.text("migration.chooseFile")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let window = NSApp.keyWindow
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                let palettes = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty")?
                    .appendingPathComponent("Contents/Resources/ghostty/themes", isDirectory: true)
                let sources = await Task.detached(priority: .userInitiated) {
                    try? TerminalImport.load(url, ghosttyPalettes: palettes)
                }.value
                guard let sources, let first = sources.first else {
                    Self.migrationNotice(L10n.text("migration.invalidFile"), window: window)
                    return
                }
                if sources.count == 1 {
                    Self.reviewImport(first, window: window)
                } else {
                    Self.chooseProfile(sources, window: window)
                }
            }
        }
    }

    private static func chooseProfile(_ sources: [TerminalImport], window: NSWindow?) {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        for (index, source) in sources.enumerated() { picker.addItem(withTitle: "\(index + 1) · \(source.label)") }
        picker.selectItem(at: 0)
        let alert = NSAlert()
        alert.messageText = L10n.text("migration.chooseProfile")
        alert.accessoryView = picker
        alert.addButton(withTitle: L10n.text("migration.preview"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.present(for: window) { response in
            guard response == .alertFirstButtonReturn, sources.indices.contains(picker.indexOfSelectedItem)
            else { return }
            reviewImport(sources[picker.indexOfSelectedItem], window: window)
        }
    }

    private static func reviewImport(_ source: TerminalImport, window: NSWindow?) {
        guard let snapshot = ConfigurationStore.shared.snapshotForImport() else {
            migrationNotice(L10n.text("migration.changed"), window: window)
            return
        }
        let preview = source.preview(in: snapshot.configuration) { AppDelegate.hasFixedMenuShortcut($0) }
        let alert = NSAlert()
        alert.messageText = L10n.text("migration.preview") + " · " + source.label
        alert.informativeText = L10n.text("migration.explain")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 450, height: 260)
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            text.string = preview.displayText
        }
        alert.accessoryView = scroll
        alert.addButton(withTitle: L10n.text("migration.apply")).isEnabled = !preview.changes.isEmpty
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.present(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            guard let result = TerminalSettingsMigration.shared.applyResult(preview, to: snapshot) else { return }
            let message = switch result {
            case .replaced: L10n.text("settings.importApplied")
            case .stale: L10n.text("settings.importStale")
            case .writeFailed(let reason): L10n.format("settings.importWriteFailed", reason)
            }
            migrationNotice(message, window: window)
        }
    }

    @objc func undoTerminalImport(_ sender: Any?) {
        let window = NSApp.keyWindow
        guard TerminalSettingsMigration.shared.canUndo else {
            Self.migrationNotice(L10n.text("migration.noUndo"), window: window)
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.text("migration.undoPrompt")
        alert.addButton(withTitle: TerminalCommand.undoTerminalImport.title)
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.present(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            switch TerminalSettingsMigration.shared.undoResult() {
            case .restored:
                Self.migrationNotice(L10n.text("settings.importRestored"), window: window)
            case .unavailable:
                Self.migrationNotice(L10n.text("migration.noUndo"), window: window)
            case .stale:
                Self.presentStaleUndoNotice(window: window) { self?.importTerminalSettings(nil) }
            case .writeFailed(let reason):
                Self.migrationNotice(L10n.format("migration.undoWriteFailed", reason), window: window)
            }
        }
    }

    private static func presentStaleUndoNotice(window: NSWindow?, reimport: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = L10n.text("migration.undoStale")
        alert.addButton(withTitle: L10n.text("migration.reimport"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.present(for: window) { response in
            ConfigurationStore.shared.reload()
            if response == .alertFirstButtonReturn { reimport() }
        }
    }

    private static func migrationNotice(_ message: String, window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = message
        alert.present(for: window) { _ in }
    }
}
