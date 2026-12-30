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

nonisolated enum SimulatorInspectorField: CaseIterable, Sendable {
    case appearance, contentSize, contrast, motion

    typealias Publish = @MainActor @Sendable (Self, SimulatorInspectorState) -> Void

    /// A timeout belongs to one row. Deliver each response in completion
    /// order, including an unknown value for a failed or unparseable read.
    static func readAll(
        publish: Publish,
        read: @escaping @Sendable (Self) async -> SimulatorInspectorState
    ) async {
        await withTaskGroup(of: (Self, SimulatorInspectorState).self) { group in
            for field in allCases {
                group.addTask { (field, await read(field)) }
            }
            for await (field, result) in group {
                guard !Task.isCancelled else { return }
                await publish(field, result)
            }
        }
    }
}

/// One cache per sidebar, scoped to its current boot and selection. Location
/// has no getter. Keep only the last acknowledged choice, never a draft.
@MainActor
@Observable
final class SimulatorInspectorSession {
    enum Change: Equatable {
        case appearance(SimulatorAppearance)
        case contentSize(SimulatorContentSize)
        case contrast(Bool)
        case motion(Bool)
        case slowAnimations(Bool)
        case location(String, String?)

        var field: SimulatorInspectorField? {
            switch self {
            case .appearance: .appearance
            case .contentSize: .contentSize
            case .contrast: .contrast
            case .motion, .slowAnimations: .motion
            case .location: nil
            }
        }
    }

    private(set) var confirmed = SimulatorInspectorState()
    private(set) var locationID: String?
    private(set) var customLocationText: String?
    private(set) var pending: Change?
    private(set) var failure: (change: Change, error: any Error)?
    var sizeDraft: SimulatorContentSize?
    var locationDraft: String? {
        didSet {
            // A retry must never submit coordinates from an older edit.
            if case .location = failure?.change, oldValue != locationDraft { failure = nil }
        }
    }
    private(set) var target: SimulatorActionTarget?
    private var cachedTarget: SimulatorActionTarget?
    private var refreshing = Set<SimulatorInspectorField>()
    private var revision = 0
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var isCurrent: @MainActor () -> Bool = { false }

    var isLoading: Bool { !refreshing.isEmpty }

    var needsRead: Bool {
        confirmed.appearance == nil || confirmed.contentSize == nil ||
            confirmed.increaseContrast == nil || confirmed.reduceMotion == nil
    }

    func waitingForFirstValue(_ field: SimulatorInspectorField) -> Bool {
        guard refreshing.contains(field) else { return false }
        switch field {
        case .appearance: return confirmed.appearance == nil
        case .contentSize: return confirmed.contentSize == nil
        case .contrast: return confirmed.increaseContrast == nil
        case .motion: return confirmed.reduceMotion == nil
        }
    }

    func close() {
        reader?.cancel()
        writer?.cancel()
        reader = nil
        writer = nil
        revision += 1
        target = nil
        isCurrent = { false }
        refreshing.removeAll()
        // The command may already have reached the guest. Do not serve
        // its previous value from cache while the next read is outstanding.
        if let field = pending?.field {
            merge(field, from: SimulatorInspectorState())
        } else if case .location = pending {
            locationID = nil
            customLocationText = nil
        }
        pending = nil
        failure = nil
        sizeDraft = nil
        locationDraft = nil
    }

    func invalidate() {
        close()
        cachedTarget = nil
        confirmed = SimulatorInspectorState()
        locationID = nil
        customLocationText = nil
    }

    private func accepts(_ request: Int) -> Bool {
        guard revision == request else { return false }
        guard isCurrent() else {
            invalidate()
            return false
        }
        return true
    }

    @discardableResult
    func load(
        _ selection: SimulatorActionTarget, isCurrent: @escaping @MainActor () -> Bool,
        read: @escaping @MainActor (@escaping SimulatorInspectorField.Publish) async -> Void
    ) -> Task<Void, Never>? {
        guard isCurrent() else { return nil }
        if cachedTarget != selection { invalidate() }
        guard pending == nil else { return nil }
        cachedTarget = selection
        target = selection
        self.isCurrent = isCurrent
        refreshing = Set(SimulatorInspectorField.allCases)
        reader?.cancel()
        revision += 1
        let request = revision
        reader = Task { [self] in
            guard accepts(request) else { return }
            await read { [weak self] field, response in
                guard let self, accepts(request), refreshing.remove(field) != nil else { return }
                merge(field, from: response)
            }
            guard accepts(request) else { return }
            // Discovery can fail before any individual read starts.
            for field in refreshing { merge(field, from: SimulatorInspectorState()) }
            refreshing.removeAll()
            reader = nil
        }
        return reader
    }

    private func merge(_ field: SimulatorInspectorField, from state: SimulatorInspectorState) {
        switch field {
        case .appearance: confirmed.appearance = state.appearance
        case .contentSize: confirmed.contentSize = state.contentSize
        case .contrast: confirmed.increaseContrast = state.increaseContrast
        case .motion:
            confirmed.reduceMotion = state.reduceMotion
            confirmed.slowAnimations = state.slowAnimations
        }
    }

    /// Claim the row before dispatch. Even a refresh that finishes after
    /// the write must not roll it back. Other rows can keep arriving.
    @discardableResult
    func apply(
        _ change: Change, to selection: SimulatorActionTarget,
        write: @escaping @MainActor () async throws -> Void,
        didCommit: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        guard target == selection, isCurrent(), pending == nil else { return nil }
        if let field = change.field {
            guard !waitingForFirstValue(field) else { return nil }
            refreshing.remove(field)
        }
        pending = change
        failure = nil
        sizeDraft = nil
        let request = revision
        writer = Task {
            guard accepts(request) else { return }
            do {
                try await write()
                guard accepts(request) else { return }
                commit(change)
                didCommit()
            } catch {
                guard accepts(request) else { return }
                // A partial Android write can leave the three scales mixed.
                if selection.isAndroid, change.field == .motion {
                    merge(.motion, from: SimulatorInspectorState())
                }
                failure = (change, error)
            }
            guard revision == request else { return }
            pending = nil
            writer = nil
        }
        return writer
    }

    private func commit(_ change: Change) {
        switch change {
        case .appearance(let value): confirmed.appearance = value
        case .contentSize(let value): confirmed.contentSize = value
        case .contrast(let value): confirmed.increaseContrast = value
        case .motion(let value):
            confirmed.reduceMotion = value
            if target?.isAndroid == true { confirmed.slowAnimations = false }
        case .slowAnimations(let value):
            confirmed.slowAnimations = value
            confirmed.reduceMotion = false
        case .location(let id, let text):
            locationID = id
            customLocationText = text
            locationDraft = nil
        }
    }
}
