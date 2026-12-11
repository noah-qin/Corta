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
import Testing
@testable import Corta

/// Waiting for you comes only from an agent (#524): a `blocked` report counts
/// only while the pane's foreground program is a built-in or configured agent.
@MainActor
@Suite(.serialized, .configurationSerialized)
struct AgentWaitGateTests {
    private final class Pane: TerminalPaneViewController {
        override func viewDidLoad() {}
    }
    private static func program(_ members: (String, String?)...) -> ForegroundProgram {
        ForegroundProgram(members: members.map { .init(name: $0.0, entryPoint: $0.1) })
    }
    /// `program` stands in for the foreground group the session stamps on
    /// a wait: the session really runs `cat`, which echoes each report back.
    private func pane(_ program: ForegroundProgram) throws -> TerminalPaneViewController {
        let pane = Pane()
        pane.view = NSView()
        pane.session = try TerminalSession(executable: "/bin/cat", arguments: [],
            environment: ChildEnvironment.default(), workingDirectory: "/")
        pane.session.start()
        pane.agents.reporter = { _ in program }
        return pane
    }
    private func send(_ payload: String, to pane: TerminalPaneViewController) async throws {
        let marker = UUID().uuidString
        pane.session.write(Array((payload + "\u{1B}]2;" + marker + "\u{1B}\\\n").utf8))
        let deadline = SuspendingClock.now + .seconds(5)
        while pane.session.windowTitle != marker, SuspendingClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(pane.session.windowTitle == marker)
        pane.agents.readOutput()
    }
    private func osc(_ payload: String) -> String { "\u{1B}]" + payload + "\u{1B}\\" }

