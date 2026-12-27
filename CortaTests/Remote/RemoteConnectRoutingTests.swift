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

import Testing

@testable import Corta

@MainActor
struct RemoteConnectRoutingTests {
    private final class Counters {
        var paneFiles = 0
        var sftp = 0
        var selectPane = 0
        var replacePane = 0
        var newWindow = 0
        var closeSession = 0

        var callbacks: RemoteConnectRouting.ExecutionCallbacks {
            .init(
                openPaneFiles: { self.paneFiles += 1 },
                openSFTP: { _ in self.sftp += 1 },
                selectPanePreset: { _ in self.selectPane += 1 },
                replacePane: { _ in self.replacePane += 1 },
                openNewWindow: { _ in self.newWindow += 1 })
        }

        var total: Int { paneFiles + sftp + selectPane + replacePane + newWindow + closeSession }
    }

    private func resolve(
        mode: RemoteConnectMode, fields: SSHTargetFields,
        hasPaneFiles: Bool = true, inNewWindow: Bool = false,
        target: RemoteConnectTarget = .newWindowOnly
    ) -> RemoteConnectRouting.Context {
        .init(
            mode: mode, fields: fields, hasPaneFiles: hasPaneFiles,
            inNewWindow: inNewWindow, target: target, isPaneChoice: false)
    }

    @Test("mode switch keeps button label, enabled state, and execution target aligned")
    func modeSwitchConsistency() {
        let target = RemoteConnectTarget(kind: .replacePane(
            label: "Build", hasOutput: true, requiresConfirmation: false, isConnected: false))
        let empty = SSHTargetFields()
        let host = SSHTargetFields(host: "box.example")

        // Empty host in SSH mode never opens pane files on Return.
        let sshEmptyCtx = resolve(mode: .ssh, fields: empty, target: target)
        let sshEmpty = RemoteConnectRouting.resolve(sshEmptyCtx)
        #expect(!sshEmpty.enabled && sshEmpty.action == .connectReplacingPane)
        let counters = Counters()
        #expect(RemoteConnectRouting.execute(sshEmptyCtx, callbacks: counters.callbacks) == .host)
        #expect(counters.total == 0)

        // Empty host in SFTP mode enables Browse Files for the pane host.
        let sftpEmptyCtx = resolve(mode: .sftp, fields: empty, target: target)
        let sftpEmpty = RemoteConnectRouting.resolve(sftpEmptyCtx)
        #expect(sftpEmpty.enabled && sftpEmpty.action == .browsePaneFiles)
        #expect(sftpEmpty.buttonTitle == L10n.text("ui.connect.browsePaneFiles"))
        #expect(RemoteConnectRouting.execute(sftpEmptyCtx, callbacks: counters.callbacks) == nil)
        #expect(counters.paneFiles == 1 && counters.replacePane == 0 && counters.newWindow == 0)

        // Switching to SFTP with a typed host opens SFTP, never replaces the pane.
        let sftpHostCtx = resolve(mode: .sftp, fields: host, target: target)
        let sftpHost = RemoteConnectRouting.resolve(sftpHostCtx)
        #expect(sftpHost.enabled && sftpHost.action == .browseEnteredHost)
        #expect(sftpHost.buttonTitle == L10n.text("ui.connect.action.browseFiles"))
        #expect(RemoteConnectRouting.execute(sftpHostCtx, callbacks: counters.callbacks) == nil)
        #expect(counters.sftp == 1 && counters.replacePane == 0)

        // Switching back to SSH with new window unchecked replaces the captured pane.
        let sshHostCtx = resolve(mode: .ssh, fields: host, target: target)
        let sshHost = RemoteConnectRouting.resolve(sshHostCtx)
        #expect(sshHost.enabled && sshHost.action == .connectReplacingPane)
        #expect(sshHost.buttonTitle == L10n.text("sftp.host.connect"))
        let problem = RemoteConnectRouting.execute(sshHostCtx, capturedPaneExists: true, callbacks: counters.callbacks)
        #expect(problem == nil)
        #expect(counters.replacePane == 1 && counters.newWindow == 0)
    }

    @Test("a released source pane never transfers a connection to the new focus")
    func missingCaptureOpensNewWindow() {
        let target = RemoteConnectTarget(kind: .replacePane(
            label: "Build", hasOutput: true, requiresConfirmation: false, isConnected: false))
        let context = resolve(mode: .ssh, fields: SSHTargetFields(host: "box.example"), target: target)
        #expect(RemoteConnectRouting.resolve(context).action == .connectReplacingPane)
        let counters = Counters()
        let problem = RemoteConnectRouting.execute(context, capturedPaneExists: false, callbacks: counters.callbacks)
        #expect(problem == nil)
        #expect(counters.newWindow == 1 && counters.replacePane == 0 && counters.total == 1)
    }

    @Test("target summary names replacement target and output impact for idle, output, busy, and none")
    func targetSummariesCoverAllStates() {
        let idle = RemoteConnectTarget(kind: .replacePane(
            label: "Shell", hasOutput: false, requiresConfirmation: false, isConnected: false))
        #expect(idle.summary(inNewWindow: false) == L10n.format("ui.connect.dest.replaceIdle", "Shell"))
        #expect(idle.summary(inNewWindow: true) == L10n.text("ui.connect.dest.newWindow"))

        let withOutput = RemoteConnectTarget(kind: .replacePane(
            label: "Logs", hasOutput: true, requiresConfirmation: false, isConnected: false))
        #expect(withOutput.summary(inNewWindow: false) == L10n.format("ui.connect.dest.replaceWithOutput", "Logs"))

        let busy = RemoteConnectTarget(kind: .replacePane(
            label: "Deploy", hasOutput: true, requiresConfirmation: true, isConnected: true))
        #expect(busy.summary(inNewWindow: false) == L10n.format("ui.connect.dest.replaceConfirm", "Deploy"))

        // No replaceable target forces new window even when inNewWindow is false.
        let none = RemoteConnectTarget.newWindowOnly
        #expect(none.summary(inNewWindow: false) == L10n.text("ui.connect.dest.newWindow"))
        let context = resolve(mode: .ssh, fields: SSHTargetFields(host: "box.example"), hasPaneFiles: false)
        let resolution = RemoteConnectRouting.resolve(context)
        #expect(resolution.action == .connectInNewWindow)
        #expect(resolution.buttonTitle == L10n.text("ui.connect.action.connectNewWindow"))
        let counters = Counters()
        #expect(RemoteConnectRouting.execute(context, callbacks: counters.callbacks) == nil)
        #expect(counters.newWindow == 1 && counters.replacePane == 0 && counters.closeSession == 0)
    }

    @Test("pane choice mode stays scoped to preset selection and never opens files or new window")
    func paneChoiceMode() {
        let counters = Counters()
        let context = RemoteConnectRouting.Context(
            mode: .ssh, fields: SSHTargetFields(host: "box.example"),
            hasPaneFiles: true, inNewWindow: true, target: .newWindowOnly, isPaneChoice: true)
        let resolution = RemoteConnectRouting.resolve(context)
        #expect(resolution.enabled && resolution.action == .connectInPaneChoice)
        #expect(RemoteConnectRouting.execute(context, callbacks: counters.callbacks) == nil)
        #expect(counters.selectPane == 1 && counters.newWindow == 0 && counters.sftp == 0)
    }
}
