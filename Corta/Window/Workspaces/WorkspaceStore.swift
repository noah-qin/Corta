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

import CortaPOSIX
import Foundation

/// The complete file is the revision a review was based on. Keep it even
/// for a partially readable file so no subsequent edit can erase the rest.
/// Disk work, including the last check just before rename, belongs off-main.
nonisolated struct WorkspaceStore: Sendable {
    /// Keep the original format whenever every record can be represented
    /// in it. Version 1 readers reject a version 2 library before decoding
    /// any paths and refuse to overwrite an unsupported revision.
    static let version = 2
    static let maximumBytes = 1 << 20
    static let maximumRecords = 256
    /// Serial queue for blocking workspace reads/writes so Swift Concurrency's
    /// cooperative thread pool is never blocked on disk I/O or `flock`.
    static let writeQueue = DispatchQueue(label: "Corta.WorkspaceStore", qos: .userInitiated)

    enum Failure: Error, Equatable, Sendable {
        case invalid, duplicateName, unsupported, tooLarge, unreadable, timeout, stale, writeFailed
    }

    struct Problem: Equatable, Sendable {
        var index: Int?
        var failure: Failure
    }

    struct Snapshot: Equatable, Sendable {
        fileprivate var revision: Data?
        fileprivate(set) var records: [Workspace] = []
        fileprivate(set) var problems: [Problem] = []

        var isWritable: Bool { problems.isEmpty }

        /// A missing claim is a deletion only when the entire file was read
        /// cleanly. A partial, unreadable or timed-out load cannot prove a
        /// workspace is gone.
        var canRejectMissingClaims: Bool { problems.isEmpty }

        static func failed(_ failure: Failure) -> Snapshot {
            Snapshot(problems: [Problem(failure: failure)])
        }

        subscript(id: UUID) -> Workspace? { records.first { $0.id == id } }

        func nameAvailable(_ name: String, except id: UUID? = nil) -> Bool {
            let key = Workspace.nameKey(name)
            return !records.contains { $0.id != id && Workspace.nameKey($0.name) == key }
        }
    }

    var directory = AppPaths.applicationSupportDirectory
    var fileURL: URL { directory.appendingPathComponent("workspaces.json") }

    /// Injectable at the two I/O boundaries. Failure cannot be mistaken
    /// for an empty set of workspaces.
    var read: @Sendable (URL, Int) throws -> Data? = { try PrivateFile.readBounded($0, maximumBytes: $1) }
    var prepare: @Sendable (Int32) -> Int32 = { makeOwnerOnly(descriptor: $0) }

    func load() -> Snapshot {
        do {
            guard let data = try read(fileURL, Self.maximumBytes) else { return Snapshot() }
            return try decode(data)
        } catch let error as POSIXError {
            let failure: Failure
            switch error.code {
            case .ETIMEDOUT: failure = .timeout
            case .EFBIG: failure = .tooLarge
            default: failure = .unreadable
            }
            return Snapshot(problems: [Problem(failure: failure)])
        } catch {
            return Snapshot(problems: [Problem(failure: (error as? Failure) ?? .invalid)])
        }
    }

    private func decode(_ data: Data) throws -> Snapshot {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.invalid
        }
        let version = try validatedVersion(object)
        guard object.count == 2, let entries = object["workspaces"] as? [Any] else { throw Failure.invalid }
        guard entries.count <= Self.maximumRecords else { throw Failure.tooLarge }

        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var result = Snapshot(revision: data)
        var indexed: [(Int, Workspace)] = []
        for (index, entry) in entries.enumerated() {
            do {
                indexed.append((index, try checkedRecord(entry, version: version, decoder: decoder, encoder: encoder)))
            } catch {
                result.problems.append(Problem(index: index, failure: .invalid))
            }
        }
        let ids = Dictionary(grouping: indexed, by: { $0.1.id })
        let names = Dictionary(grouping: indexed, by: { Workspace.nameKey($0.1.name) })
        for (index, record) in indexed {
            if ids[record.id]?.count != 1 {
                result.problems.append(Problem(index: index, failure: .invalid))
            } else if names[Workspace.nameKey(record.name)]?.count != 1 {
                result.problems.append(Problem(index: index, failure: .duplicateName))
            } else {
                result.records.append(record)
            }
        }
        return result
    }

    private func validatedVersion(_ object: [String: Any]) throws -> Int {
        guard let versionNumber = object["version"] as? NSNumber,
            CFGetTypeID(versionNumber) != CFBooleanGetTypeID()
        else { throw Failure.invalid }
        let versionValue = versionNumber.doubleValue
        guard versionValue.isFinite, let version = Int(exactly: versionValue)
        else { throw Failure.invalid }
        guard (1...Self.version).contains(version) else { throw Failure.unsupported }
        return version
    }

    private func checkedRecord(
        _ entry: Any, version: Int, decoder: JSONDecoder, encoder: JSONEncoder
    ) throws -> Workspace {
        guard entry is [String: Any] else { throw Failure.invalid }
        let bytes = try JSONSerialization.data(withJSONObject: entry)
        let record = try decoder.decode(Workspace.self, from: bytes)
        let checked = try record.checked()
        if version == 1, checked.panes.contains(where: { $0.start.requiresMappingFormat }) {
            throw Failure.invalid
        }
        // Never discard fields that another writer might rely on.
        let encoded = try encoder.encode(record)
        guard let known = try JSONSerialization.jsonObject(with: encoded) as? NSDictionary,
            known.isEqual(entry) else { throw Failure.invalid }
        return checked
    }

    /// Encode one validated record at a time so a rejected save cannot
    /// allocate the product of the per-record and whole-library limits.
    private func encode(_ records: [Workspace]) throws -> Snapshot {
        guard records.count <= Self.maximumRecords else { throw Failure.tooLarge }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func header(_ version: Int) -> Data { Data(#"{"version":\#(version),"workspaces":["#.utf8) }
        let room = Self.maximumBytes - header(Self.version).count - 2
        var entries = Data()
        var version = 1
        var snapshot = Snapshot()
        var ids = Set<UUID>()
        var names = Set<String>()
        for record in records {
            let checked = try record.checked()
            if checked.panes.contains(where: { $0.start.requiresMappingFormat }) { version = Self.version }
            guard ids.insert(record.id).inserted else { throw Failure.invalid }
            guard names.insert(Workspace.nameKey(checked.name)).inserted else { throw Failure.duplicateName }
            if !snapshot.records.isEmpty { entries.append(44) }
            let item = try encoder.encode(checked)
            guard entries.count + item.count <= room else { throw Failure.tooLarge }
            entries.append(item)
            snapshot.records.append(checked)
        }
        var data = header(version)
        data.append(entries)
        data.append(contentsOf: "]}".utf8)
        snapshot.revision = data
        return snapshot
    }

    /// Serialize cooperating writers across processes on the stable parent
    /// descriptor. Locking the replaced inode would leave a race after rename.
    private func withExclusiveLock<T>(createDirectory: Bool = true, _ body: () throws -> T) throws -> T {
        do {
            if createDirectory {
                try PrivateFile.createDirectory(at: directory)
                AppPaths.makeOwnerOnly(directory: directory)
            }
            let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else {
                if !createDirectory, errno == ENOENT { throw POSIXError(.ENOENT) }
                throw Failure.writeFailed
            }
            defer { close(descriptor) }
            // A child can momentarily share a description until exec
            // closes its inherited descriptors. Explicitly unlock before
            // close so an immediate retry sees the result of this write.
            var result: Int32
            repeat { result = flock(descriptor, LOCK_EX | LOCK_NB) } while result < 0 && errno == EINTR
            guard result == 0 else { throw errno == EWOULDBLOCK ? Failure.stale : Failure.writeFailed }
            defer { flock(descriptor, LOCK_UN) }
            return try body()
        } catch let error as POSIXError where error.code == .ECANCELED {
            throw Failure.stale
        } catch let error as POSIXError where !createDirectory && error.code == .ENOENT {
            throw error
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure.writeFailed
        }
    }

    /// Called for an explicit save, save as, rename, relocation, removal or clear.
    func replace(
        _ records: [Workspace], reviewing previous: Snapshot, shouldCommit: () -> Bool = { true }
    ) throws -> Snapshot {
        guard previous.isWritable else { throw Failure.unreadable }
        let next = try encode(records)
        guard let data = next.revision else { throw Failure.invalid }
        return try withExclusiveLock {
            try PrivateFile.replace(at: fileURL, with: data, shouldCommit: {
                do {
                    guard try read(fileURL, Self.maximumBytes) == previous.revision else { return false }
                    return shouldCommit()
                } catch { return false }
            }, prepare: prepare)
            scheduleBookmarks(for: records, revision: data)
            return next
        }
    }

    /// Atomically merges an auto-saved workspace layout into the latest file
    /// on disk without creating missing directories, resurrecting deleted
    /// entries, overwriting a concurrent rename, or touching corrupt/unsupported revisions.
    func updateRecord(
        _ id: UUID,
        apply: (Workspace) -> Workspace?,
        shouldCommit: () -> Bool = { true }
    ) throws -> Snapshot? {
        var info = stat()
        guard lstat(fileURL.path, &info) == 0 else { return nil }
        do {
            return try withExclusiveLock(createDirectory: false) {
                let latest = load()
                guard latest.isWritable,
                    let index = latest.records.firstIndex(where: { $0.id == id })
                else { return nil }
                let current = latest.records[index]
                guard var updated = apply(current) else { return latest }
                updated.id = id
                updated.name = current.name
                updated = try updated.checked()
                if updated == current { return latest }
                var records = latest.records
                records[index] = updated
                let next = try encode(records)
                guard let data = next.revision else { throw Failure.invalid }
                try PrivateFile.replace(at: fileURL, with: data, shouldCommit: {
                    do {
                        guard try read(fileURL, Self.maximumBytes) == latest.revision else { return false }
                        return shouldCommit()
                    } catch { return false }
                }, prepare: prepare)
                scheduleBookmarks(for: records, revision: data)
                return next
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
    }
}
