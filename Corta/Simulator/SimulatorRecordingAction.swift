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
import Foundation

@MainActor
protocol SimulatorSidebarRecorder: AnyObject {
    func state(_ udid: String, owner: String) -> String
    func start(
        _ udid: String, owner: String, out: String?, completion: ((Result<URL, Error>) -> Void)?
    ) async throws
    func finish(_ udid: String, owner: String, retry: Bool, out: String?) async throws -> URL
    func retryID(_ udid: String, owner: String) -> UUID?
    func cancelRetry(_ udid: String, owner: String, id: UUID) -> Bool
    func stopAll(pane: String?, includeSidebar: Bool)
}

extension SimulatorSidebarRecorder {
    func retryID(_ udid: String, owner: String) -> UUID? { nil }
    func cancelRetry(_ udid: String, owner: String, id: UUID) -> Bool { false }
}

extension SimulatorRecordings: SimulatorSidebarRecorder {}

enum SimulatorRecordingAction {
    case start, stop, saving, retry, busy

    var isEnabled: Bool { self == .start || self == .stop || self == .retry }

    var symbol: String {
        switch self {
        case .start: "record.circle"
        case .stop: "stop.circle.fill"
        case .saving: "hourglass"
        case .retry: "arrow.clockwise.circle"
        case .busy: "clock"
        }
    }

    var help: String {
        switch self {
        case .start: L10n.text("simulator.sidebar.recordStart")
        case .stop: L10n.text("simulator.sidebar.recordStop")
        case .saving: L10n.text("simulator.sidebar.recordSaving")
        case .retry: L10n.text("simulator.sidebar.recordRetry")
        case .busy: L10n.text("simulator.sidebar.recordBusy")
        }
    }
}

extension SimulatorSidebarModel {
    var deviceDisplayWaiting: Bool {
        isLeavingNativeDisplay || waitingForDisplay || (showsWaitingPlaceholder && !isPresenting && previewImage == nil)
    }

    var recordingAction: SimulatorRecordingAction {
        if let recordingRequest { return recordingRequest == .start ? .busy : .saving }
        return availableRecordingAction
    }

    var availableRecordingAction: SimulatorRecordingAction {
        _ = recordingRevision // Export failure mutates a session in place.
        guard let id = device?.udid else { return .busy }
        switch recordings.state(id, owner: recordingOwner) {
        case "idle", "saved":
            return isActiveBooted && !isChangingHinge && !deviceDisplayWaiting ? .start : .busy
        case "recording": return isRecording ? .stop : .saving
        case "saving": return .saving
        case "failed": return .retry
        default: return .busy
        }
    }

    var showsRecordingControl: Bool {
        isActiveBooted || [.retry, .saving, .stop].contains(recordingAction)
    }

    // Shutdown can finalize a pending export. Never initiate it for another owner.
    var canShutdownDevice: Bool {
        guard let target = actionTarget else { return false }
        return recordings.state(target.udid, owner: recordingOwner) != "busy"
    }

    var recordingBlocksPose: Bool {
        guard let id = device?.udid else { return false }
        return isRecording || recordingRequest != nil
            || !["idle", "saved"].contains(recordings.state(id, owner: recordingOwner))
    }

    var recordingRecoveryIssue: SimulatorIssue? {
        guard recordingAction == .retry, let id = device?.udid else { return nil }
        return recordingRecovery[id]
    }

    var recordingRetryID: UUID? {
        guard recordingAction == .retry, let udid = device?.udid else { return nil }
        return recordings.retryID(udid, owner: recordingOwner)
    }

    @discardableResult
    func cancelRecordingRetry(_ id: UUID) -> Bool {
        guard recordingRetryID == id, let udid = device?.udid,
            recordings.cancelRetry(udid, owner: recordingOwner, id: id) else { return false }
        recordingSessions[udid] = nil
        recordingRecovery[udid] = nil
        recordingRevision &+= 1
        isRecording = false
        if actionIssue?.context == .record { hidError = nil }
        return true
    }

    var recordingHelp: String {
        let action = recordingAction
        guard let details = recordingRecoveryIssue?.details else {
            return action.help
        }
        return action.help + "\n" + details
    }

    // The session dictionary is observable, its individual entries are not.
    // Only a visible Stop button needs to detect an automatic export in progress.
    func observeAutomaticSave() async {
        let target = recordingTarget
        while recordingAction == .stop {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard !Task.isCancelled, recordingTarget == target else { return }
            if availableRecordingAction == .saving { isRecording = false }
        }
    }
}
