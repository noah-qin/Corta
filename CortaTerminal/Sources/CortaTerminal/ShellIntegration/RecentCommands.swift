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
import Synchronization

/// A user-requested snapshot of command outcomes. No command, directory,
/// host or output text crosses into the summary. A waiting prompt opened
/// by A has no outcome and is not a running command.
public struct RecentCommands: Sendable {
    public static let limit = 512

    public struct Failure: Sendable, Hashable {
        public let id: Int
        public let endedAt: Date
        public let status: Int
        fileprivate let generation: UInt64
    }

    public private(set) var failures: [Failure] = []
    public private(set) var succeeded = 0
    public private(set) var interrupted = 0
    public private(set) var unknown = 0
    public let running: Bool
    public let hasHistory: Bool
    public let limited: Bool

    init(_ history: CommandRecordStore, running: Bool, integrated: Bool) {
        self.running = running
        let recent = history.recordsInOrder.suffix(Self.limit)
        hasHistory = integrated && !recent.isEmpty
        // Clearing starts a new sequence; it does not by itself hide
        // older records that are still inside this snapshot.
        limited = history.recordsInOrder.count > recent.count || (recent.first?.id ?? 0) > 0
        for record in recent.reversed() {
            guard let ended = record.endedAt else {
                // A fresh prompt can also be preceded by an incomplete
                // command, for example across nested shells.
                if record.id != history.last?.id { unknown += 1 }
                continue
            }
            switch record.exitStatus {
            case nil: unknown += 1
            case 0: succeeded += 1
            case 130: interrupted += 1
            case let status?:
                failures.append(Failure(
                    id: record.id, endedAt: ended, status: status, generation: history.historyGeneration))
            }
        }
    }
}

extension Terminal {
    public var recentCommands: RecentCommands {
        RecentCommands(commandRecords, running: isCommandRunning, integrated: hasShellIntegration)
    }

    public struct ResolvedFailure: Sendable {
        public let record: CommandRecord
        public let grid: Grid
    }

    /// Resolve a mark only on a live main screen. A command can still be
    /// in the record store after its prompt was erased, pushed out of
    /// scrollback or overwritten by a subsequent prompt on the same row.
    func failureOffset(for target: RecentCommands.Failure) -> Int? {
        guard let record = validatedFailureRecord(for: target) else { return nil }
        return max(0, ScrollbackCoordinates.offset(
            forRow: record.promptRow, totalPushed: grid.scrollback.totalPushed))
    }

    func resolveFailure(for target: RecentCommands.Failure) -> ResolvedFailure? {
        guard let record = validatedFailureRecord(for: target) else { return nil }
        return ResolvedFailure(record: record, grid: grid)
    }

    private func validatedFailureRecord(for target: RecentCommands.Failure) -> CommandRecord? {
        guard !grid.isAlternateScreenActive,
              commandRecords.historyGeneration == target.generation else { return nil }
        let records = commandRecords.recordsInOrder
        guard let record = records.last(where: { $0.id == target.id }),
              record.endedAt == target.endedAt, record.exitStatus == target.status,
              grid.line(atAbsoluteRow: record.promptRow)?.mark == .promptFailed,
              records.last(where: { $0.promptRow == record.promptRow })?.id == record.id
        else { return nil }
        return record
    }
}

extension TerminalSession {
    /// Copy the bounded record store under the lock and scan its tail
    /// outside it. No grid is requested to populate the list.
    public var recentCommands: RecentCommands {
        let (history, running, integrated) = registerStateWaiter {
            state.withLock {
                ($0.terminal.commandRecords, $0.terminal.isCommandRunning, $0.terminal.hasShellIntegration)
            }
        }
        return RecentCommands(history, running: running, integrated: integrated)
    }

    /// Resolve both the current record and its current row in one read.
    public func failureOffset(for target: RecentCommands.Failure) -> Int? {
        registerStateWaiter { state.withLock { $0.terminal.failureOffset(for: target) } }
    }

    /// Validate identity and capture the matching record + grid in one lock.
    public func resolveFailure(for target: RecentCommands.Failure) -> Terminal.ResolvedFailure? {
        registerStateWaiter { state.withLock { $0.terminal.resolveFailure(for: target) } }
    }
}
