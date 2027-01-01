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
import Darwin
import QuartzCore
import Testing

@testable import Corta
import CortaTerminal

struct AgentPanePayloadTests {
    @Test(arguments: [false, true])
    func onlyGeneratedFieldsAreOptional(commandOutput: Bool) throws {
        let original = "[from log · host user · /home · $ run · exit 1]\ne\u{301} 👩🏽‍💻 ```"
        let payload = try #require(AgentPanePayload.make(
            text: original + "\u{1b}\u{009b}\u{202e}", paneName: "TITLE-A06", host: "HOST-A06",
            directory: "/DIR-A06", command: commandOutput ? "CMD-A06" : nil, exitStatus: commandOutput ? 97 : nil))
        let fields = "[from TITLE-A06 · host HOST-A06 · /DIR-A06" + (commandOutput ? " · $ CMD-A06 · exit 97]" : "]")
        let expected = "````\n" + original + "\n````"
        #expect(payload.text == fields + "\n" + expected)
        #expect(payload.fencedBody.utf8.elementsEqual(expected.utf8))
        for marker in ["TITLE-A06", "HOST-A06", "/DIR-A06", "CMD-A06", "exit 97"] {
            #expect(!payload.fencedBody.contains(marker))
        }
    }

    @Test func cleansEveryHeaderFieldAndBoundsCommand() throws {
        let command = "false\u{1B}\u{007F}\u{009B}\u{202E}\n\u{2028}" + String(repeating: "x", count: 10_000)
        let payload = try #require(AgentPanePayload.make(
            text: "wide 界\tcontinued\u{0000}\u{001B}\u{007F}\u{009B}\u{200B}\nnext",
            paneName: "log\u{2063}", host: "remote\u{001B}", directory: "/srv\u{007F}",
            command: command, exitStatus: 7))
        let header = try #require(payload.text.split(separator: "\n").first)
        let prefix = "[from log · host remote · /srv · $ "
        let suffix = " · exit 7]"
        #expect(header.hasPrefix(prefix + "false  "))
        #expect(header.hasSuffix(suffix))
        #expect(header.count - prefix.count - suffix.count <= 200)
        #expect(payload.text.hasSuffix("\n```\nwide 界\tcontinued\nnext\n```"))
        #expect(payload.text.unicodeScalars.allSatisfy {
            $0.value == 9 || $0.value == 10
                || ($0.value >= 32 && !(127...159).contains($0.value) && !ConcealingScalars.contains($0.value))
        })
        #expect(!payload.text.hasSuffix("\n"))
    }

    @Test func usesLongerFenceAndPlainSelectionHeader() throws {
        let payload = try #require(AgentPanePayload.make(
            text: "output:\n```\n界\n", paneName: "Log", host: nil, directory: nil,
            command: nil, exitStatus: nil))
        #expect(payload.text == "[from Log]\n````\noutput:\n```\n界\n````")
    }

    @Test func capsAtLineEndsWithExactOmissionCounts() throws {
        let line = "界" + String(repeating: "a", count: 96) + "\n"
        let text = String(repeating: line, count: 400)
        let payload = try #require(AgentPanePayload.make(
            text: text, paneName: "Log", host: nil, directory: nil, command: nil, exitStatus: nil))
        #expect(payload.text == "[from Log]\n```\n" + String(repeating: line, count: 81)
            + "[… 74 lines (7400 bytes) omitted …]\n" + String(repeating: line, count: 245) + "```")
    }

    @Test func aLineTooLongForEitherEndIsOmittedWhole() throws {
        let text = String(repeating: "界", count: 12_000)
        let payload = try #require(AgentPanePayload.make(
            text: text, paneName: "Log", host: nil, directory: nil, command: nil, exitStatus: nil))
        #expect(payload.text == "[from Log]\n```\n[… 1 line (36000 bytes) omitted …]\n```")
    }

    @Test func streamedRangeKeepsExactEndsAcrossBufferCompactions() throws {
        let row = "界" + String(repeating: "a", count: 96)
        var terminal = Terminal(rows: 8, columns: 100, scrollbackLimit: 2_000)
        terminal.feed(Array(String(repeating: row + "\r\n", count: 1_000).utf8))
        let grid = terminal.grid
        let range = SelectionRange(
            start: SelectionPoint(row: -grid.scrollback.count, column: 0),
            end: SelectionPoint(row: grid.rows - 2, column: 99))
        let payload = try #require(AgentPanePayload.make(
            range: range, in: grid, paneName: "Log", host: nil, directory: nil, command: nil, exitStatus: nil))
        #expect(payload.text == "[from Log]\n```\n" + String(repeating: row + "\n", count: 81)
            + "[… 674 lines (67400 bytes) omitted …]\n"
            + String(repeating: row + "\n", count: 244) + row + "\n```")
    }

    @Test func windowedSelectionMatchesTheFullTextPayload() throws {
        // The scrollback has to keep every fed row. A 2,000-row cap drops the
        // older lines and the remainder stays under the 32 KiB body limit.
        var terminal = Terminal(rows: 6, columns: 24, scrollbackLimit: 4_000)
        let head = "界" + String(repeating: "h", count: 12) + "  "
        let middle = "mid " + String(repeating: "m", count: 8)
        let tail = "tail " + String(repeating: "t", count: 8)
        var script = ""
        script += String(repeating: head + "\r\n", count: 40)
        script += String(repeating: middle + "\r\n", count: 2_800)
        script += String(repeating: "\r\n", count: 5)
        script += String(repeating: "w", count: 60) + "\r\n"
        script += String(repeating: tail + "\r\n", count: 40)
        terminal.feed(Array(script.utf8))
        let grid = terminal.grid
        let range = SelectionRange(
            start: SelectionPoint(row: -grid.scrollback.count, column: 0),
            end: SelectionPoint(row: grid.rows - 1, column: grid.columns - 1))
        let full = AgentPanePayload.make(
            text: Selection.text(of: range, in: grid), paneName: "Log", host: "h\n", directory: "/tmp",
            command: "build", exitStatus: 1)
        let windowed = AgentPanePayload.make(
            range: range, in: grid, paneName: "Log", host: "h\n", directory: "/tmp",
            command: "build", exitStatus: 1)
        #expect(windowed?.text == full?.text)
        #expect(windowed?.fencedBody == full?.fencedBody)
        #expect(windowed?.fencedBody.contains("[… ") == true)
        #expect(windowed?.fencedBody.contains("�") == false)
        #expect(windowed?.text.contains("[… ") == true)
    }

    @Test func terminalWrappedWideTextSurvives() throws {
        var terminal = Terminal(rows: 4, columns: 6, scrollbackLimit: 0)
        terminal.feed(Array("ab界cdmore".utf8))
        let grid = terminal.grid
        let range = SelectionRange(
            anchor: SelectionPoint(row: 0, column: 0), head: SelectionPoint(row: 1, column: 3))
        let payload = try #require(AgentPanePayload.make(
            range: range, in: grid, paneName: "Log", host: nil, directory: nil,
            command: nil, exitStatus: nil))
        #expect(payload.text.contains("ab界cdmore"))
    }
}