    @Test func aWaitFromAProgramThatIsNotAnAgentRaisesNoAttention() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        // What `printf` at a prompt, `cat` of a file and a remote host look like.
        let panes = try [Self.program(("zsh", nil)), Self.program(("cat", nil)), Self.program(("ssh", nil))]
            .map { try pane($0) }
        defer {
            for pane in panes { pane.agents.reset(); pane.session.stop() }
            ConfigurationStore.shared.update { $0 = original }
        }
        for pane in panes {
            try await send(osc("7501;state=blocked:kind=permission:app=claude-code"), to: pane)
            #expect(pane.agents.status?.state == .unknown)
            #expect(pane.agents.status?.kind == nil)
            #expect(pane.agents.statusIsUnverified)
            #expect(!pane.taskNotifier.programBlocked, "no notice, no Dock count")
            #expect(!AgentDirectory.shared.waiting.paneIDs.contains(pane.taskNotifier.paneID), "no queue entry")
            let entry = AgentDirectory.entries(of: [pane]).first
            #expect(entry?.title.hasSuffix(L10n.text("agent.state.unknown") + " · " + L10n.text("agent.unverified"))
                == true)
        }
        // The same report from an agent behind a wrapper is a wait.
        let agent = try pane(Self.program(("caffeinate", nil), ("claude", nil)))
        defer { agent.agents.reset(); agent.session.stop() }
        try await send(osc("7501;state=blocked:kind=permission"), to: agent)
        #expect(agent.agents.status?.state == .blocked)
        #expect(!agent.agents.statusIsUnverified)
        #expect(agent.taskNotifier.programBlocked)
        #expect(AgentDirectory.shared.waiting.paneIDs.contains(agent.taskNotifier.paneID))
    }

    @Test func eachWaitIsJudgedByWhoBeganIt() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let pane = try pane(Self.program(("claude", nil)))
        // `cat evil.txt; claude`: the forged record was stamped with `cat`.
        pane.agents.reporter = { $0.app == "evil" ? Self.program(("cat", nil)) : Self.program(("claude", nil)) }
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=blocked:kind=permission:id=x:app=evil"), to: pane)
        try await send(osc("7501;state=blocked:kind=question:app=claude-code"), to: pane)
        #expect(AgentDirectory.shared.waiting.paneIDs.contains(pane.taskNotifier.paneID))
        #expect(pane.agents.status?.kind == .question, "the agent's own wait, not the forged one")
        // The agent moves on; the forged record left behind raises nothing.
        try await send(osc("7501;state=working:app=claude-code"), to: pane)
        #expect(!AgentDirectory.shared.waiting.paneIDs.contains(pane.taskNotifier.paneID))
        #expect(!pane.taskNotifier.programBlocked)
        #expect(pane.agents.status?.state == .working)
    }

    @Test func anUnverifiedWaitCannotHoldAnAgentsPlaceInTheQueue() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = true }
        let first = try pane(Self.program(("claude", nil))), second = try pane(Self.program(("claude", nil)))
        first.agents.reporter = { $0.app == "evil" ? Self.program(("cat", nil)) : Self.program(("claude", nil)) }
        let firstID = first.taskNotifier.paneID, secondID = second.taskNotifier.paneID
        defer {
            for pane in [first, second] { pane.agents.reset(); pane.session.stop() }
            ConfigurationStore.shared.update { $0 = original }
        }
        func ours() -> [UUID] { AgentDirectory.shared.waiting.paneIDs.filter { [firstID, secondID].contains($0) } }
        try await send(osc("7501;state=blocked:kind=question"), to: first)
        let start = try #require(AgentDirectory.shared.waiting.startedAt(for: firstID))
        try await send(osc("7501;state=blocked:kind=permission"), to: first)
        #expect(AgentDirectory.shared.waiting.startedAt(for: firstID) == start)
        try await send(osc("7501;state=blocked:id=x:app=evil"), to: first)
        try await send(osc("7501;state=blocked:kind=question"), to: second)
        #expect(ours() == [firstID, secondID])
        // The agent leaves waiting and comes back between two reads. The
        // forged record still waiting must not make that the same wait.
        try await send(osc("7501;state=working") + osc("7501;state=blocked:kind=permission"), to: first)
        #expect(ours() == [secondID, firstID])
        let restarted = try #require(AgentDirectory.shared.waiting.startedAt(for: firstID))
        #expect(restarted > start)
    }

    @Test func agentStatusOffShowsNothingAndStillQueuesNoForgedWait() async throws {
        let original = ConfigurationStore.shared.configuration
        ConfigurationStore.shared.update { $0.agentStatus = false }
        let pane = try pane(Self.program(("zsh", nil)))
        defer {
            pane.agents.reset(); pane.session.stop()
            ConfigurationStore.shared.update { $0 = original }
        }
        try await send(osc("7501;state=blocked:kind=permission"), to: pane)
        #expect(pane.agents.status == nil)
        #expect(!pane.agents.statusIsUnverified)
        #expect(!pane.taskNotifier.programBlocked)
        #expect(!AgentDirectory.shared.waiting.paneIDs.contains(pane.taskNotifier.paneID))

        pane.agents.reporter = { _ in Self.program(("claude", nil)) }
        try await send(osc("7501;state=working") + osc("7501;state=blocked:kind=permission"), to: pane)
        #expect(AgentDirectory.shared.waiting.paneIDs.contains(pane.taskNotifier.paneID))
        #expect(AgentDirectory.entries(of: [pane]).isEmpty)
        #expect(AgentDirectory.waitingScreen(for: pane.taskNotifier.paneID) == nil)
    }

    @Test func agentsAreNamedByAnExecutableOrAnInstalledCommand() {
        func agent(_ members: (String, String?)..., configured: String = "") -> Bool {
            PaneAgents.isAgent(ForegroundProgram(members: members.map { .init(name: $0.0, entryPoint: $0.1) }),
                configured: configured)
        }
        #expect(agent(("claude", nil)))
        #expect(agent(("codex-aarch64-apple-darwin", nil)))
        #expect(agent(("gemini-cli", nil)))
        #expect(agent(("agy", nil)))
        #expect(agent(("AGY", "/tmp/agy")), "the executable's own spelling")
        #expect(agent(("antigravity", nil)))
        #expect(agent(("Node", "/opt/homebrew/bin/Antigravity")))
        #expect(agent(("node", "/opt/homebrew/bin/codex")))
        #expect(agent(("node", "/opt/homebrew/bin/agy")))
        #expect(agent(("bash", nil), ("antigravity", nil)), "Homebrew's wrapper execs antigravity")
        #expect(agent(("node", "/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js")))
        #expect(agent(("node", "/opt/homebrew/lib/node_modules/.bin/codex")))
        #expect(agent(("node", NSHomeDirectory() + "/.npm-global/lib/node_modules/claude-code/cli.js")))
        #expect(agent(("node", NSHomeDirectory() + "/.bun/install/global/node_modules/.bin/agy")))
        #expect(agent(("node", NSHomeDirectory() + "/.npm/_npx/1/node_modules/.bin/claude")))
        #expect(agent(("op", nil), ("claude", nil)), "an agent behind a wrapper")
        #expect(agent(("node", "/opt/homebrew/bin/claude")))
        #expect(agent(("node", "/usr/local/bin/codex")))
        #expect(agent(("node", NSHomeDirectory() + "/.local/bin/agy")))
        #expect(agent(("node", NSHomeDirectory() + "/.npm-global/bin/antigravity")))
        #expect(agent(("bun", NSHomeDirectory() + "/.bun/bin/claude")))
        #expect(agent(("my-agent", nil), configured: "my-agent"))
        #expect(agent(("python3", "/opt/homebrew/bin/my-agent"), configured: "my-agent"))
        #expect(!agent(("python3", "/opt/tools/bin/my-agent"), configured: "my-agent"),
            "a bin directory that is not a known install")
        #expect(!agent(("python3", "/tmp/my-agent"), configured: "my-agent"), "a script, not an installed command")
        #expect(!agent(("node", "/tmp/x/bin/claude")))
        #expect(!agent(("node", "/tmp/node_modules/claude")))
        #expect(!agent(("node", NSHomeDirectory() + "/Downloads/node_modules/agy")))
        #expect(!agent(("node", NSHomeDirectory() + "/project/node_modules/.bin/claude")),
            "a project-local install is not a global one")
        #expect(!agent(("python3", NSHomeDirectory() + "/Downloads/bin/agy")))
        #expect(!agent(("node", "/Users/me/Downloads/bin/agy")))
        #expect(!agent(("node", "bin/claude")), "a relative path is a project's own")
        #expect(!PaneAgents.isAgent(nil, configured: ""))
        #expect(!agent(("zsh", nil)))
        #expect(!agent(("cat", nil)))
        #expect(!agent(("ssh", nil)), "a remote pane cannot name the program that reported")
        #expect(!agent(("node", "/Users/me/projects/claude/server.js")))
        #expect(!agent(("node", "scripts/claude.js")))
        #expect(!agent(("node", "scripts/claude")), "a script named after an agent is not one")
        #expect(!agent(("python3", "gemini")), "nor is a module")
        #expect(!agent(("node", "/tmp/agy")), "a script named agy is not an installed command")
        #expect(!agent(("python3", "antigravity")))
        #expect(!agent(("node", nil)))
    }

    /// The allowlist is the path after `.` / `..` and symlinks are resolved.
    /// A string prefix of an allowed directory is not enough.
    @Test func nodeModulesAllowlistRejectsDotDotAndSymlinkEscapes() throws {
        let fileManager = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let npm = home.appendingPathComponent(".npm")
        let npx = npm.appendingPathComponent("_npx")
        let npmExisted = fileManager.fileExists(atPath: npm.path)
        let npxExisted = fileManager.fileExists(atPath: npx.path)
        let outside = fileManager.temporaryDirectory
            .appendingPathComponent("corta-agent-outside-\(UUID().uuidString)")
        let linkRoot = npx.appendingPathComponent("corta-agent-link-\(UUID().uuidString)")
        defer {
            try? fileManager.removeItem(at: linkRoot)
            try? fileManager.removeItem(at: outside)
            if !npxExisted { try? fileManager.removeItem(at: npx) }
            if !npmExisted { try? fileManager.removeItem(at: npm) }
        }
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        let bin = linkRoot.appendingPathComponent("node_modules/.bin")
        try fileManager.createDirectory(at: bin, withIntermediateDirectories: true)
        let target = outside.appendingPathComponent("claude")
        fileManager.createFile(atPath: target.path, contents: Data())
        try fileManager.createSymbolicLink(
            at: bin.appendingPathComponent("claude"), withDestinationURL: target)

        func agent(_ entry: String) -> Bool {
            PaneAgents.isAgent(
                ForegroundProgram(members: [.init(name: "node", entryPoint: entry)]), configured: "")
        }
        #expect(!agent("/opt/homebrew/lib/node_modules/../../../tmp/claude"), "a .. walk leaves the prefix")
        #expect(!agent("/opt/homebrew/lib/node_modules_extra/.bin/claude"), "the prefix ends on a component")
        #expect(!agent(bin.appendingPathComponent("claude").path), "a symlink out of the cache is not the cache")
        #expect(agent("/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js"))
        #expect(agent(NSHomeDirectory() + "/.npm/_npx/1/node_modules/.bin/claude"))
    }

    /// A global bin name is often a symlink into `lib/node_modules` or Cellar.
    /// The bin directory is trusted without following the link, which is what
    /// keeps `/opt/homebrew/bin/<tool>` an install after that link is resolved
    /// by the filesystem. The package under the global `node_modules` is an
    /// install on its own.
    @Test func aGlobalBinSymlinkIntoNodeModulesStaysAnInstall() throws {
        let fileManager = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let prefix = home.appendingPathComponent(".npm-global")
        let binDir = prefix.appendingPathComponent("bin")
        let packageDir = prefix.appendingPathComponent("lib/node_modules/claude-code")
        let prefixExisted = fileManager.fileExists(atPath: prefix.path)
        let packageExisted = fileManager.fileExists(atPath: packageDir.path)
        try fileManager.createDirectory(at: packageDir, withIntermediateDirectories: true)
        let target = packageDir.appendingPathComponent("cli.js")
        if !packageExisted { fileManager.createFile(atPath: target.path, contents: Data()) }
        try fileManager.createDirectory(at: binDir, withIntermediateDirectories: true)
        let linkName = ["claude", "agy", "codex"].first {
            !fileManager.fileExists(atPath: binDir.appendingPathComponent($0).path)
        }
        let link = linkName.map { binDir.appendingPathComponent($0) }
        if let link {
            try fileManager.createSymbolicLink(at: link, withDestinationURL: target)
        }
        defer {
            if let link { try? fileManager.removeItem(at: link) }
            if !packageExisted { try? fileManager.removeItem(at: packageDir) }
            if !prefixExisted { try? fileManager.removeItem(at: prefix) }
        }

        func agent(_ entry: String) -> Bool {
            PaneAgents.isAgent(
                ForegroundProgram(members: [.init(name: "node", entryPoint: entry)]), configured: "")
        }
        if let link {
            #expect(agent(link.path), "the bin symlink into lib/node_modules stays an install")
        }
        #expect(agent(target.path), "the global package is an install after its own path is resolved")
        #expect(agent("/opt/homebrew/bin/codex"), "a Homebrew bin entry is not symlink-resolved")

        let brewLib = URL(fileURLWithPath: "/opt/homebrew/lib/node_modules/claude-code")
        let brewBin = URL(fileURLWithPath: "/opt/homebrew/bin/codex")
        let brewBinExisted = fileManager.fileExists(atPath: brewBin.path)
        let brewLibExisted = fileManager.fileExists(atPath: brewLib.path)
        let brewReady = !brewBinExisted
            && (try? fileManager.createDirectory(at: brewLib, withIntermediateDirectories: true)) != nil
            && (brewLibExisted || fileManager.createFile(
                atPath: brewLib.appendingPathComponent("cli.js").path, contents: Data()))
            && (try? fileManager.createDirectory(
                at: brewBin.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil
            && (try? fileManager.createSymbolicLink(
                at: brewBin, withDestinationURL: brewLib.appendingPathComponent("cli.js"))) != nil
        defer {
            if brewReady { try? fileManager.removeItem(at: brewBin) }
            if brewReady, !brewLibExisted { try? fileManager.removeItem(at: brewLib) }
        }
        if brewReady {
            #expect(agent(brewBin.path), "a /opt/homebrew/bin symlink into lib/node_modules")
        }
    }
}
