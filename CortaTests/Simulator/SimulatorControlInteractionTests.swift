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
import CortaIPC
import Foundation
import SwiftUI
import Testing

@testable import Corta

@MainActor
struct SimulatorControlInteractionTests {
    @Test func creationCallbacksDoNotKeepTheHostAlive() {
        let sidebar = SimulatorSidebarViewController()
        for _ in 0..<5 {
            weak var released: NSViewController?
            let root = autoreleasepool {
                let host = sidebar.makeCreateDeviceSheet()
                released = host
                return host.rootView
            }
            // Both callbacks stay alive even after AppKit releases its controller.
            withExtendedLifetime(root) { #expect(released == nil) }
        }
    }

    @Test func unresolvedAVDFolderReportsTheSelectedDevice() {
        let sidebar = SimulatorSidebarViewController()
        // An empty AVD name fails before any SDK or file lookup.
        sidebar.model.device = CortaIPCDevice(
            udid: "android:", name: "Fixture", runtime: "35", state: "Shutdown", platform: "android")
        sidebar.showSelectedDeviceInFinder()
        #expect(sidebar.model.actionIssue?.summary == L10n.format("simulator.error.avdFolder", "Fixture"))
        #expect(sidebar.model.hidError?.contains("Fixture") == true)
    }

    @Test func missingDeviceFolderReportsPathAndRefreshesWithoutRevealingAnotherItem() throws {
        let sidebar = SimulatorSidebarViewController()
        let model = sidebar.model
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Moved device.avd")
        var revealed: [URL] = []
        var refreshes = 0
        model.onRefreshDevices = { refreshes += 1 }
        func attempt() { sidebar.revealDeviceFolder(folder, for: "QA") { revealed.append($0) } }

        attempt()
        let issue = try #require(model.actionIssue)
        #expect(issue.summary == L10n.format("simulator.error.deviceFolder", "QA"))
        #expect(issue.details == folder.path)
        #expect(model.lastError == nil)
        #expect(revealed.isEmpty)
        model.refreshMissingFolder(issue)
        model.refreshMissingFolder(issue)
        #expect(refreshes == 1)
        #expect(model.actionIssue == nil && model.hidError == nil)

        try Data().write(to: folder)
        attempt()
        #expect(model.actionIssue?.details == folder.path)
        #expect(revealed.isEmpty)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        attempt()
        #expect(revealed == [folder])
        #expect(model.actionIssue == nil && model.hidError == nil)

        model.showIssue(SimulatorIssue("Newer failure"))
        model.refreshMissingFolder(issue)
        attempt()
        #expect(refreshes == 1)
        #expect(model.hidError == "Newer failure")
    }

    @Test func guidePermissionsMatchTheRouter() throws {
        let examples = SimulatorOnboardingSheet.examples
        #expect(Set(examples.map(\.command)).count == 6)
        for example in examples {
            let args = example.command.split(separator: " ").dropFirst().map(String.init)
            let parsed = try CortaCLICommand.parse(args).get()
            let action: CortaIPCAction
            var params = CortaIPCParams()
            switch parsed {
            case .simList: action = .simList
            case .simRun(_, _, _, let app, _, _):
                action = .simRun
                params.app = app
            case .simScreenshot: action = .simScreenshot
            case .operation(let operation, let arguments, _):
                action = operation
                params = arguments
            default:
                Issue.record("Unexpected example: \(example.command)")
                continue
            }
            for mask in 0..<8 {
                var config = Configuration()
                config.simulatorCLI = true
                config.simulatorCLIInput = mask & 1 != 0
                config.simulatorCLIInstall = mask & 2 != 0
                config.simulatorCLICapture = mask & 4 != 0
                let listed = example.permissions.allSatisfy { $0.permitted(by: config) }
                #expect(CortaIPCRouter.allows(action, params, configuration: config) == listed)
            }
            if action == .simRun { #expect(example.permissions == [.input, .install]) }
        }
    }

    @Test(arguments: AppLanguage.allCases.filter { $0 != .system })
    func guidanceUsesLocalizedMenusAndDeviceNames(_ language: AppLanguage) {
        let catalog = L10n.Catalog(language: language)
        let menu = catalog.text("menu.shell")
        let submenu = catalog.text("menu.terminalState")
        let title = catalog.text("privacy.simulator")
        let note = catalog.format("simulator.guide.paneAccess", arguments: [menu, submenu, title])
        #expect(note.contains(menu + " ▸ " + submenu + " ▸ " + title) && note.contains("15"))
        #expect(catalog.format("simulator.error.avdFolder", arguments: ["Fixture"]).contains("Fixture"))
        for key in ["simulator.sidebar.shutdownHelp", "simulator.guide.noExtraAccess"] {
            let text = catalog.text(key)
            #expect(!text.isEmpty && text != key)
        }
    }
}
