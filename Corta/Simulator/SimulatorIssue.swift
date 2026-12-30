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
        case apps, create, deviceFolder, inspector, record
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

    init(missingFolderFor device: String, path: String? = nil) {
        context = .deviceFolder
        summary = path == nil
            ? L10n.format("simulator.error.avdFolder", device)
            : L10n.format("simulator.error.deviceFolder", device)
        details = path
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

/// Keep the device viewport stable when a long diagnostic or recovery path is opened.
struct SimulatorSidebarNotice: View {
    let issue: SimulatorIssue
    let model: SimulatorSidebarModel
    @State private var showingDetails = false
    @State private var confirmation: UUID?

    var body: some View {
        Button {
            showingDetails.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(CortaDesign.Colors.statusError)
                Text(verbatim: issue.summary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.primary.opacity(0.055), in: .rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .help(L10n.text("simulator.error.details"))
        .accessibilityHint(L10n.text("simulator.error.details"))
        .popover(isPresented: $showingDetails) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.text("simulator.error.details")).font(.headline)
                ScrollView {
                    Text(verbatim: issue.details ?? issue.summary)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                if issue.context == .deviceFolder {
                    Button(L10n.text("simulator.sidebar.refreshDevices")) {
                        showingDetails = false
                        model.refreshMissingFolder(issue)
                    }
                    .disabled(model.isLoadingDevices || model.onRefreshDevices == nil)
                }
                if issue.context == .record, let retry = model.recordingRetryID {
                    Button(L10n.text("simulator.error.endRetry")) { confirmation = retry }
                        .confirmationDialog(
                            L10n.text("simulator.error.endRetryMessage"),
                            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                            titleVisibility: .visible, presenting: confirmation
                        ) { identifier in
                            Button(L10n.text("simulator.error.endRetry")) {
                                if model.cancelRecordingRetry(identifier) { showingDetails = false }
                            }
                            Button(L10n.text("common.cancel"), role: .cancel) {}
                        }
                }
            }
            .frame(width: 300)
            .padding()
        }
    }
}
