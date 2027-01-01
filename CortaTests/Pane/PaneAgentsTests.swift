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
import CortaPOSIX
import Darwin
import Testing
@testable import Corta

@MainActor
@Suite(.serialized, .configurationSerialized)
struct PaneAgentsTests {
    // Supply only a view and PTY. Loading the production pane would start a
    // renderer, shell and window services unrelated to state resolution.
    private final class Pane: TerminalPaneViewController {
        override func viewDidLoad() {}
    }
    /// The session runs `cat`, which echoes each report back as output; the
    /// gate reads an agent in front, as it would for Claude Code (#524).
    private func pane() throws -> TerminalPaneViewController {
        let pane = Pane()
        pane.view = NSView()
        pane.session = try TerminalSession(executable: "/bin/cat", arguments: [],
            environment: ChildEnvironment.default(), workingDirectory: "/")
        pane.session.start()
        pane.agents.reporter = { _ in ForegroundProgram(members: [.init(name: "claude")]) }
        return pane
    }
    private func waitUntilTrue(timeout: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = SuspendingClock.now + timeout
        while SuspendingClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
    private func send(_ payload: String, to pane: TerminalPaneViewController) async throws {
        try await deliverAgentTestOutput(payload, to: pane)
    }
    private func osc(_ payload: String) -> String { "\u{1B}]" + payload + "\u{1B}\\" }

    @Test func agentsListLeadsWithWaitingPanesInArrivalOrderThenUrgency() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let idle = try pane(), done = try pane(), failed = try pane()
        let firstWaiter = try pane(), working = try pane(), secondWaiter = try pane()
        // In window order, none of them already where the list must put it.
        let panes = [idle, secondWaiter, done, working, failed, firstWaiter]
        defer {
            for pane in panes { pane.agents.reset(); pane.session.stop() }
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=idle"), to: idle)
        try await send(osc("7501;state=done"), to: done)
        try await send(osc("7501;state=error"), to: failed)
        try await send(osc("7501;state=working"), to: working)
        // A self-reported kind buys no place: the first to wait stays first.
        try await send(osc("7501;state=blocked:kind=question"), to: firstWaiter)
        try await send(osc("7501;state=blocked:kind=auth"), to: secondWaiter)
        let expected = [firstWaiter, secondWaiter, failed, working, done, idle].map(\.taskNotifier.paneID)
        #expect(AgentDirectory.entries(of: panes).map(\.id) == expected)

        // Left waiting: it falls back to its urgency. Back again: last in line.
        try await send(osc("7501;state=working"), to: firstWaiter)
        try await send(osc("7501;state=blocked:kind=permission"), to: firstWaiter)
        #expect(AgentDirectory.entries(of: panes).prefix(2).map(\.id)
            == [secondWaiter, firstWaiter].map(\.taskNotifier.paneID))

        ConfigurationStore.shared.update { $0.agentStatus = false }
        #expect(AgentDirectory.entries(of: panes).isEmpty)
    }

