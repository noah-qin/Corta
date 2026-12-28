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
import Observation

/// Read failures leave individual settings unknown. Location has no getter,
/// so only an acknowledged command can select a location in this session.
@MainActor
@Observable
final class SimulatorInspectorSession {
    enum Change: Equatable {
        case appearance(SimulatorAppearance)
        case contentSize(SimulatorContentSize)
        case contrast(Bool)
        case motion(Bool)
        case location(String, String?)
    }

    private(set) var confirmed = SimulatorInspectorState()
    private(set) var locationID: String?
    private(set) var pending: Change?
    private(set) var isLoading = false
    private(set) var failure: (change: Change, error: any Error)?
    var sizeDraft: SimulatorContentSize?
    var locationDraft: String? {
        didSet {
            // A retry must never submit coordinates from an older edit.
            if case .location = failure?.change, oldValue != locationDraft { failure = nil }
        }
    }
    private(set) var device: String?
    private var revision = 0
    private var work: Task<Void, Never>?

    var needsRead: Bool {
        confirmed.appearance == nil || confirmed.contentSize == nil ||
            confirmed.increaseContrast == nil || confirmed.reduceMotion == nil
    }

    func close() {
        work?.cancel()
        work = nil
        revision += 1
        device = nil
        confirmed = SimulatorInspectorState()
        locationID = nil
        pending = nil
        isLoading = false
        failure = nil
        sizeDraft = nil
        locationDraft = nil
    }

    @discardableResult
    func load(_ udid: String, read: @escaping @MainActor () async -> SimulatorInspectorState) -> Task<Void, Never>? {
        if device != udid { close() }
        guard pending == nil else { return nil }
        device = udid
        isLoading = true
        work?.cancel()
        revision += 1
        let request = revision
        work = Task {
            guard !Task.isCancelled else { return }
            let result = await read()
            guard revision == request else { return }
            confirmed = result
            isLoading = false
            work = nil
        }
        return work
    }

    /// Serialize commands at admission. Cancellation alone can't stop a tool
    /// that has already accepted a write, including a write to the same UDID.
    @discardableResult
    func apply(
        _ change: Change, to udid: String,
        write: @escaping @MainActor () async throws -> Void,
        didCommit: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        guard device == udid, !isLoading, pending == nil else { return nil }
        pending = change
        failure = nil
        sizeDraft = nil
        let request = revision
        work = Task {
            guard !Task.isCancelled else { return }
            do {
                try await write()
                guard revision == request else { return }
                commit(change)
                didCommit()
            } catch {
                guard revision == request else { return }
                failure = (change, error)
            }
            guard revision == request else { return }
            pending = nil
            work = nil
        }
        return work
    }

    private func commit(_ change: Change) {
        switch change {
        case .appearance(let value): confirmed.appearance = value
        case .contentSize(let value): confirmed.contentSize = value
        case .contrast(let value): confirmed.increaseContrast = value
        case .motion(let value): confirmed.reduceMotion = value
        case .location(let id, _):
            locationID = id
            locationDraft = nil
        }
    }
}
