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
struct RemoteSuggestionTests {
    @Test func arrowsDescribeOnlyNewVisibleSuggestions() {
        let target = SSHTarget(host: "box", user: "deploy", port: 2222, identityFile: "/tmp/deploy_key")
        let recent = RemoteConnectForm.Suggestion.recent(target)
        let alias = RemoteConnectForm.Suggestion.alias("lab")
        let rows = [recent, alias]
        #expect(RemoteConnectForm.changedSuggestion(in: [], from: nil, by: 1) == nil)
        #expect(RemoteConnectForm.changedSuggestion(in: rows, from: nil, by: 1) == recent)
        #expect(RemoteConnectForm.changedSuggestion(in: rows, from: nil, by: -1) == alias)
        #expect(RemoteConnectForm.changedSuggestion(in: rows, from: recent, by: -1) == nil)
        #expect(RemoteConnectForm.changedSuggestion(in: rows, from: recent, by: 1) == alias)
        #expect(RemoteConnectForm.changedSuggestion(in: rows, from: alias, by: 1) == nil)
        #expect(RemoteConnectForm.changedSuggestion(in: [alias], from: recent, by: 1) == alias)
        #expect(alias.description(with: "") == "lab")
        let detail = RemoteConnectSuggestionList.recentDetails(target, lastUsed: nil, now: Date())
        #expect(recent.description(with: detail.full) == "deploy@box:2222\n" + detail.full)
    }
}
