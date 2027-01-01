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
import Testing

@testable import Corta

/// Ranking, fuzzy matching and project-root detection.
/// Pure logic, no disk and no app: `DirectoryHistoryStoreTests` covers
/// persistence separately.
@MainActor
struct DirectoryHistoryTests {
    @Test("a directory visited more often ranks higher, all else equal")
    func moreVisitsRankHigher() {
        var history = DirectoryHistory()
        let now = Date()
        history.record("/a", at: now)
        history.record("/b", at: now)
        history.record("/b", at: now)
        let ranked = history.ranked(now: now)
        #expect(ranked.map(\.path) == ["/b", "/a"])
    }

    @Test("a more recent visit outranks an old one with the same count")
    func recencyBreaksATie() {
        var history = DirectoryHistory()
        let now = Date()
        history.record("/old", at: now.addingTimeInterval(-10 * 24 * 3600))
        history.record("/recent", at: now)
        let ranked = history.ranked(now: now)
        #expect(ranked.map(\.path) == ["/recent", "/old"])
    }

    @Test("clearing removes every entry")
    func clearingRemovesEverything() {
        var history = DirectoryHistory()
        history.record("/a")
        history.record("/b")
        history.clear()
        #expect(history.ranked().isEmpty)
    }

    @Test("the history keeps at most its limit of entries")
    func historyIsBounded() {
        var history = DirectoryHistory()
        let start = Date(timeIntervalSince1970: 1_000_000)
        for index in 0..<(DirectoryHistory.maximumEntries + 50) {
            history.record("/fake/\(index)", at: start.addingTimeInterval(TimeInterval(index)))
        }
        #expect(history.entries.count == DirectoryHistory.maximumEntries)
        // The newest survive; the oldest went first.
        #expect(history.entries["/fake/\(DirectoryHistory.maximumEntries + 49)"] != nil)
        #expect(history.entries["/fake/0"] == nil)
    }

    @Test("a loaded history past the limit is trimmed to it")
    func loadedHistoryIsTrimmed() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let oversized = (0..<(DirectoryHistory.maximumEntries + 10)).map { index in
            DirectoryHistory.Entry(
                path: "/loaded/\(index)", visitCount: 1,
                lastVisit: start.addingTimeInterval(TimeInterval(index)))
        }
        let history = DirectoryHistory(entries: oversized, now: start.addingTimeInterval(5_000))
        #expect(history.entries.count == DirectoryHistory.maximumEntries)
        #expect(history.entries["/loaded/0"] == nil)
    }

    @Test("an entry written while favourites existed still loads")
    func entryWithFavouriteFlagStillDecodes() throws {
        let data = Data(#"[{"path":"/a","visitCount":2,"lastVisit":0,"isFavorite":true}]"#.utf8)
        let entries = try JSONDecoder().decode([DirectoryHistory.Entry].self, from: data)
        #expect(entries.map(\.path) == ["/a"])
        #expect(entries.first?.visitCount == 2)
    }

    @Test("an empty path is never recorded")
    func emptyPathIsIgnored() {
        var history = DirectoryHistory()
        history.record("")
        #expect(history.ranked().isEmpty)
    }

    // MARK: - Fuzzy matching

    @Test("a fuzzy query matches directories by subsequence, case-insensitively")
    func fuzzyQueryMatchesBySubsequence() {
        var history = DirectoryHistory()
        history.record("/Users/noah/Developer/personal/Corta")
        history.record("/Users/noah/Downloads")
        let matches = history.matching("crta").map(\.path)
        #expect(matches == ["/Users/noah/Developer/personal/Corta"])
    }

    @Test("a query matching nothing returns an empty list")
    func nonMatchingQueryReturnsNothing() {
        var history = DirectoryHistory()
        history.record("/Users/noah/Developer")
        #expect(history.matching("zzz").isEmpty)
    }

    @Test("an empty query returns the base ranking")
    func emptyQueryReturnsBaseRanking() {
        var history = DirectoryHistory()
        let now = Date()
        history.record("/a", at: now)
        history.record("/b", at: now)
        history.record("/b", at: now)
        #expect(history.matching("", now: now).map(\.path) == history.ranked(now: now).map(\.path))
    }

    @Test("a tighter, more contiguous match ranks above a looser one")
    func tighterMatchRanksHigher() {
        var history = DirectoryHistory()
        let now = Date()
        // Both contain the subsequence "cta" once; "corta" is a contiguous
        // run and "c-t-a-scattered" is not.
        history.record("/corta", at: now)
        history.record("/c/somewhere/t/deep/a", at: now)
        let matches = history.matching("cta", now: now).map(\.path)
        #expect(matches.first == "/corta")
    }

    // MARK: - Project roots

    @Test("the project root is the nearest ancestor containing .git")
    func projectRootFindsTheNearestGitAncestor() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-project-root-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectRoot = directory.appendingPathComponent("project")
        let nested = projectRoot.appendingPathComponent("src/deep")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: projectRoot.appendingPathComponent(".git"), withIntermediateDirectories: true)
        #expect(DirectoryHistory.projectRoot(for: nested.path) == projectRoot.path)
    }

    @Test("no .git anywhere in the ancestry means no project root")
    func noGitMeansNoProjectRoot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-no-project-root-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(DirectoryHistory.projectRoot(for: directory.path) == nil)
    }
}

