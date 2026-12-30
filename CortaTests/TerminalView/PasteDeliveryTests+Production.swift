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
import Foundation
import Testing

@testable import Corta
@testable import CortaTerminal

extension PasteDeliveryTests {
    @Test func productionPasteRequiresConsentEvenWhenOrdinaryWarningsAreSuppressed() throws {
        let (host, session) = try live()
        defer { session.stop() }
        let log = Log()
        host.protectedDestination = .connected("api", .production)
        host.commands.suppressPasteWarnings = true
        var prompts = 0
        host.commands.pasteWarningAnswer = { _ in prompts += 1; return false }
        paste("one line", into: host, log: log)
        #expect(prompts == 1 && log.discarded == 1 && log.sent == 0)
        host.commands.pasteWarningAnswer = { _ in prompts += 1; return true }
        paste("one line", into: host, log: log)
        #expect(prompts == 2 && log.discarded == 1 && log.sent == 1)
    }

    @Test func productionPasteDoesNotFollowAChangedTarget() throws {
        let (host, session) = try live()
        defer { session.stop() }
        let log = Log()
        host.protectedDestination = .connected("api", .production)
        host.commands.pasteWarningAnswer = { [weak host] _ in
            host?.protectedDestination = .connected("db", .production)
            return true
        }
        paste("testing", into: host, log: log)
        #expect(log.discarded == 1 && log.sent == 0)
        host.commands.deliver("new destination", risks: [], delivery: delivery(session, log: log))
        #expect(log.discarded == 2 && log.sent == 0)
    }

    @Test func unknownRemoteCannotInheritConsentFromAnotherJob() throws {
        let (host, session) = try live()
        defer { session.stop() }
        let log = Log()
        host.protectedDestination = .uncertain(nil, protect: true)
        var previous = delivery(session, log: log)
        previous.protectedTarget = host.protectedDestination
        host.commands.deliver("unknown group", risks: [], delivery: previous)
        #expect(log.discarded == 1 && log.sent == 0)
        let current = try #require(host.commands.dropInputContext)
        previous.protectedContext = .init(session: session.id, foregroundGroup: current.foregroundGroup &+ 1)
        host.commands.deliver("same label, different job", risks: [], delivery: previous)
        #expect(log.discarded == 2 && log.sent == 0)
        previous.protectedContext = current
        host.commands.deliver("same job", risks: [], delivery: previous)
        #expect(log.discarded == 2 && log.sent == 1)
    }

    @Test func ordinaryPasteSuppressionIsScopedToOnePaneAndNeverBypassesProtectedTargets() throws {
        let (suppressedHost, suppressedSession) = try live()
        let (siblingHost, siblingSession) = try live()
        defer {
            suppressedSession.stop()
            siblingSession.stop()
        }
        var suppressedPrompts = 0
        var siblingPrompts = 0
        suppressedHost.commands.suppressPasteWarnings = true
        suppressedHost.commands.pasteWarningAnswer = { _ in suppressedPrompts += 1; return false }
        siblingHost.commands.pasteWarningAnswer = { _ in siblingPrompts += 1; return false }

        let suppressedLog = Log()
        paste("sudo echo one\ntwo", into: suppressedHost, log: suppressedLog)
        #expect(suppressedPrompts == 0 && suppressedLog.sent == 1 && suppressedLog.discarded == 0)

        let siblingLog = Log()
        paste("sudo echo one\ntwo", into: siblingHost, log: siblingLog)
        #expect(!siblingHost.commands.suppressPasteWarnings)
        #expect(siblingPrompts == 1 && siblingLog.sent == 0 && siblingLog.discarded == 1)

        suppressedHost.protectedDestination = .connected("api", .production)
        let protectedLog = Log()
        paste("one line", into: suppressedHost, log: protectedLog)
        #expect(suppressedPrompts == 1 && protectedLog.sent == 0 && protectedLog.discarded == 1)
    }
}
