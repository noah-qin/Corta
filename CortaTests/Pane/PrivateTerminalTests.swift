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
import CortaTerminal
import Testing

@testable import Corta

@MainActor
@Suite(.serialized)
struct PrivateTerminalTests {
    @Test func privatePanesHaveNoSpawnIdentity() {
        let pane = TerminalPaneViewController(isPrivate: true)
        let ordinary = TerminalPaneViewController()
        let witness: any PanePrivacy = pane
        #expect(witness.isPrivate)
        #expect(pane.spawnOrigin.paneID == nil)
        #expect(ordinary.spawnOrigin.paneID == ordinary.ipcPaneID.uuidString)
    }

    @Test func privateZshSkipsPersistentHistoryEvenWhenTheStartupFileRequestsIt() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        let userScript = "HISTFILE=\"$HOME/custom-history\"\nSAVEHIST=100\nsetopt INC_APPEND_HISTORY\n"
        try userScript.write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let login = "HISTFILE=\"$HOME/login-history\"\nSAVEHIST=100\nLOGIN_LOADED=yes\n"
        try login.write(to: home.appendingPathComponent(".zlogin"), atomically: true, encoding: .utf8)
        var environment = [
            "HOME": home.path, "ZDOTDIR": home.path, "PATH": "/bin:/usr/bin", "TERM": "xterm-256color",
            CortaIPCProtocol.paneIDVariable: "preset", CortaIPCProtocol.socketVariable: "preset",
            CortaIPCProtocol.tokenVariable: "preset",
        ]
        PaneSpawn.protectPrivateEnvironment(&environment)
        #expect(!environment.values.contains("preset"))
        #expect(environment["SHELL_SESSIONS_DISABLE"] == "1")
        let prepared = ZshBootstrap.prepare(environment, executable: "/bin/zsh", arguments: ["-l"],
            directoryCompletion: false, historySuggestions: false, privateSession: true)
        let folder = try #require(prepared.folder)
        defer { ZshBootstrap.remove(folder) }
        let session = try TerminalSession(executable: "/bin/zsh", arguments: ["-l"], environment: prepared.environment,
            size: TerminalSize(rows: 24, columns: 100), workingDirectory: home.path)
        defer { session.stop() }
        session.start()
        let command = "print -r -- \"$HISTFILE $SAVEHIST $LOGIN_LOADED $ZDOTDIR\" > \"$HOME/observed\"\nexit\n"
        session.write(Array(command.utf8))
        let end = SuspendingClock.now + .seconds(5 * Double(testTimeoutScale))
        while session.pty.exitStatus == nil && SuspendingClock.now < end {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(session.pty.exitStatus != nil)
        let observed = try String(contentsOf: home.appendingPathComponent("observed"), encoding: .utf8)
        #expect(observed == "/dev/null 0 yes \(home.path)\n")
        #expect(!files.fileExists(atPath: home.appendingPathComponent("login-history").path))
        #expect(!files.fileExists(atPath: home.appendingPathComponent("custom-history").path))
        #expect(!files.fileExists(atPath: home.appendingPathComponent(".zsh_history").path))
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func privateWindowsKeepSplitsAndTabsOutOfRestorationAndTransfers() throws {
        let window = TerminalWindowController(setup: .init(isPrivate: true))
        let regular = TerminalWindowController(setup: .init())
        defer {
            for controller in [window, regular] {
                for tab in controller.tabs { tab.split.teardown() }
                controller.window?.close()
            }
        }
        let first = try #require(window.selectedTab)
        #expect(RemoteProjectsPanel.Scope(window: window.window) == .privateWindow)
        #expect(RemoteProjectsPanel.Scope(window: regular.window) == .regular)
        let tab = window.addTab()
        let split = tab.split
        split.view.layoutSubtreeIfNeeded()
        split.splitFocusedPane(orientation: .columns)
        split.splitTransition.finish()
        #expect(split.panes.count == 2)
        #expect(window.tabs.flatMap(\.split.panes).allSatisfy { $0.isPrivate })
        #expect(window.restorableStates.isEmpty)
        #expect(WorkspaceCapture(window, updating: nil) == nil)
        let item = TabIcon.item(for: tab)
        #expect(item.name == L10n.text("privacy.tab"))
        #expect(item.context.isEmpty)
        #expect(item.status == nil)
        regular.take(tab, from: window, at: 0)
        #expect(regular.tabs.count == 1)
        #expect(window.tabs.count == 2)
        #expect(WorkspaceMerge(receiver: regular, windows: [window])?.sources.isEmpty == true)
        let source = try #require(first.split.focusedPane)
        let targets = AgentPaneTargets.candidates(in: window, excluding: source, configured: "") { _ in
            Issue.record("Private panes must be filtered before process lookup.")
            return nil
        }
        #expect(targets.isEmpty)
    }

    @Test func redactionCoversSourceCredentialsAndLiteralPathsWithoutChangingTheDraft() throws {
        let secret = "abc123example"
        let path = "/srv/clients/project [42]"
        let original = "Authorization: Bearer " + secret + "\n" + path + "/build.txt"
        let payload = try #require(AgentPanePayload.make(
            text: original, paneName: "build", host: nil, directory: "/Users/test/private",
            command: "tool --password " + secret, exitStatus: 1))
        let preview = ShareRedaction.mask(payload.text, additionalPath: path)
        #expect(!preview.contains(secret))
        #expect(!preview.contains(path))
        #expect(!preview.contains("/Users/test"))
        #expect(preview.contains("build.txt"))
        #expect(preview.contains("exit 1"))
        #expect(payload.text.contains(original))
        #expect(ShareRedaction.mask(payload.fencedBody).contains(path))
        #expect(!ShareRedaction.mask("password=hidden", additionalPath: "password").contains("hidden"))
    }

    @Test func redactionRecognizesStructuredCredentialsAndKeepsOrdinaryText() {
        let examples = [
            #"{"access_token":"secretValue with spaces","ok":true}"#,
            "API_KEY='secretValue value'",
            "client-secret=secretValue",
            "Cookie: session=ok; profile=secretValue",
            "https://someone:secretValue@example.org/path",
            "https://someone:p@secretValue@example.org/path",
            #"{"accessToken":"secretValue","clientSecret":"secretValue"}"#,
            "//registry.npmjs.org/:_authToken=secretValue",
            #"curl -u 'tom:hello secretValue' https://example.org"#,
            "curl --user=tom:secretValue https://example.org",
            "eyJabcdefgh.eyJsecretValue.abcdef012345",
            "glpat-secretValue123456",
            "npm_secretValue123456",
            "-----BEGIN OPENSSH PRIVATE KEY-----\nsecretValue\n-----END OPENSSH PRIVATE KEY-----",
            "ghp_secretValue123456789",
            "sk-proj-secretValue123456789",
        ]
        for example in examples {
            #expect(!ShareRedaction.mask(example).contains("secretValue"), Comment(rawValue: example))
        }
        let normal = "token count 42, passwordless login, git status -u all\n/homework/exercise"
        #expect(ShareRedaction.mask(normal) == normal)
    }

    @Test func simulatorUseIsScopedToPurposePaneAndTime() {
        var config = Configuration()
        config.simulatorCLI = true
        let authorization = SimulatorAuthorization()
        defer { authorization.revoke() }
        let now = ContinuousClock.now
        let discovery = authorization.effective(config)
        let params = CortaIPCParams()
        #expect(CortaIPCRouter.allows(.simList, params, configuration: discovery))
        #expect(!CortaIPCRouter.allows(.simScreenshot, params, configuration: discovery))
        #expect(!CortaIPCRouter.allows(.simRun, params, configuration: discovery))
        authorization.grant([.capture, .install, .shutdown], configuration: config, now: now)
        let capture = authorization.effective(config, at: now.advanced(by: .seconds(899)))
        #expect(CortaIPCRouter.allows(.simInspect, params, configuration: capture))
        #expect(!capture.simulatorCLIInstall)
        #expect(!capture.simulatorCLIShutdown)
        #expect(!SimulatorAuthorization().effective(config).simulatorCLICapture)
        #expect(!authorization.effective(config, at: now.advanced(by: .seconds(900))).simulatorCLICapture)
    }

    @Test func foldingRequiresTheOriginatingPanesUnexpiredInputGrant() {
        var config = Configuration()
        config.simulatorCLI = true
        let authorization = SimulatorAuthorization()
        defer { authorization.revoke() }
        let now = ContinuousClock.now
        let params = CortaIPCParams()
        authorization.grant([.capture], configuration: config, now: now)
        let capture = authorization.effective(config, at: now)
        authorization.grant([.input], configuration: config, now: now)
        let input = authorization.effective(config, at: now)
        let expired = authorization.effective(config, at: now.advanced(by: .seconds(900)))
        let other = SimulatorAuthorization().effective(config)
        for action in [CortaIPCAction.simFold, .simUnfold, .simHinge, .simPinch] {
            #expect(!CortaIPCRouter.allows(action, params, configuration: capture))
            #expect(CortaIPCRouter.allows(action, params, configuration: input))
            #expect(!CortaIPCRouter.allows(action, params, configuration: expired))
            #expect(!CortaIPCRouter.allows(action, params, configuration: other))
        }
    }

    @Test(arguments: ["android", "ios"])
    func basicSimulatorStatusOmitsRecordingAndDisplayDetails(platform: String) async throws {
        let device = CortaIPCDevice(
            udid: platform == "ios" ? "synthetic" : "android:synthetic",
            name: "Synthetic", runtime: "37", state: "Booted", platform: platform)
        let status = try await CortaIPCRouter.status(
            CortaIPCData(udid: device.udid), device: device, pane: "fixture", sidebar: nil, canCapture: false)
        #expect(status.udid == device.udid)
        #expect(status.recordingState == nil && status.recording == nil)
        #expect(status.width == nil && status.height == nil)
        #expect(status.orientation == nil && status.foreground == nil)
    }

    @Test func inputPermissionCannotFallBackToCapturingTheScreenForDimensions() async throws {
        do {
            _ = try await CortaIPCRouter.screenSize("no-active-device", sidebar: nil, canCapture: false)
            Issue.record("Screen capture must require an explicit grant even for a pixel gesture.")
        } catch let error as CortaIPCError {
            #expect(error.code == "PERMISSION_DENIED")
        }
    }

    @Test func tighteningSettingsRevocationAndRespawnDiscardPrivileges() {
        let authorization = SimulatorAuthorization()
        let id = authorization.paneID
        var config = Configuration()
        config.simulatorCLI = true
        config.simulatorCLIShutdown = true
        let install = CortaIPCParams(app: "/tmp/Test.app")
        authorization.grant([.input, .install, .shutdown], configuration: config)
        let approved = authorization.effective(config)
        #expect(CortaIPCRouter.allows(.simRun, install, configuration: approved))
        #expect(CortaIPCRouter.allows(.simClose, CortaIPCParams(shutdown: true), configuration: approved))
        config.simulatorCLIInput = false
        authorization.restrict(to: config)
        config.simulatorCLIInput = true
        #expect(!CortaIPCRouter.allows(.simRun, install, configuration: authorization.effective(config)))
        #expect(authorization.active() == [.shutdown])
        authorization.revoke()
        #expect(authorization.active().isEmpty)
        #expect(authorization.paneID == id)
        authorization.grant([.capture], configuration: config)
        authorization.reset()
        #expect(authorization.active().isEmpty)
        #expect(authorization.paneID != id)
    }
}