/// Persistence. Every test points at a temporary file, never the
/// user's real Application Support directory.
@MainActor
@Suite(.serialized, .configurationSerialized)
struct DirectoryHistoryStoreTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("corta-directory-history-tests-\(UUID().uuidString)")
    private var file: URL { directory.appendingPathComponent("directory-history.json") }
    private func removeDirectory() { try? FileManager.default.removeItem(at: directory) }

    @Test("a recorded visit survives a reload from disk")
    func recordedVisitPersists() {
        defer { removeDirectory() }
        let store = DirectoryHistoryStore(fileURL: file)
        store.record("/Users/noah/Developer/personal/Corta")
        store.flush()
        let reloaded = DirectoryHistoryStore(fileURL: file)
        #expect(reloaded.history.entries["/Users/noah/Developer/personal/Corta"]?.visitCount == 1)
    }

    /// The shared store reads its file off the main thread; a visit before
    /// the read lands is kept, merged onto what was on disk, and never
    /// written over it.
    @Test("a visit recorded before a background load is merged with the file")
    func visitBeforeBackgroundLoadIsMerged() throws {
        defer { removeDirectory() }
        let first = DirectoryHistoryStore(fileURL: file)
        first.record("/on/disk")
        first.flush()
        // Held, so the read cannot land before the visit.
        let queue = DispatchQueue(label: "test.directory-history")
        queue.suspend()
        let store = DirectoryHistoryStore(fileURL: file, writeQueue: queue, loadsInBackground: true)
        #expect(!store.isLoaded)
        store.record("/before/load")
        queue.resume()
        store.flush()
        #expect(store.isLoaded)
        #expect(store.history.entries["/on/disk"] != nil)
        #expect(store.history.entries["/before/load"] != nil)
        let reloaded = DirectoryHistoryStore(fileURL: file)
        #expect(reloaded.history.entries["/on/disk"] != nil)
        #expect(reloaded.history.entries["/before/load"] != nil)
    }

    @Test("a history file from a newer Corta is left alone")
    func newerFileIsPreserved() throws {
        defer { removeDirectory() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let newer = Data(#"{"version": 99, "entries": []}"#.utf8)
        try newer.write(to: file)
        let store = DirectoryHistoryStore(fileURL: file)
        #expect(store.preservesNewerFile)
        store.record("/tmp")
        store.flush()
        #expect(try Data(contentsOf: file) == newer)
    }

    @Test("clear removes the file as well as the in-memory history")
    func clearRemovesTheFile() async {
        defer { removeDirectory() }
        let store = DirectoryHistoryStore(fileURL: file)
        store.record("/tmp")
        store.flush()
        #expect(FileManager.default.fileExists(atPath: file.path))
        await store.clear()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.history.entries.isEmpty)
    }

    /// The delay is injected rather than waited out. Both assertions here
    /// are that something has *not* happened yet, and at the shipped half
    /// second a machine that descheduled this test between `record()` and
    /// them made both false — which no margin fixes, because widening the
    /// window a negative assertion races only makes the race rarer. With a
    /// delay no stall can reach, "not written yet" is a fact about the
    /// store, `flush()` drives the write, and the test has no wall clock
    /// in it at all.
    @Test("recording does not touch the disk on the caller's thread; the write is debounced")
    func recordingIsDebounced() throws {
        defer { removeDirectory() }
        let store = DirectoryHistoryStore(fileURL: file, saveDelay: 3600)
        store.record("/tmp")
        store.record("/var")
        #expect(store.hasPendingSave)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.history.entries.count == 2, "the in-memory history is current at once")
        store.flush()
        #expect(!store.hasPendingSave)
        let reloaded = DirectoryHistoryStore(fileURL: file)
        #expect(reloaded.history.entries.count == 2)
    }

    @Test("clearing after a pending save leaves no file behind")
    func clearCancelsThePendingSave() async throws {
        defer { removeDirectory() }
        let store = DirectoryHistoryStore(fileURL: file)
        store.record("/tmp")
        await store.clear()
        #expect(!store.hasPendingSave)
        try await Task.sleep(for: .seconds(DirectoryHistoryStore.defaultSaveDelay + 0.5))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("visits during a blocked clear survive quit with a fresh visit count")
    func clearKeepsLaterVisits() async {
        defer { removeDirectory() }
        let queue = DispatchQueue(label: "DirectoryHistoryStoreTests.blockedIO")
        let store = DirectoryHistoryStore(fileURL: file, saveDelay: 3600, writeQueue: queue)
        store.record("/tmp")
        store.record("/var")
        store.flush()
        #expect(FileManager.default.fileExists(atPath: file.path))

        queue.suspend()
        let clear = Task { await store.clear() }
        await waitUntil("the directory history clear is queued") { store.isClearing }
        store.record("/tmp")
        queue.resume()
        store.flush()
        #expect(!store.isClearing)

        let reloaded = DirectoryHistoryStore(fileURL: file)
        #expect(store.history.entries.keys.sorted() == ["/tmp"])
        #expect(reloaded.history.entries.keys.sorted() == ["/tmp"])
        #expect(reloaded.history.entries["/tmp"]?.visitCount == 1)
        await clear.value
    }

    @Test("a failed directory-history clear leaves the in-memory history available")
    func clearFailureKeepsHistory() async throws {
        defer { removeDirectory() }
        let store = DirectoryHistoryStore(fileURL: file, saveDelay: 3600)
        store.record("/tmp")
        store.flush()
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        await store.clear()

        #expect(store.history.entries["/tmp"]?.visitCount == 1)
        #expect(store.persistenceError != nil)
    }

    @Test("an absent file starts with an empty history, not an error")
    func absentFileStartsEmpty() {
        defer { removeDirectory() }
        let store = DirectoryHistoryStore(fileURL: file)
        #expect(store.history.entries.isEmpty)
    }

    // MARK: - Versioning

    @Test("a file written before the version wrapper existed still loads")
    func bareArrayFileStillLoads() throws {
        defer { removeDirectory() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let entry = DirectoryHistory.Entry(
            path: "/tmp", visitCount: 3, lastVisit: Date())
        try JSONEncoder().encode([entry]).write(to: file)
        let store = DirectoryHistoryStore(fileURL: file)
        #expect(store.history.entries["/tmp"]?.visitCount == 3)
    }

    @Test("a file saved by a future, unrecognized version loads as empty")
    func futureVersionLoadsEmpty() throws {
        defer { removeDirectory() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = Data(#"{"version": 999, "entries": []}"#.utf8)
        try json.write(to: file)
        let store = DirectoryHistoryStore(fileURL: file)
        #expect(store.history.entries.isEmpty)
    }

    @Test("saving writes the current version, and it round-trips")
    func savingWritesCurrentVersion() throws {
        defer { removeDirectory() }
        let store = DirectoryHistoryStore(fileURL: file)
        store.record("/tmp")
        store.flush()
        let raw = try Data(contentsOf: file)
        let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
        #expect(object?["version"] as? Int == 1)
        let reloaded = DirectoryHistoryStore(fileURL: file)
        #expect(reloaded.history.entries["/tmp"]?.visitCount == 1)
    }

    @Test func repeatedVisitsDeduplicateAndDisabledHistoryIgnoresNewPaths() {
        defer { removeDirectory() }
        let original = ConfigurationStore.shared.configuration.directoryHistory
        defer { ConfigurationStore.shared.update { $0.directoryHistory = original } }
        ConfigurationStore.shared.update { $0.directoryHistory = true }
        let store = DirectoryHistoryStore(fileURL: file, saveDelay: 3600)
        store.record("/tmp/alpha")
        store.record("/tmp/alpha")
        #expect(store.history.entries.count == 1)
        #expect(store.history.entries["/tmp/alpha"]?.visitCount == 2)
        ConfigurationStore.shared.update { $0.directoryHistory = false }
        store.record("/tmp/beta")
        #expect(store.history.entries["/tmp/beta"] == nil)
        #expect(store.history.entries["/tmp/alpha"]?.visitCount == 2)
    }
}

/// The one filter between a directory path — every one of which began as
/// an `OSC 7` report, i.e. text a child sent — and the `cd` line
/// `PaneCommands.changeDirectory(to:)` writes back to the shell.
struct SendableDirectoryPathTests {
    @Test func ordinaryPathsAreSendable() {
        #expect(PaneCommands.isSendableDirectoryPath("/srv/app"))
        #expect(PaneCommands.isSendableDirectoryPath("/Users/noah/My Project's dir — ✨"))
    }

    @Test func controlCharactersAreRefused() {
        #expect(!PaneCommands.isSendableDirectoryPath("/srv/app\ninjected"))
        #expect(!PaneCommands.isSendableDirectoryPath("/srv/app\r"))
        #expect(!PaneCommands.isSendableDirectoryPath("/srv/\u{1B}]0;x\u{07}"))
        #expect(!PaneCommands.isSendableDirectoryPath("/srv/\u{9B}"))
        #expect(!PaneCommands.isSendableDirectoryPath(""))
    }
}
