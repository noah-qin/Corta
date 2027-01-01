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

import CortaTerminal
import Foundation
import Testing

@testable import Corta

@MainActor
@Suite("Server environment safeguards")
struct ServerEnvironmentTests {
    @Test func roundTripRulesAndRejectInvalidInput() throws {
        let value = "production:Api.Example., staging:preview"
        let parsed = Configuration.parse("server-environments = \(value)\n")
        let rules = parsed.configuration.serverEnvironments
        #expect(rules.serialized == "production:api.example, staging:preview")
        #expect(Configuration.parse(parsed.configuration.serialized()).configuration.serverEnvironments == rules)
        #expect(Configuration().serverEnvironments.serialized == "none")
        for invalid in ["production:*", "production:-o", "production:user@api", "prod:api",
                        "production:api,staging:API", "staging:", "production:a\nb", "production:a,"] {
            #expect(ServerEnvironments(invalid) == nil)
        }
    }

    @Test func reportsCannotDowngradeOrGrantATrustedIdentity() throws {
        let rules = try #require(ServerEnvironments("production:api, staging:preview"))
        let live = rules.destination(.connected(target: "alice@API:2222", directory: nil), reportedHost: "preview")
        #expect(live.badge == "PRODUCTION")
        #expect(live.needsConfirmation)
        #expect(live.challenge?.contains("alice@API:2222") == true)
        let reported = rules.destination(.remote(host: "preview", directory: "/tmp", provenance: .osc7))
        #expect(reported == .uncertain("preview", protect: true))
        #expect(reported.needsConfirmation)
        #expect(rules.destination(.remoteUnknown(provenance: .foregroundProcess)).needsConfirmation)
        #expect(rules.destination(.unknown).needsConfirmation)
        #expect(!rules.destination(.local).needsConfirmation)
        #expect(!ServerEnvironments().destination(.unknown).needsConfirmation)
    }

    @Test func uploadsNameTheActionAndKeepTheSameProtectionAsPaste() throws {
        let rules = try #require(ServerEnvironments("production:api, staging:preview"))
        let target = "alice@API:2222"
        let live = rules.destination(.connected(target: target, directory: nil))
        #expect(live.uploadChallenge == L10n.format("remoteEdit.confirmProductionUpload", target))
        #expect(live.challenge == L10n.format("environment.confirm", target))
        #expect(live.uploadChallenge != live.challenge)

        let unknown = rules.destination(.unknown)
        #expect(unknown.uploadChallenge == L10n.text("remoteEdit.confirmUnverifiedUpload"))
        #expect(unknown.uploadChallenge != unknown.challenge)
        #expect(rules.destination(.connected(target: "preview", directory: nil)).uploadChallenge == nil)
        #expect(rules.destination(.local).uploadChallenge == nil)
        #expect(ServerEnvironments().destination(.unknown).uploadChallenge == nil)
    }

    @Test func checkAgainWhenHostChangesAndOnlyMatchWholeNames() throws {
        let rules = try #require(ServerEnvironments("production:api, staging:preview"))
        let staging = PaneRemoteState.connected(target: "preview", directory: nil)
        let destination = rules.destination(staging)
        #expect(destination.badge == "STAGING")
        #expect(!destination.needsConfirmation)
        #expect(rules.destination(staging, reportedHost: "api").needsConfirmation)
        #expect(rules.destination(.connected(target: "api.test", directory: nil)).badge == nil)
        #expect(rules.destination(.connected(target: "api", directory: nil)) != destination)
        #expect(rules.destination(.connected(target: "api", directory: nil)).needsConfirmation)
    }

    @Test func reportedNamesOutsideSSHGrammarStillInvalidateStaging() throws {
        var terminal = Terminal(rows: 2, columns: 30, scrollbackLimit: 0)
        terminal.feed(Array("\u{1B}]1337;RemoteHost=alice@api:22\u{7}".utf8))
        let host = try #require(terminal.remoteContext?.host)
        #expect(host == "api:22")
        #expect(SSHTarget.named(host) == nil)
        let staging = PaneRemoteState.connected(target: "preview", directory: nil)
        let rules = try #require(ServerEnvironments("production:api, staging:preview"))
        #expect(rules.destination(staging, reportedHost: host) == .uncertain(host, protect: true))
        #expect(rules.destination(staging, reportedHost: "PREVIEW.") == rules.destination(staging))
        #expect(rules.destination(.local, reportedHost: host) == .local)
        let stagingOnly = try #require(ServerEnvironments("staging:preview"))
        #expect(stagingOnly.destination(staging, reportedHost: host) == .uncertain(host, protect: false))
    }