@MainActor
@Suite(.serialized)
struct AgentPaneTargetsTests {
    @Test func localSelectionUsesTheKernelNameWithoutNameResolution() throws {
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        var size = buffer.count
        try #require(sysctlbyname("kern.hostname", &buffer, &size, nil, 0) == 0)
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let name = try #require(String(validating: bytes, as: UTF8.self))
        #expect(PaneCommands.localSelectionHost() == (name.isEmpty ? nil : name))
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func privateAgentActionsRejectBeforePreparingOutput() throws {
        var preset = Preset(name: "Private source")
        preset.shell = "/bin/cat"
        let window = TerminalWindowController(setup: .init(isPrivate: true, preset: preset))
        defer {
            for tab in window.tabs { tab.split.teardown() }
            window.window?.close()
        }
        let source = try #require(window.selectedTab?.split.panes.first)
        let terminal = try #require(source.terminalView)
        try #require(source.isPrivate && source.isOperable)
        let original = terminal.toastLayer
        source.selectAll(nil)
        try #require(source.selection != nil)
        source.commands.sendSelectionToAgent(nil)
        source.commands.sendCommandOutputToAgent(for: nil)
        #expect(terminal.toastLayer === original)
        #expect(!source.composer.isOpen)
        #expect(source.composer.draft.isEmpty)
    }

    @Test func targetPickerDistinguishesDuplicateLabelsWithoutChangingPaneIDs() throws {
        let window = TerminalWindowController(setup: .init())
        defer {
            for tab in window.tabs { tab.split.teardown() }
            window.window?.close()
        }
        let first = try #require(window.selectedTab)
        let second = window.addTab(select: false)
        first.customTitle = "Build"
        second.customTitle = "Build"
        let left = try #require(first.split.panes.first)
        let right = try #require(second.split.panes.first)
        let hidden = TerminalPaneViewController(isPrivate: true)
        let targets = AgentPaneTargets.pickerTargets(for: [left, hidden, right])
        #expect(targets.map(\.id) == [left.taskNotifier.paneID, right.taskNotifier.paneID])
        #expect(targets.map(\.title) == [1, 2].map { index in
            "Build · " + L10n.format("workspace.tab", index) + " › " + L10n.format("workspace.pane", 1)
        })
        let single = AgentPaneTargets.pickerTargets(for: [hidden, left])
        #expect(single.first?.title == left.windowTitle.notificationTitle)
    }

    @Test func candidatesUseForegroundIdentityAcrossTabsOfOneWindow() throws {
        let window = TerminalWindowController(setup: .init())
        let other = TerminalWindowController(setup: .init())
        defer {
            for controller in [window, other] {
                for tab in controller.tabs { tab.split.teardown() }
                controller.window?.close()
            }
        }
        let source = try #require(window.selectedTab?.split.panes.first)
        let agent = try #require(window.addTab(select: false).split.panes.first)
        let shell = try #require(window.addTab(select: false).split.panes.first)
        let ssh = try #require(window.addTab(select: false).split.panes.first)
        let script = try #require(window.addTab(select: false).split.panes.first)
        var inspected: [TerminalPaneViewController] = []
        let candidates = AgentPaneTargets.candidates(in: window, excluding: source, configured: "ssh") { pane in
            inspected.append(pane)
            let member: ForegroundProgram.Member = switch pane {
            case shell: .init(name: "zsh")
            case ssh: .init(name: "ssh")
            case script: .init(name: "bash", entryPoint: "/tmp/claude")
            default: .init(name: "claude")
            }
            return .init(members: [member])
        }
        #expect(candidates == [agent])
        #expect(inspected == [agent, shell, ssh, script])
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func pendingReviewExpiresWhenSupersededOrSourceRebuilt() throws {
        var preset = Preset(name: "Review")
        preset.shell = "/bin/cat"
        let window = TerminalWindowController(setup: .init(preset: preset))
        defer {
            for tab in window.tabs { tab.split.teardown() }
            window.window?.close()
        }
        let source = try #require(window.selectedTab?.split.panes.first)
        let session = try #require(source.session)
        let commands = source.commands
        let generation = commands.largeTextTaskGeneration
        #expect(commands.hasAgentSource(in: window, sessionID: session.id, generation: generation))
        commands.largeTextTaskGeneration &+= 1
        #expect(!commands.hasAgentSource(in: window, sessionID: session.id, generation: generation))
        let next = commands.largeTextTaskGeneration
        source.rebuildPane(strictRespawn: false)
        let replacement = try #require(source.session)
        #expect(!commands.hasAgentSource(in: window, sessionID: session.id, generation: next))
        #expect(commands.hasAgentSource(in: window, sessionID: replacement.id, generation: next))
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func resolvingAnOfferReadsTheCurrentJobAndRejectsClosedPanes() throws {
        let window = TerminalWindowController(setup: .init())
        defer {
            for tab in window.tabs { tab.split.teardown() }
            window.window?.close()
        }
        let tab = window.addTab(select: false)
        let pane = try #require(tab.split.panes.first)
        let id = pane.taskNotifier.paneID
        let session = try #require(pane.session)
        let claude = ForegroundProgram(members: [.init(name: "claude")])
        let shell = ForegroundProgram(members: [.init(name: "zsh")])
        let live = AgentPaneTargets.resolve(id, sessionID: session.id, in: window, configured: "") { _ in claude }
        #expect(live === pane)
        #expect(AgentPaneTargets.resolve(id, sessionID: session.id, in: window, configured: "") { _ in shell } == nil)
        #expect(AgentPaneTargets.resolve(id, sessionID: UUID(), in: window, configured: "") { _ in claude } == nil)
        pane.rebuildPane(strictRespawn: false)
        let replacement = try #require(pane.session)
        #expect(replacement.id != session.id)
        #expect(AgentPaneTargets.resolve(id, sessionID: session.id, in: window, configured: "") { _ in claude } == nil)
        let current = AgentPaneTargets.resolve(
            id, sessionID: replacement.id, in: window, configured: "") { _ in claude }
        #expect(current === pane)
        window.closeTab(tab)
        let closed = AgentPaneTargets.resolve(
            id, sessionID: replacement.id, in: window, configured: "") { _ in claude }
        #expect(closed == nil)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func reportsMissingOutputAndMissingAgentInTheSource() throws {
        var preset = Preset(name: "No marks")
        preset.shell = "/bin/cat"
        let window = TerminalWindowController(setup: .init(preset: preset))
        defer {
            for tab in window.tabs { tab.split.teardown() }
            window.window?.close()
        }
        let source = try #require(window.selectedTab?.split.panes.first)
        let terminal = try #require(source.terminalView)
        func toast() -> String? {
            let label = terminal.toastLayer?.sublayers?.compactMap { $0 as? CATextLayer }.last
            return (label?.string as? NSAttributedString)?.string
        }

        source.commands.sendCommandOutputToAgent(nil)
        #expect(toast() == L10n.text("toast.noShellIntegration"))
        source.selectAll(nil)
        source.commands.sendSelectionToAgent(nil)
        #expect(toast() == L10n.text("toast.noAgentPane"))
        #expect(!source.composer.isOpen)
        #expect(source.composer.draft.isEmpty)
    }

    @Test func pickerFiltersNamesAndReturnsOnlyTheChosenPaneID() throws {
        let model = CommandPaletteModel()
        let one = CommandPaletteModel.AgentPaneTarget(id: UUID(), title: "First pane")
        let two = CommandPaletteModel.AgentPaneTarget(id: UUID(), title: "Second pane")
        var picked: UUID?
        model.onPickAgentPane = { picked = $0 }
        model.pickAgentPane([one, two])
        #expect(model.rows.filter(\.selectable).count == 2)
        model.query = "second"
        #expect(model.rows.filter(\.selectable) == [.agentPaneTarget(two)])
        model.runSelected()
        #expect(picked == two.id)
        model.clearAgentPanePicker()
        #expect(model.onPickAgentPane == nil)
        #expect(model.rows.contains { $0.command == .sendSelectionToAgent })
    }
}
