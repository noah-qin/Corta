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

import Foundation
import Testing

@testable import Corta

@MainActor
@Suite(.serialized)
struct WorkspaceMappingTests {
    typealias Mapping = WorkspaceMapping
    let root = URL(fileURLWithPath: "/private/tmp/Mapping-\(UUID())", isDirectory: true)
    var store: WorkspaceStore { .init(directory: root.appendingPathComponent("Data")) }
    var source: String { path("personal/Corta") }
    var target: String { path("opt-09/Corta") }
    var other: String { path("personal/Corta-website") }

    func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

    @discardableResult func make(_ absolute: String) throws -> String {
        try FileManager.default.createDirectory(atPath: absolute, withIntermediateDirectories: true)
        return absolute
    }

    func prepare() throws {
        for folder in [source, target] {
            try make(folder + "/docs")
            try make(folder + "/CortaTerminal/Tests")
        }
        try make(other + "/Tests")
        try make(source + "/new-module")
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func link(_ path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    func layout() -> Workspace {
        Workspace(
            name: "Dev", size: .init(width: 960, height: 636),
            tabs: [
                WorkspaceTab(customTitle: "Development", layout: .split(
                    vertical: true, position: 0.58,
                    first: .pane(.init(isFocused: false, start: .localDirectory(source))),
                    second: .split(
                        vertical: false, position: 0.46,
                        first: .pane(.init(isFocused: true, start: .manualRemote(fallbackDirectory: source))),
                        second: .pane(.init(isFocused: false, start: .manualPreset(fallbackDirectory: nil)))))),
                WorkspaceTab(customTitle: "Docs", layout: .pane(
                    .init(isFocused: true, start: .localDirectory(source + "/docs")))),
            ], selectedTabIndex: 1)
    }

    func folders(_ paths: [String]) -> Workspace {
        Workspace(
            name: "Paths", size: .init(width: 840, height: 580),
            tabs: paths.map { WorkspaceTab(layout: .pane(.init(isFocused: true, start: .localDirectory($0)))) },
            selectedTabIndex: 0)
    }

    @Test func guardedAndPendingStartsAreNotPlainFolderSuggestions() {
        #expect(WorkspaceCapture.Proposal(.mapped(.local, target)).plainLocalDirectory == nil)
        #expect(WorkspaceCapture.Proposal(.chooseDirectory).plainLocalDirectory == nil)
    }

    @Test func compactPathsRespectDirectoryBoundariesAndRemoteSpellings() {
        #expect(WorkspacePathLabel.short("/srv/app/docs/file", under: "/srv/app") == "docs/file")
        #expect(WorkspacePathLabel.short("/srv/app-old/file", under: "/srv/app") == "…/app-old/file")
        #expect(WorkspacePathLabel.short("/srv/app", under: "/srv/app") == "/srv/app")
        #expect(WorkspacePathLabel.short("/srv/app/file", under: "/") == "srv/app/file")
        #expect(WorkspacePathLabel.short("/srv/é/file", under: "/srv/e\u{301}") == "…/é/file")
    }

    @Test func pathsAreGroupedAcrossTabsAndManualAlternatives() throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let view = try Mapping.inspect(saved, from: source + "/", to: target + "//")
        #expect(view.rows.map(\.path) == [source, source + "/docs"])
        #expect(view.rows.map(\.count) == [2, 1])
        #expect(view.rows.map(\.assessment) == [.verified, .verified])
        #expect(view.rows.compactMap(\.confirmed?.path) == [target, target + "/docs"])
        let relocated = try view.result(temporary: false)
        #expect(relocated.id == saved.id && relocated.tabs.map(\.id) == saved.tabs.map(\.id))
        #expect(relocated.panes.map(\.id) == saved.panes.map(\.id))
        #expect(relocated.panes.map(\.start) == [
            .mapped(.local, target), .mapped(.remote, target), .manualPreset(fallbackDirectory: nil),
            .mapped(.local, target + "/docs"),
        ])
        for copy in [try view.result(temporary: true), try view.result(temporary: false, newName: "Experiment")] {
            #expect(copy.id != saved.id)
            #expect(Set(copy.tabs.map(\.id)).isDisjoint(with: saved.tabs.map(\.id)))
            #expect(Set(copy.panes.map(\.id)).isDisjoint(with: saved.panes.map(\.id)))
            #expect(copy.size == saved.size && copy.selectedTabIndex == 1)
            #expect(copy.tabs.map(\.customTitle) == ["Development", "Docs"])
            #expect(copy.panes.map(\.isFocused) == saved.panes.map(\.isFocused))
            #expect(copy.panes.map(\.start) == relocated.panes.map(\.start))
            guard case .split(true, 0.58, _, .split(false, 0.46, _, _)) = copy.tabs[0].layout else {
                Issue.record("A split moved")
                continue
            }
        }
    }

    @Test func siblingsEscapesAndMissingChildrenRequireIndividualChoices() throws {
        try prepare()
        defer { cleanup() }
        try link(source + "/logs", to: other)
        try link(target + "/logs", to: target + "/docs")
        try FileManager.default.removeItem(atPath: target + "/CortaTerminal")
        try link(target + "/CortaTerminal", to: other)
        let paths = [source, other, source + "/logs", source + "/CortaTerminal/Tests",
                     source + "/new-module", source + "/docs", source, path("personal/Corta/../Corta-website")]
        var view = try Mapping.inspect(folders(paths), from: source, to: target)
        #expect(view.rows.map(\.assessment) == [
            .verified, .outsideSource, .sourceLink, .targetLink, .targetUnavailable, .verified, .outsideSource,
        ])
        #expect(view.rows[0].count == 2)
        #expect(view.rows[1].suggested == nil && view.rows[2].suggested == nil)
        #expect(view.rows[3].destination == nil && view.rows[3].canKeepOriginal)
        #expect(view.rows[4].suggested == target + "/new-module" && !view.rows[4].canKeepOriginal)
        #expect(throws: Mapping.Problem.incomplete) { try view.result(temporary: true) }
        view.rows[1].choice = .original
        view.rows[2].choice = .pending
        view.rows[3].choice = .replacement(target, try #require(Mapping.Folder.resolve(target)))
        view.rows[4].choice = .original
        view.rows[6].choice = .pending
        #expect(throws: Mapping.Problem.incomplete) { try view.result(temporary: false) }
        view.rows[4].choice = .pending
        let record = try view.result(temporary: false)
        #expect(record.panes.map(\.start) == [
            .mapped(.local, target), .mapped(.local, other), .chooseDirectory, .mapped(.local, target),
            .chooseDirectory, .mapped(.local, target + "/docs"), .mapped(.local, target), .chooseDirectory,
        ])
        #expect(!FileManager.default.fileExists(atPath: target + "/new-module"))
    }

    @Test func checksEveryParentEvenIfTheLeafReturnsInside() throws {
        try prepare()
        defer { cleanup() }
        try link(other + "/back", to: target + "/docs")
        try link(target + "/outside", to: other)
        try make(source + "/outside/back")
        let view = try Mapping.inspect(folders([source + "/outside/back"]), from: source, to: target)
        #expect(view.rows.first?.assessment == .targetLink)
        #expect(view.rows.first?.destination == nil)
    }

    @Test func movedSourceStillNeedsEveryProposalReviewed() throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        try FileManager.default.moveItem(atPath: source, toPath: path("moved"))
        var view = try Mapping.inspect(saved, from: source, to: target)
        #expect(view.source == nil && view.rows.allSatisfy { $0.assessment == .sourceUnverified && !$0.isReady })
        #expect(view.rows.compactMap(\.suggested) == [target, target + "/docs"])
        view.rows[0].choice = .mapped
        #expect(throws: Mapping.Problem.incomplete) { try view.result(temporary: true) }
        view.rows[1].choice = .mapped
        #expect(try view.result(temporary: false).startPaths == [target, target + "/docs"])
        #expect(!FileManager.default.fileExists(atPath: source))
    }

    @Test(arguments: [false, true])
    func staleTargetOnlyDemotesTheAffectedSlotWhenTemporary(escape: Bool) throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        let view = try Mapping.inspect(saved, from: source, to: target)
        try FileManager.default.moveItem(atPath: target + "/docs", toPath: target + "/old")
        if escape { try link(target + "/docs", to: other) }
        #expect(throws: Mapping.Problem.changed) { try view.result(temporary: false) }
        #expect(throws: Mapping.Problem.changed) { try view.result(temporary: false, newName: "Other") }
        let ephemeral = try view.result(temporary: true)
        #expect(ephemeral.panes.map(\.start) == [
            .mapped(.local, target), .mapped(.remote, target), .manualPreset(fallbackDirectory: nil),
            .chooseDirectory,
        ])
        #expect(ephemeral.startPaths == [target])
    }

    @Test func livenessIncludesIdentityAndExplicitReplacements() throws {
        try prepare()
        defer { cleanup() }
        let alias = path("shortcut")
        try link(alias, to: target + "/docs")
        var view = try Mapping.inspect(folders([other, source + "/docs"]), from: source, to: target)
        view.rows[0].choice = .replacement(alias, try #require(Mapping.Folder.resolve(alias)))
        try FileManager.default.removeItem(atPath: alias)
        try link(alias, to: source)
        #expect(throws: Mapping.Problem.changed) { try view.result(temporary: false) }
        let transient = try view.result(temporary: true)
        #expect(transient.panes.map(\.start) == [.chooseDirectory, .mapped(.local, target + "/docs")])
        view.rows[0].choice = .pending
        try FileManager.default.moveItem(atPath: target + "/docs", toPath: target + "/old")
        try make(target + "/docs")
        #expect(throws: Mapping.Problem.changed) { try view.result(temporary: false) }
    }

    @Test func aliasesOfTheSameFoldersStillMapInsideTheTrees() throws {
        try prepare()
        defer { cleanup() }
        let sourceAlias = path("source-alias")
        let targetAlias = path("target-alias")
        try link(sourceAlias, to: source)
        try link(targetAlias, to: target)
        let saved = folders([source, source + "/docs", sourceAlias, sourceAlias + "/docs", other])
        let view = try Mapping.inspect(saved, from: sourceAlias, to: targetAlias)
        #expect(view.rows.map(\.assessment) == [
            .verified, .verified, .verified, .verified, .outsideSource,
        ])
        #expect(view.rows.prefix(4).allSatisfy { $0.isReady })
        #expect(view.rows[4].assessment == .outsideSource && !view.rows[4].isReady)
        var decided = view
        decided.rows[4].choice = .original
        #expect(try decided.result(temporary: false).panes.map(\.start) == [
            .mapped(.local, target), .mapped(.local, target + "/docs"),
            .mapped(.local, target), .mapped(.local, target + "/docs"),
            .mapped(.local, other),
        ])
    }

    @Test func savingAStartedMappedPaneKeepsTheGuardedPath() throws {
        try prepare()
        defer { cleanup() }
        let mapped = WorkspacePaneStart.mapped(.local, target)
        #expect(
            WorkspaceCapture.Proposal.liveLocal(directory: target, guarded: mapped).start == mapped)
        #expect(
            WorkspaceCapture.Proposal.liveLocal(directory: target + "/docs", guarded: mapped).start
                == .localDirectory(target + "/docs"))
        #expect(
            WorkspaceCapture.Proposal.liveLocal(directory: target, guarded: nil).start
                == .localDirectory(target))
        let alias = path("live-alias")
        try link(alias, to: target)
        #expect(WorkspaceCapture.Proposal.sameDirectory(alias, target))
        #expect(
            WorkspaceCapture.Proposal.liveLocal(directory: alias, guarded: mapped).start == mapped)
    }

    @Test func noGuessForInaccessibleOrImplicitRoots() throws {
        try prepare()
        defer { cleanup() }
        let saved = layout()
        for root in ["", "personal", "~/personal", "/tmp/../source", "/.", "/source\0/x"] {
            #expect(throws: Mapping.Problem.invalidRoot) { try Mapping.inspect(saved, from: root, to: target) }
            #expect(throws: Mapping.Problem.invalidRoot) { try Mapping.inspect(saved, from: source, to: root) }
        }
        #expect(throws: Mapping.Problem.unavailableTarget) {
            try Mapping.inspect(saved, from: source, to: path("missing"))
        }
        let unavailable = try Mapping.inspect(saved, from: source, to: target) { path in
            path == self.target + "/docs" ? nil : Mapping.Folder.resolve(path)
        }
        #expect(unavailable.rows[1].assessment == .targetUnavailable && !unavailable.rows[1].isReady)
    }

    @Test func dotDotAndExternalSymlinksAreNotAutoVerified() throws {
        try prepare()
        defer { cleanup() }
        let outsideDir = path("outside")
        try FileManager.default.createDirectory(atPath: outsideDir, withIntermediateDirectories: true)
        let externalLink = path("external-to-docs")
        try link(externalLink, to: source + "/docs")
        let alias = path("source-alias")
        try link(alias, to: source)
        let escape = source + "/escape-link"
        try link(escape, to: outsideDir)
        let escapedBack = alias + "/escape-link/../source/docs"
        let directDotDot = outsideDir + "/../source/docs"
        let saved = Workspace(
            name: "Security", size: .init(width: 900, height: 600),
            tabs: [WorkspaceTab(layout: .split(
                vertical: true, position: 0.5,
                first: .pane(.init(isFocused: true, start: .localDirectory(externalLink))),
                second: .split(
                    vertical: false, position: 0.5,
                    first: .pane(.init(isFocused: false, start: .localDirectory(escapedBack))),
                    second: .pane(.init(isFocused: false, start: .localDirectory(directDotDot))))))],
            selectedTabIndex: 0)
        let mapped = try Mapping.inspect(saved, from: source, to: target)
        for row in mapped.rows {
            #expect(row.assessment == .outsideSource)
            #expect(row.choice == nil)
        }
        #expect(WorkspacePaneStart.chooseDirectory.kind.isManual == false)
    }
}