    @Test func renamedTabKeepsWarningOutOfItsEditableName() throws {
        let rules = try #require(ServerEnvironments("production:api, staging:preview"))
        let destination = rules.destination(.connected(target: "api -i /keys/id", directory: nil))
        var tab = TabStripItem(id: "one", programs: [.terminal], name: "dev", context: "", toolTip: "",
                               environmentPrefix: destination.titlePrefix)
        #expect(tab.name == "dev")
        #expect(tab.displayedName == "[PRODUCTION] dev")
        #expect(TabItemView.accessibilityTitle(for: tab) == "[PRODUCTION] dev")
        tab.environmentPrefix = rules.destination(.local).titlePrefix
        #expect(tab.title == "dev")
    }

    private struct ParseCase {
        let input: String
        let error: ServerEnvironments.ParseError
        let fragment: String
    }

    @Test func parseErrorsIdentifyTheOffendingFragmentAndReason() {
        let cases: [ParseCase] = [
            .init(input: "staging:preview, prod:api",
                  error: .invalidTier(tier: "prod", fragment: "prod:api"), fragment: "prod:api"),
            .init(input: "production:api, staging:",
                  error: .emptyHost(fragment: "staging:"), fragment: "staging:"),
            .init(input: "production:Api., staging:api",
                  error: .duplicateHost(canonical: "api", fragment: "staging:api"), fragment: "staging:api"),
            .init(input: "production:api,",
                  error: .emptyRule(fragment: "production:api,"), fragment: "production:api,"),
            .init(input: "production:*.example",
                  error: .wildcardNotAllowed(host: "*.example", fragment: "production:*.example"), fragment: "*"),
            .init(input: "production:user@api",
                  error: .userNotAllowed(host: "user@api", fragment: "production:user@api"), fragment: "user@api"),
            .init(input: "production:-o",
                  error: .invalidHost(host: "-o", fragment: "production:-o"), fragment: "-o"),
            .init(input: "production-api",
                  error: .missingColon(fragment: "production-api"), fragment: "production-api"),
        ]
        for sample in cases {
            let result = ServerEnvironments.parse(sample.input)
            #expect(result == .failure(sample.error))
            if case .failure(let error) = result {
                #expect(error.message.contains(sample.fragment))
            }
        }
    }

    @Test func sessionSeparatesSyntaxFromWriteFailurePreservesInputAndEchoesNormalized() throws {
        let initial = try #require(ServerEnvironments("staging:preview"))
        let session = ServerEnvironmentsSession(current: initial)

        // Syntax error: no save called, input and lastSaved preserved.
        var saveCalls = 0
        session.updateDraft("staging:preview, badtier:api")
        #expect(!session.submit { _ in saveCalls += 1; return true })
        #expect(saveCalls == 0)
        #expect(session.input == "staging:preview, badtier:api")
        #expect(session.lastSaved == initial)
        guard case .syntaxError(let syntaxError) = session.status else {
            Issue.record("expected syntaxError"); return
        }
        #expect(syntaxError.message.contains("badtier:api"))

        // Write failure: valid draft, save attempted and failed, distinct error, input & lastSaved preserved.
        session.updateDraft("production:Api.Example., staging:preview")
        #expect(!session.submit { _ in saveCalls += 1; return false })
        #expect(saveCalls == 1)
        #expect(session.input == "production:Api.Example., staging:preview")
        #expect(session.lastSaved == initial)
        #expect(session.status == .writeFailed(L10n.text("environment.writeFailed")))
        #expect(L10n.text("environment.writeFailed") != syntaxError.message)

        // Cancel restores lastSaved without writing.
        session.cancel()
        #expect(session.input == initial.serialized && session.lastSaved == initial && session.status == .idle)

        // Valid save echoes normalized serialized rules.
        session.updateDraft("production:Api.Example., staging:preview")
        #expect(session.submit { _ in saveCalls += 1; return true })
        #expect(saveCalls == 2)
        #expect(session.input == "production:api.example, staging:preview")
        #expect(session.lastSaved.serialized == "production:api.example, staging:preview")
    }

