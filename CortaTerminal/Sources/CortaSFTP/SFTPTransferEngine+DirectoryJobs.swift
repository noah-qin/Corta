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

import Synchronization

extension SFTPTransferEngine {
    /// Keep custom conflict decisions ordered. Also serialize a plan with
    /// a staging-name collision so two jobs never share that namespace.
    private func directoryConcurrency(for plan: TreePlan, policy: ConflictPolicy) -> Int {
        if case .decide = policy { return 1 }
        let concurrency = max(1, configuration.maxConcurrentTransfers)
        guard concurrency > 1 else { return 1 }
        // Both endpoints may identify case variants as the same file.
        let paths = plan.files.map(\.relativePath) + plan.directories
        let targets = Set(paths.map { $0.lowercased() })
        guard targets.count == paths.count,
            !plan.files.contains(where: { targets.contains(Self.partialPath(for: $0.relativePath).lowercased()) })
        else { return 1 }
        return concurrency
    }

    private final class DirectoryProgress: Sendable {
        private struct State {
            var filesCompleted = 0
            var completedBytes: UInt64 = 0
            var inFlight: [Int: UInt64] = [:]
        }

        private let state = Mutex(State())
        private let files: Int
        private let totalBytes: UInt64?
        private let handler: DirectoryProgressHandler

        init(files: Int, totalBytes: UInt64?, handler: @escaping DirectoryProgressHandler) {
            self.files = files
            self.totalBytes = totalBytes
            self.handler = handler
        }

        func publish() { state.withLock { publish($0) } }

        func note(bytes: UInt64, at index: Int) {
            state.withLock {
                $0.inFlight[index] = bytes
                publish($0)
            }
        }

        func finish(bytes: UInt64, at index: Int) {
            state.withLock {
                $0.inFlight[index] = nil
                $0.filesCompleted += 1
                $0.completedBytes += bytes
                publish($0)
            }
        }

        private func publish(_ state: State) {
            handler(DirectoryTransferProgress(filesCompleted: state.filesCompleted, filesTotal: files,
                completedBytes: state.inFlight.values.reduce(state.completedBytes, +), totalBytes: totalBytes))
        }
    }

    private typealias FileResult = (Int, Result<SFTPTransferReceipt?, SFTPError>)

    func transferFiles(
        of plan: TreePlan, into receipt: inout DirectoryTransferReceipt, policy: ConflictPolicy,
        progress: DirectoryProgressHandler?,
        transfer: @escaping @Sendable (TreePlan.PlannedFile, ProgressHandler?) async throws(SFTPError)
            -> SFTPTransferReceipt?
    ) async throws(SFTPError) {
        let fileCount = plan.files.count
        let reporter = progress.map { DirectoryProgress(files: fileCount, totalBytes: plan.totalBytes, handler: $0) }
        reporter?.publish()

        let initialJobs = min(fileCount, directoryConcurrency(for: plan, policy: policy))
        let outcome = await withTaskGroup(of: FileResult.self, returning: Result<Void, SFTPError>.self) { group in
            var next = 0
            var skipped: [Int] = []
            func enqueue() {
                let index = next
                next += 1
                let file = plan.files[index]
                group.addTask {
                    if Task.isCancelled { return (index, .failure(.cancelled)) }
                    do throws(SFTPError) {
                        let progress: ProgressHandler? = reporter.map { reporter in
                            { @Sendable sample in reporter.note(bytes: sample.completedBytes, at: index) }
                        }
                        return (index, .success(try await transfer(file, progress)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }

            while next < initialJobs { enqueue() }
            while let (index, result) = await group.next() {
                switch result {
                case .failure(let error):
                    return await Self.stopTransfers(&group, with: error)
                case .success where Task.isCancelled:
                    return await Self.stopTransfers(&group, with: .cancelled)
                case .success(let file):
                    if let file {
                        receipt.filesTransferred += 1
                        receipt.bytesTransferred += file.bytesTransferred
                    } else {
                        skipped.append(index)
                    }
                    reporter?.finish(bytes: file?.bytesTransferred ?? 0, at: index)
                    if next < fileCount { enqueue() }
                }
            }
            receipt.skipped += skipped.sorted().map {
                .init(relativePath: plan.files[$0].relativePath, reason: .alreadyPresent)
            }
            return .success(())
        }
        try outcome.get()
    }

    /// A cancelled sibling can still be rolling back a replacement.
    /// Drain outstanding jobs so its recovery paths reach the caller.
    private static func stopTransfers(
        _ group: inout TaskGroup<FileResult>, with error: SFTPError
    ) async -> Result<Void, SFTPError> {
        group.cancelAll()
        if error.isIncompleteReplacement { return .failure(error) }
        let failure: SFTPError = Task.isCancelled ? .cancelled : error
        while let (_, result) = await group.next() {
            if case .failure(let other) = result, other.isIncompleteReplacement { return .failure(other) }
        }
        return .failure(failure)
    }

    /// Carry the slot with the completed listing. The caller zips these
    /// results with the original parents, never with completion order.
    private struct DirectoryListing: Sendable {
        let index: Int
        let entries: [SFTPEntry]
    }

    func listRemoteDirectories(_ directories: [String], root: String) async throws(SFTPError) -> [[SFTPEntry]] {
        let outcome = await withTaskGroup(
            of: Result<DirectoryListing, SFTPError>.self, returning: Result<[[SFTPEntry]], SFTPError>.self
        ) { group in
            for (index, directory) in directories.enumerated() {
                let path = directory.isEmpty ? root : Self.join(root, directory)
                group.addTask {
                    do throws(SFTPError) {
                        let entries = try await self.listDirectory(path: path)
                        return .success(DirectoryListing(index: index, entries: entries))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var entries = [[SFTPEntry]?](repeating: nil, count: directories.count)
            while let result = await group.next() {
                switch result {
                case .success(let listing):
                    entries[listing.index] = listing.entries
                case .failure(let error):
                    group.cancelAll()
                    return .failure(error)
                }
            }
            // An empty directory is valid. A missing result must never
            // silently turn a partial tree into a successful download.
            let ordered = entries.compactMap { $0 }
            guard ordered.count == directories.count else {
                return .failure(.protocolViolation("incomplete directory batch"))
            }
            return .success(ordered)
        }
        return try outcome.get()
    }
}
