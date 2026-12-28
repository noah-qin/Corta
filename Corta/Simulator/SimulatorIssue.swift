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

import CortaIPC
import SwiftUI

/// Keep tool diagnostics available without presenting CLI instructions as UI actions.
struct SimulatorIssue {
    enum Context: String {
        case apps, create, inspector, record
    }

    let context: Context
    let summary: String
    let details: String?
    let installedWithoutLaunch: Bool

    init(_ summary: String) {
        context = .inspector
        self.summary = summary
        details = nil
        installedWithoutLaunch = false
    }

    init(_ error: any Error, context: Context) {
        self.context = context
        let ipc = error as? CortaIPCError
        installedWithoutLaunch = ipc?.code == "INSTALLED_PACKAGE_UNKNOWN"
        let key = switch ipc?.code {
        case "INSTALLED_PACKAGE_UNKNOWN": "simulator.apps.android.installedPackageUnknown"
        case "RECORD_EXPORT_FAILED": "simulator.error.export"
        case "ANDROID_SDK_MISSING": "simulator.error.sdk"
        case "ADB_LOCATION_FAILED": "simulator.error.location"
        case "NO_BOOTED_DEVICE": "simulator.error.device"
        default: "simulator.error.\(context.rawValue)"
        }
        summary = L10n.text(key)
        details = installedWithoutLaunch ? nil : (ipc?.message ?? error.localizedDescription)
    }
}

struct SimulatorIssueView: View {
    let issue: SimulatorIssue

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: issue.summary)
                .foregroundStyle(CortaDesign.Colors.statusError)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let details = issue.details {
                DisclosureGroup(L10n.text("simulator.error.details")) {
                    ScrollView {
                        Text(verbatim: details)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 84)
                }
            }
        }
        .font(.system(size: 11))
    }
}