    enum DraftRecovery: CaseIterable {
        case cancel, correct, unrelatedPendingEdit
    }

    private func checkInvalidDrafts(
        _ session: ServerEnvironmentsSession, store: ConfigurationStore, file: URL, original: Data
    ) throws {
        for invalid in ["production:api, staging:API", "production:api, unknown:beta"] {
            session.updateDraft(invalid)
            #expect(!session.submit(to: store))
            #expect(session.input == invalid)
            #expect(try Data(contentsOf: file) == original)
            #expect(!store.hasPendingEdits)
        }
    }

    @Test(arguments: DraftRecovery.allCases)
    func failedEnvironmentDraftStaysInDialog(_ recovery: DraftRecovery) async throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            chmod(directory.path, 0o700)
            try? fileManager.removeItem(at: directory)
        }
        let file = directory.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file)
        let session = ServerEnvironmentsSession(current: store.configuration.serverEnvironments)
        let seed = "production:api, staging:preview"
        session.updateDraft(seed)
        try #require(session.submit(to: store))
        let original = try Data(contentsOf: file)
        #expect(ConfigurationStore(fileURL: file).configuration.serverEnvironments.serialized == seed)

        try checkInvalidDrafts(session, store: store, file: file, original: original)

        try #require(chmod(directory.path, 0o500) == 0)
        let split = !store.configuration.bestFitSplit
        if recovery == .unrelatedPendingEdit {
            try #require(!store.update(undoManager: nil) { $0.bestFitSplit = split })
            try #require(store.hasPendingEdits)
        }
        session.updateDraft("staging:api")
        #expect(!session.submit(to: store))
        #expect(session.status == .writeFailed(L10n.text("environment.writeFailed")))
        #expect(session.input == "staging:api")
        #expect(session.lastSaved.serialized == seed)
        #expect(store.configuration.serverEnvironments.serialized == seed)
        #expect(try Data(contentsOf: file) == original)
        #expect(store.hasPendingEdits == (recovery == .unrelatedPendingEdit))

        try #require(chmod(directory.path, 0o700) == 0)
        switch recovery {
        case .cancel, .unrelatedPendingEdit:
            session.cancel()
            #expect(session.input == seed)
            #expect(store.retryPendingEdits())
            await store.waitForIdle()
            let reopened = ConfigurationStore(fileURL: file).configuration
            #expect(reopened.serverEnvironments.serialized == seed)
            if recovery == .unrelatedPendingEdit {
                #expect(reopened.bestFitSplit == split)
            }
        case .correct:
            session.updateDraft("production:fixed")
            #expect(session.submit(to: store))
            let reopened = ConfigurationStore(fileURL: file).configuration
            #expect(reopened.serverEnvironments.serialized == "production:fixed")
        }
        #expect(!store.hasPendingEdits)
    }

    @Test func matchFeedbackNeverMarksUnmatchedOrUnverifiedAsTrusted() throws {
        let rules = try #require(ServerEnvironments("production:api, staging:preview"))
        #expect(rules.matchFeedback(forHost: "API.") == .matched(host: "api", tier: .production, protectsUnknown: true))
        #expect(rules.matchFeedback(forHost: "preview") == .matched(
            host: "preview", tier: .staging, protectsUnknown: true))

        let unmatched = rules.matchFeedback(forHost: "sandbox.example")
        #expect(unmatched == .unmatched(host: "sandbox.example", protectsUnknown: true))
        #expect(unmatched.message == L10n.format("environment.match.unmatchedProtected", "sandbox.example"))

        let unverified = rules.matchFeedback(forHost: "preview", verified: false)
        #expect(unverified == .unverified(rawHost: "preview", protectsUnknown: true))
        #expect(unverified.message == L10n.format("environment.match.unverifiedProtected", "preview"))

        let nonSSHGrammar = rules.matchFeedback(forHost: "api:22")
        #expect(nonSSHGrammar == .unverified(rawHost: "api:22", protectsUnknown: true))

        let stagingOnly = try #require(ServerEnvironments("staging:preview"))
        let unmatchedNoProd = stagingOnly.matchFeedback(forHost: "other")
        #expect(unmatchedNoProd == .unmatched(host: "other", protectsUnknown: false))
        #expect(unmatchedNoProd.message.lowercased().contains("not marked as trusted")
            || unmatchedNoProd.message.contains("未被标记为可信"))
    }
}
