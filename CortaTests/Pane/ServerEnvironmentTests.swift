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
}
