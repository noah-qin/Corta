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

import Darwin
import Foundation
import Testing

@testable import Corta

@MainActor
struct LegacyStorageCleanupTests {
    private func scratchDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Corta-Legacy-Cleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    @Test("removes retired regular files and empty directories, preserving backups and non-empty directories")
    func retiredItemsCleanup() throws {
        let support = try scratchDirectory()
        let stage = try scratchDirectory()
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: stage)
        }

        let space = support.appendingPathComponent("space.json")
        let backup = support.appendingPathComponent("config.bak-2026")
        try Data("{}".utf8).write(to: space)
        try Data("keep".utf8).write(to: backup)

        let emptyAgent = stage.appendingPathComponent("agent", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyAgent, withIntermediateDirectories: false)

        LegacyStorageCleanup.removeRetiredItems(applicationSupport: support, developmentStage: stage)

        // Unmigrated space.json must be preserved; empty dev agent/ is still removed.
        #expect(exists(space))
        #expect(exists(backup))
        #expect(!exists(emptyAgent))

        // Running again is idempotent.
        LegacyStorageCleanup.removeRetiredItems(applicationSupport: support, developmentStage: stage)

        // A non-empty retired directory is preserved.
        try FileManager.default.createDirectory(at: emptyAgent, withIntermediateDirectories: false)
        let keepFile = emptyAgent.appendingPathComponent("note.txt")
        try Data("keep".utf8).write(to: keepFile)
        LegacyStorageCleanup.removeRetiredItems(applicationSupport: support, developmentStage: stage)
        #expect(exists(emptyAgent))
        #expect(exists(keepFile))
    }

    @Test("refuses symlinks and entries owned by another UID")
    func refusesSymlinksAndForeignUID() throws {
        let outside = try scratchDirectory()
        let support = try scratchDirectory()
        let stage = try scratchDirectory()
        defer {
            try? FileManager.default.removeItem(at: outside)
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: stage)
        }

        let targetFile = outside.appendingPathComponent("target.json")
        let targetDir = outside.appendingPathComponent("targetDir", isDirectory: true)
        try Data("safe".utf8).write(to: targetFile)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: false)

        let spaceLink = support.appendingPathComponent("space.json")
        let agentLink = stage.appendingPathComponent("agent")
        try FileManager.default.createSymbolicLink(at: spaceLink, withDestinationURL: targetFile)
        try FileManager.default.createSymbolicLink(at: agentLink, withDestinationURL: targetDir)

        LegacyStorageCleanup.removeRetiredItems(applicationSupport: support, developmentStage: stage)
        #expect(exists(spaceLink))
        #expect(exists(agentLink))
        #expect(exists(targetFile))
        #expect(exists(targetDir))

        // Ownership mismatch refuses deletion.
        let realSpace = support.appendingPathComponent("real-space.json")
        let realAgent = stage.appendingPathComponent("real-agent", isDirectory: true)
        try Data("{}".utf8).write(to: realSpace)
        try FileManager.default.createDirectory(at: realAgent, withIntermediateDirectories: false)
        let otherUID = getuid() &+ 1
        LegacyStorageCleanup.removeEntries(
            [.file("real-space.json")], in: support, expectedUID: otherUID)
        LegacyStorageCleanup.removeEntries(
            [.emptyDirectory("real-agent")], in: stage, expectedUID: otherUID)
        #expect(exists(realSpace))
        #expect(exists(realAgent))
    }

    @Test("cache cleanup removes retired metallibs, old archives and stale tmps while preserving active files")
    func staleCacheCleanup() throws {
        let cache = try scratchDirectory()
        let outside = try scratchDirectory()
        defer {
            try? FileManager.default.removeItem(at: cache)
            try? FileManager.default.removeItem(at: outside)
        }

        let oldMetallib = cache.appendingPathComponent("\(UUID().uuidString).metallib")
        let customMetallib = cache.appendingPathComponent("custom.metallib")
        let oldArchive = cache.appendingPathComponent("QuadPipelines-1.0.0.metallib-archive")
        let activeArchive = cache.appendingPathComponent("QuadPipelines.metallib-archive")
        let staleTmp = cache.appendingPathComponent("\(UUID().uuidString).tmp")
        let freshTmp = cache.appendingPathComponent("\(UUID().uuidString).tmp")
        let cacheDB = cache.appendingPathComponent("Cache.db")
        let fsCachedData = cache.appendingPathComponent("fsCachedData", isDirectory: true)
        let sparkle = cache.appendingPathComponent("Sparkle", isDirectory: true)
        let outsideTarget = outside.appendingPathComponent("keep.metallib")
        let linkedMetallib = cache.appendingPathComponent("\(UUID().uuidString).metallib")

        let filesToCreate = [
            oldMetallib, customMetallib, oldArchive, activeArchive,
            staleTmp, freshTmp, cacheDB, outsideTarget,
        ]
        for file in filesToCreate {
            try Data("data".utf8).write(to: file)
        }
        try FileManager.default.createDirectory(at: fsCachedData, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: sparkle, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linkedMetallib, withDestinationURL: outsideTarget)

        let now = Date()
        let oldDate = now.addingTimeInterval(-(25 * 3600))
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleTmp.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: freshTmp.path)

        QuadPipelineCache.pruneStaleBinaryArchives(in: cache, now: now)

        #expect(!exists(oldMetallib))
        #expect(!exists(oldArchive))
        #expect(!exists(staleTmp))

        #expect(exists(customMetallib))
        #expect(exists(activeArchive))
        #expect(exists(freshTmp))
        #expect(exists(cacheDB))
        #expect(exists(fsCachedData))
        #expect(exists(sparkle))
        #expect(exists(linkedMetallib))
        #expect(exists(outsideTarget))
    }
}