    @Test func equalAgentsKeepTheirWindowOrder() {
        let ids = (0..<3).map { _ in UUID() }
        let listed = ids.map { (entry: AgentDirectory.Entry(id: $0, title: "pane"), urgency: 1) }
        #expect(AgentDirectory.ordered(listed, waiting: []).map(\.id) == ids)
        // A waiter no longer listed, and a listed pane not queued, change nothing else.
        #expect(AgentDirectory.ordered(listed, waiting: [UUID(), ids[2]]).map(\.id)
            == [ids[2], ids[0], ids[1]])
    }

    @Test func aNewPromptEndsAWaitForTheQueueAndTheListKeepsAResult() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let waiting = try pane(), finished = try pane()
        defer {
            for pane in [waiting, finished] { pane.agents.reset(); pane.session.stop() }
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=blocked:kind=question"), to: waiting)
        try await send(osc("7501;state=done"), to: finished)
        #expect(AgentDirectory.shared.waiting.paneIDs.contains(waiting.taskNotifier.paneID))
        try await send(osc("133;A"), to: waiting)
        try await send(osc("133;A"), to: finished)
        #expect(!AgentDirectory.shared.waiting.paneIDs.contains(waiting.taskNotifier.paneID),
            "the jump walks this queue")
        #expect(waiting.agents.status == nil)
        #expect(finished.agents.status?.state == .done)
    }

    @Test func notificationsAndBellCannotRewriteReportedTaskState() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let pane = try pane()
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=idle"), to: pane)
        #expect(pane.agents.status?.state == .idle)
        try await send(osc("7501;state=done") + osc("9;Response complete"), to: pane)
        #expect(pane.agents.status?.state == .done)
        pane.agents.bell()
        #expect(pane.agents.status?.state == .done)
        try await send(osc("7501;state=error") + osc("777;notify;Attention;Read this"), to: pane)
        #expect(pane.agents.status?.state == .error)
        pane.agents.bell()
        #expect(pane.agents.status?.state == .error)
        try await send(osc("7501;state=blocked:kind=auth") + osc("9;Other message"), to: pane)
        #expect(pane.agents.status?.state == .blocked)
        #expect(pane.agents.status?.kind == .auth)
    }

    @Test func processAndOutputCannotProveWorkingOrCompletion() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true; $0.agentProcesses = "cat" }
        let pane = try pane()
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        #expect(await waitUntilTrue(timeout: .seconds(5)) {
            pane.agents.readOutput()
            return pane.agents.status?.state == .unknown
        })
        try await send("response finished" + osc("9;Task complete"), to: pane)
        #expect(pane.agents.status?.state == .unknown)
        pane.agents.bell()
        #expect(pane.agents.status?.state == .unknown)
        pane.agents.exited(.exited(code: 0))
        #expect(pane.agents.status?.state == .idle)
        pane.agents.readOutput()
        #expect(pane.agents.status?.state == .idle, "late output cannot revive a stopped session")
    }

    @Test func sessionExitReadsCompletionThatHasNotReachedTheUIYet() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let pane = try pane()
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=working"), to: pane)
        pane.session.write(Array((osc("7501;state=done") + "\n").utf8))
        #expect(await waitUntilTrue(timeout: .seconds(5)) { pane.session.programStatuses[""]?.state == .done })
        #expect(pane.agents.status?.state == .working)
        pane.agents.exited(.exited(code: 0))
        #expect(pane.agents.status?.state == .done)
    }

    @Test func unfinishedSubtaskPreventsFalseCompletionAndClearRemovesIt() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let pane = try pane()
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=done") + osc("7501;state=working:id=child"), to: pane)
        #expect(pane.agents.status?.state == .working)
        try await send(osc("7501;state=clear:id=child"), to: pane)
        #expect(pane.agents.status?.state == .done)
        pane.agents.exited(.exited(code: 0))
        #expect(pane.agents.status?.state == .done)
        pane.agents.readOutput()
        #expect(pane.agents.status?.state == .done)
    }
    @Test func tabMetadataDecoratesExplicitStateAndShellExitEndsWaiting() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let pane = try pane()
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("133;A") + osc("133;C"), to: pane)
        try await send(osc("7501;state=done:app=claude-code")
            + osc("21337;indicator=#00ff00;status=Decorated;status-color=#ffffff"), to: pane)
        #expect(pane.agents.status?.state == .done)
        #expect(pane.agents.status?.color == "#00ff00")
        #expect(pane.agents.status?.title == "Decorated")
        try await send(osc("7501;state=blocked:kind=permission")
            + osc("7501;state=working:id=child"), to: pane)
        try await send(osc("133;D;137") + osc("133;A"), to: pane)
        #expect(pane.agents.status?.state == .error)
        #expect(pane.agents.status?.kind == nil)
        #expect(pane.session.programStatuses.count == 1)
        #expect(!pane.taskNotifier.programBlocked)
    }

    @Test func progressOnlySessionExitAndLateOutputCannotRestoreProgress() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let pane = try pane()
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("9;4;1;50"), to: pane)
        #expect(pane.agents.progress?.value == 50)
        pane.agents.exited(.exited(code: 0))
        #expect(pane.agents.progress == nil)
        pane.agents.readOutput()
        #expect(pane.agents.progress == nil)
    }

    @Test func interruptedDirectSessionIsIdleAndCrashIsFailed() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        defer { ConfigurationStore.shared.update { $0 = original } }
        for (exit, expected) in [(ProcessExit.exited(code: 130), ProgramStatus.State.idle),
                                 (.signalled(signal: SIGINT), .idle), (.exited(code: 137), .error)] {
            let pane = try pane()
            defer { pane.agents.reset(); pane.session.stop() }
            try await send(osc("7501;state=blocked:kind=permission:progress=30"), to: pane)
            try #require(pane.agents.status?.state == .blocked)
            pane.agents.exited(exit)
            #expect(pane.agents.status?.state == expected)
            #expect(pane.agents.status?.kind == nil)
            #expect(pane.agents.progress == nil)
            pane.agents.readOutput()
            #expect(pane.agents.status?.state == expected)
        }
    }

    @Test func equalUrgencyUsesSlotIdentityRegardlessOfDictionaryOrderOrKind() {
        let main = ProgramStatus(state: .blocked, kind: .question, app: "main")
        let child = ProgramStatus(state: .blocked, kind: .auth, app: "child")
        for entries in [[("z", child), ("", main)], [("", main), ("z", child)]] {
            #expect(PaneAgents.preferredStatus(Dictionary(uniqueKeysWithValues: entries)) == main)
        }
        #expect(PaneAgents.preferredStatus(["z": child, "a": main]) == main)
        #expect(PaneAgents.preferredStatus(["": ProgramStatus(state: .done), "z": child]) == child)
    }

    @Test func blockedSubtasksShareOneQueuePlaceAndKindCannotJumpAhead() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let first = try pane(), second = try pane()
        let firstID = first.taskNotifier.paneID, secondID = second.taskNotifier.paneID
        defer {
            for pane in [first, second] { pane.agents.reset(); pane.session.stop() }
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=blocked:kind=question:id=a"), to: first)
        try await send(osc("7501;state=blocked:kind=auth:id=a")
            + osc("7501;state=blocked:kind=permission:id=b"), to: second)
        try await send(osc("7501;state=blocked:kind=auth:id=b"), to: first)
        func ours() -> [UUID] { AgentDirectory.shared.waiting.paneIDs.filter { [firstID, secondID].contains($0) } }
        #expect(ours() == [firstID, secondID])
        try await send(osc("7501;state=clear:id=a"), to: first)
        #expect(ours() == [firstID, secondID], "another blocked subtask keeps the pane's position")
        try await send(osc("7501;state=clear:id=b"), to: first)
        #expect(ours() == [secondID])
        try await send(osc("7501;state=blocked:kind=permission"), to: first)
        #expect(ours() == [secondID, firstID])
        try await send(osc("7501;state=clear:id=a") + osc("7501;state=clear:id=b")
            + osc("7501;state=blocked:kind=auth"), to: second)
        #expect(ours() == [firstID, secondID], "a coalesced leave/re-entry goes to the tail")
        second.teardown()
        #expect(ours() == [firstID])
        first.agents.exited(.exited(code: 0))
        #expect(ours().isEmpty)
    }

}

extension PaneAgentsTests {
    @Test func waitingPreviewClearsImmediatelyWhenTargetExitsOrResets() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let exiting = try pane(), resetting = try pane()
        defer {
            for target in [exiting, resetting] {
                target.agents.reset()
                target.session.stop()
                target.taskNotifier.cancel()
            }
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=blocked:kind=permission"), to: exiting)
        try await send(osc("7501;state=blocked:kind=permission"), to: resetting)
        #expect(AgentDirectory.shared.waiting.startedAt(for: exiting.taskNotifier.paneID) != nil)
        #expect(AgentDirectory.shared.waiting.startedAt(for: resetting.taskNotifier.paneID) != nil)

        exiting.agents.exited(.exited(code: 0))
        resetting.agents.reset()
        for id in [exiting.taskNotifier.paneID, resetting.taskNotifier.paneID, UUID()] {
            #expect(AgentDirectory.shared.waiting.startedAt(for: id) == nil)
            #expect(AgentDirectory.waitingSession(for: id) == nil)
            #expect(AgentDirectory.waitingScreen(for: id) == nil)
        }
    }
}
