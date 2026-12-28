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
import Testing
@testable import CortaSFTP

extension SFTPTransferTests {
    private func transfer(
        _ rig: Rig, upload: Bool, engine: SFTPTransferEngine? = nil,
        policy: SFTPTransferEngine.ConflictPolicy = .resume,
        progress: SFTPTransferEngine.ProgressHandler? = nil
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt {
        let local = rig.directory.appendingPathComponent("file")
        let engine = engine ?? rig.engine
        if upload {
            return try await engine.upload(from: local, to: "/file", policy: policy, progress: progress)
        }
        return try await engine.download(remotePath: "/file", to: local, policy: policy, progress: progress)
    }

    private func partialPath(_ rig: Rig, upload: Bool) -> String {
        (upload ? "/file" : rig.directory.appendingPathComponent("file").path) + rig.partialName
    }

    private func stagePartial(_ rig: Rig, upload: Bool, bytes: [UInt8]) throws -> String {
        let path = partialPath(rig, upload: upload)
        if upload {
            rig.fileSystem.createFile(path, data: bytes, modificationTime: 7777)
        } else {
            _ = try localFile(rig, "file" + rig.partialName, contents: bytes, mtime: 7777)
        }
        return path
    }

    private func expectCopies(
        _ rig: Rig, upload: Bool, destination: [UInt8], partial: [UInt8]?
    ) {
        let path = partialPath(rig, upload: upload)
        if upload {
            #expect(rig.fileSystem.file("/file")?.data == destination)
            #expect(rig.fileSystem.file(path)?.data == partial)
        } else {
            #expect(localContents(rig.directory.appendingPathComponent("file")) == destination)
            #expect(localContents(URL(fileURLWithPath: path)) == partial)
        }
    }

    @Test("a new task checks every cancelled block even with the same size and date",
        arguments: [true, false], [true, false])
    func resumeAfterCancellation(upload: Bool, changed: Bool) async throws {
        let rig = try await makeRig { $0.pipelineDepth = 1 }
        defer { teardown(rig) }
        var source = (0..<2048).map { UInt8($0 % 251) }
        _ = try localFile(rig, "file", contents: upload ? source : [9], mtime: 7777)
        rig.fileSystem.createFile("/file", data: upload ? [9] : source, modificationTime: 7777)
        let task = Task {
            try await transfer(rig, upload: upload) { update in
                if update.completedBytes == 1536 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: SFTPError.cancelled) { try await task.value }
        let partial = Array(source.prefix(1536))
        expectCopies(rig, upload: upload, destination: [9], partial: partial)

        // No in-process receipt. Short replies must not skip the middle of the prefix.
        let fresh = SFTPTransferEngine(session: rig.session, configuration: rig.engine.configuration)
        rig.server.maximumReadReply = 200
        if changed {
            source[700] ^= 1
            source[1800] ^= 1
            if upload {
                _ = try localFile(rig, "file", contents: source, mtime: 7777)
            } else {
                rig.fileSystem.createFile("/file", data: source, modificationTime: 7777)
            }
            await #expect(throws: SFTPError.destinationConflict(path: partialPath(rig, upload: upload))) {
                try await transfer(rig, upload: upload, engine: fresh)
            }
            expectCopies(rig, upload: upload, destination: [9], partial: partial)
        }
        let receipt = try await transfer(
            rig, upload: upload, engine: fresh, policy: changed ? .overwrite : .resume)
        #expect(receipt.resumedFromOffset == (changed ? 0 : 1536))
        #expect(receipt.bytesTransferred == (changed ? 2048 : 512))
        expectCopies(rig, upload: upload, destination: source, partial: nil)
    }

    @Test("missing resume metadata preserves both the partial and destination",
        arguments: [true, false], [true, false])
    func resumeMissingMetadata(upload: Bool, missingSize: Bool) async throws {
        let rig = try await makeRig()
        defer { teardown(rig) }
        _ = try localFile(rig, "file", contents: upload ? [1, 2] : [9], mtime: 7777)
        rig.fileSystem.createFile("/file", data: upload ? [9] : [1, 2], modificationTime: 7777)
        let partial = try stagePartial(rig, upload: upload, bytes: [7])
        rig.server.interceptor = { message in
            let attributes = SFTPAttributes(size: missingSize ? nil : (upload ? 1 : 2),
                modificationTime: missingSize ? 7777 : nil)
            switch message.payload {
            case .lstat(let path) where upload && path == Array(partial.utf8):
                return .reply(.attrs(attributes))
            case .stat where !upload:
                return .reply(.attrs(attributes))
            default: return .proceed
            }
        }
        await #expect(throws: SFTPError.destinationConflict(path: partial)) {
            try await transfer(rig, upload: upload)
        }
        expectCopies(rig, upload: upload, destination: [9], partial: [7])
        #expect(rig.server.log.operations.allSatisfy { !$0.hasPrefix("open ") })
    }

    @Test("cancelling a prefix check closes the handle without adopting the partial", arguments: [true, false])
    func cancelResumeCheck(upload: Bool) async throws {
        let rig = try await makeRig()
        defer { teardown(rig) }
        let local = try localFile(rig, "file", contents: upload ? [1, 2] : [9], mtime: 7777)
        rig.fileSystem.createFile("/file", data: upload ? [9] : [1, 2], modificationTime: 7777)
        _ = try stagePartial(rig, upload: upload, bytes: [1])
        let checking = Mutex(false)
        rig.server.interceptor = { message in
            if case .read(_, 0, _) = message.payload {
                checking.withLock { $0 = true }
                return .ignore
            }
            return .proceed
        }
        let task = Task {
            if upload {
                try await rig.engine.upload(from: local, to: "/file", policy: .resume, partialDisposition: .remove)
            } else {
                try await rig.engine.download(
                    remotePath: "/file", to: local, policy: .resume, partialDisposition: .remove)
            }
        }
        defer { task.cancel() }
        try #require(try await waitForFlag(checking))
        task.cancel()
        await #expect(throws: SFTPError.cancelled) { try await task.value }
        #expect(rig.server.log.closeCount == 1)
        expectCopies(rig, upload: upload, destination: [9], partial: [1])
        rig.server.interceptor = nil
        let receipt = try await transfer(rig, upload: upload)
        #expect(receipt.resumedFromOffset == 1)
        expectCopies(rig, upload: upload, destination: [1, 2], partial: nil)
    }
}
