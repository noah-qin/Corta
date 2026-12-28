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
import Testing

@testable import Corta

@MainActor
struct V2ControlStateTests {
    @Test func segmentedTrackStrengthensOnlyForIncreasedContrast() {
        let standard = CortaGlassSegmentedControl<Int>.trackBorder(.standard)
        let increased = CortaGlassSegmentedControl<Int>.trackBorder(.increased)
        #expect(standard.width == 0.5 && standard.opacity == 0.08)
        #expect(increased.width == 1 && increased.opacity == 0.45)
    }

    @Test(arguments: [
        NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ])
    func onlyTintedGlassReleasesItsSelectionInkWhenInactive(_ name: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: name))
        appearance.performAsCurrentDrawingAppearance {
            guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB),
                  let title = CortaActionInk.appKitAccentInk.usingColorSpace(.sRGB) else {
                Issue.record("Cannot resolve control colors for \(name)")
                return
            }
            // Compare the same resolved accent across frameworks, including user overrides.
            let fill = Color(.sRGB, red: accent.redComponent, green: accent.greenComponent,
                             blue: accent.blueComponent)
            let glass = CortaActionInk(fill: fill, usesGlass: true)
            let solid = CortaActionInk(fill: fill)
            let unselected = CortaActionInk(fill: nil, fallback: .secondary, usesGlass: true)
            var environment = EnvironmentValues()
            let dark = name == .darkAqua || name == .accessibilityHighContrastDarkAqua
            environment.colorScheme = dark ? .dark : .light
            environment.appearsActive = true
            let active = glass.resolve(in: environment)
            #expect(active == .black || active == .white)
            let expectedTitle: NSColor = active == .black ? .black : .white
            #expect(title == expectedTitle.usingColorSpace(.sRGB))

            for isActive in [true, false, true] {
                environment.appearsActive = isActive
                #expect(glass.resolve(in: environment) == (isActive ? active : .primary))
                #expect(solid.resolve(in: environment) == active)
                #expect(unselected.resolve(in: environment) == .secondary)
            }
        }
    }

    @Test func changingGlassEmphasisPreservesTheDisabledRetryAndItsShortcut() throws {
        let failure = PaneFailureView(title: "Build", detail: "Unavailable", canRetry: true)
        let retry = try #require(failure.primaryAction as? CortaGlassButton)
        #expect(retry.isEnabled && retry.tintProminence == .primary)
        retry.isEnabled = false
        for primary in [false, true] {
            retry.applyCortaGlass(primary: primary)
            #expect(!retry.isEnabled)
            #expect(retry.title == L10n.text("failure.button.retry"))
            #expect(retry.keyEquivalent == "\r")
            #expect(retry.tintProminence == (primary ? .primary : .none))
        }
    }

    @Test func increasedContrastTakesPrecedenceOverTheOpaquePaletteBorder() {
        var flags = GlassAccessibility(reduceTransparency: false, increaseContrast: false)
        #expect(flags.panelBorder == nil)
        flags.reduceTransparency = true
        #expect(flags.panelBorder == .separatorColor)
        flags.increaseContrast = true
        #expect(flags.panelBorder == .labelColor)
        flags.reduceTransparency = false
        #expect(flags.panelBorder == .labelColor)
    }

    @Test func tabsAndPaneHeadersAcceptTheFirstClick() {
        let strip = TabStripView(frame: .zero)
        let tab = TabItemView(strip: strip)
        // The header can answer without loading a terminal view or starting a session.
        let pane = TerminalPaneViewController()
        #expect(strip.acceptsFirstMouse(for: nil))
        #expect(tab.acceptsFirstMouse(for: nil))
        #expect(pane.paneHeader.acceptsFirstMouse(for: nil))
        #expect(!pane.isViewLoaded)
    }

    @Test func tabSelectionChangesTheRadioValueAndRemovedTabsRejectPresses() throws {
        let strip = TabStripView(frame: .zero)
        let build = TabStripItem(id: "build", programs: [], name: "Build", context: "Lab", toolTip: "")
        let logs = TabStripItem(id: "logs", programs: [], name: "Logs", context: "", toolTip: "")
        strip.update(items: [build, logs], selectedIndex: 0)
        let first = try #require(strip.tabView(at: 0))
        let second = try #require(strip.tabView(at: 1))
        #expect(strip.accessibilityRole() == .tabGroup)
        #expect(strip.accessibilityLabel() == L10n.text("tabs.strip"))
        #expect(first.accessibilityRole() == .radioButton)
        #expect(first.accessibilityLabel() == "Build Lab")
        #expect(first.accessibilityValue() as? Bool == true)
        #expect(second.accessibilityValue() as? Bool == false)

        strip.update(items: [build, logs], selectedIndex: 1)
        #expect(first.accessibilityValue() as? Bool == false)
        #expect(second.accessibilityValue() as? Bool == true)
        #expect(second.accessibilityLabel() == "Logs")
        strip.update(items: [logs], selectedIndex: 0)
        #expect(!first.accessibilityPerformPress())
        #expect(strip.tabView(at: 0) === second)
        #expect(second.accessibilityValue() as? Bool == true)
    }

    @Test func settingsAndPaletteLeaveTabAndBacktabToTheFieldEditor() {
        let editor = NSTextView()
        let field = SettingsSearchTextField()
        let search = NSSearchField()
        var actions = [String]()
        let settings = SettingsSearchField(
            field: field, text: "font", edit: { actions.append($0) },
            move: { actions.append("settings \($0)") }, submit: { actions.append("open") }).makeCoordinator()
        let palette = CommandSearchField(
            text: .constant("build"), prompt: "Command", size: 13,
            move: { actions.append("palette \($0)") }, submit: { actions.append("run") },
            cancel: { actions.append("close") }).makeCoordinator()
        for key in [#selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:))] {
            #expect(!settings.control(field, textView: editor, doCommandBy: key))
            #expect(!palette.control(search, textView: editor, doCommandBy: key))
        }
        #expect(actions.isEmpty)
        let down = #selector(NSResponder.moveDown(_:))
        #expect(settings.control(field, textView: editor, doCommandBy: down))
        #expect(palette.control(search, textView: editor, doCommandBy: down))
        #expect(actions == ["settings 1", "palette 1"])
    }

    @Test func remoteTableSelectionGatesEditAndDownloadIndependently() {
        let model = SFTPBrowserModel(host: nil, startDirectory: nil)
        let owner = SFTPListingTable.Coordinator(model)
        owner.rows = [
            .init(name: "Lab", kind: .directory, size: nil, modified: nil, permissions: nil),
            .init(name: "notes.txt", kind: .file, size: 12, modified: nil, permissions: nil),
        ]
        model.publishListing(owner.rows)
        var edits = [String]()
        model.onEditFile = { edits.append($0.name) }
        let table = SFTPTableView()
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = true
        table.dataSource = owner
        table.reloadData()
        let change = Notification(name: NSTableView.selectionDidChangeNotification, object: table)
        func tryEdit(_ rows: IndexSet) {
            table.selectRowIndexes(rows, byExtendingSelection: false)
            owner.tableViewSelectionDidChange(change)
            model.requestEdit()
        }

        tryEdit([1])
        #expect(owner.single?.name == "notes.txt")
        #expect(model.canEditSelection && model.canDownloadSelection)
        #expect(edits == ["notes.txt"])
        tryEdit([0, 1])
        #expect(owner.single == nil)
        #expect(!model.canEditSelection && model.canDownloadSelection)
        tryEdit([0])
        #expect(owner.single?.name == "Lab")
        #expect(!model.canEditSelection && model.canDownloadSelection)
        tryEdit([])
        #expect(!model.canEditSelection && !model.canDownloadSelection)
        #expect(edits == ["notes.txt"])
        #expect(model.transfers.isEmpty)
    }

    private func paletteModel() -> CommandPaletteModel {
        CommandPaletteModel(agents: { [] }, canJumpToNextWaitingPane: { false }, paneMoveTargets: { [] })
    }

    @Test func paletteWithOnlyDisabledCommandsRejectsStaleActionsAndStaysSilent() throws {
        let model = paletteModel()
        model.isCommandAvailable = { $0 == .newWindow }
        model.reset()
        let previous = try #require(model.rows.first { $0.command == .newWindow && $0.selectable })
        model.isCommandAvailable = { _ in false }
        model.reset()
        let disabled = try #require(model.rows.first { $0.command == .newWindow })
        #expect(!disabled.selectable)
        #expect(model.selectedRowID == nil)
        var runs = [TerminalCommand]()
        model.onRun = { runs.append($0) }
        let view = CommandPaletteView(model: model)
        var announcements = [String]()
        view.moveSelection(by: 1) { announcements.append($0) }
        model.run(disabled)
        model.run(previous)
        model.runSelected()
        #expect(model.selectedRowID == nil)
        #expect(runs.isEmpty && announcements.isEmpty)
    }

    @Test func paletteAnnouncesTheWorkspaceRowAndOnlyWarnsWhenOpeningASavedLayout() {
        func item(_ name: String, action: WorkspaceItem.Action) -> WorkspaceItem {
            let paths = ["/fixtures/\(name)"]
            let record = WorkspaceDirectoryTests.workspace(name, paths: paths)
            return WorkspaceItem(record: record, action: action, owner: nil, subtitle: "Lab", paths: paths)
        }
        let current = item("Studio", action: .current)
        let saved = item("Studio Copy", action: .open)
        let model = paletteModel()
        model.workspacesChanged([current, saved])
        model.unavailable = [current.id, saved.id]
        model.query = current.record.name
        let view = CommandPaletteView(model: model)
        var names = [String]()
        view.moveSelection(by: 1) { names.append($0) }
        view.moveSelection(by: -1) { names.append($0) }
        let warning = L10n.text("workspace.checkFolder")
        let open = saved.label(unavailable: true)
        #expect(open.contains(saved.record.name) && open.contains(saved.subtitle))
        #expect(open.contains(saved.action.title))
        #expect(open.contains(saved.countLabel) && open.contains(warning))
        #expect(!current.label(unavailable: true).contains(warning))
        #expect(names == [open, current.label(unavailable: false)])
    }
}
