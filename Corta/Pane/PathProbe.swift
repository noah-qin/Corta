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

/// `stat` without trusting it to return: on a network mount whose server
/// has gone, it can block for minutes, and on the main thread that is the
/// whole app frozen — at every launch, when the saved arrangement names
/// such a directory. The calls run on threads of their own and the caller waits
/// at most `timeout`; a path that has not answered by then counts as
/// absent, and its thread is left to finish whenever the mount does.
nonisolated enum PathProbe {
    /// Checks started and not yet returned, against a cap.
    final class Budget: Sendable {
        let limit: Int
        private let slots: DispatchSemaphore

        init(limit: Int) {
            self.limit = limit
            self.slots = DispatchSemaphore(value: limit)
        }

        func take(until deadline: DispatchTime = .now()) -> Bool {
            slots.wait(timeout: deadline) == .success
        }

        func give() { slots.signal() }
    }

    /// Shared by every caller in the app.
    static let maximumOutstanding = 16
    static let sharedBudget = Budget(limit: maximumOutstanding)

    /// A thread of its own per check, not a GCD queue: a check that may
    /// block for minutes must not take a worker from the shared pool, and a
    /// saturated pool must not delay a check past its caller's deadline (the
    /// budget bounds how many exist).
    static func run(_ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.name = "dev.noahqin.Corta.path-probe"
        thread.qualityOfService = .userInitiated
        thread.stackSize = 256 * 1024
        thread.start()
    }

    /// The paths among `paths` that are directories, as far as `timeout`
    /// allows. `isDirectory` is the check itself, injected for tests.
    static func directories(
        among paths: some Collection<String>, timeout: DispatchTimeInterval,
        isDirectory: @escaping @Sendable (String) -> Bool = PathProbe.isDirectory,
        budget: Budget = PathProbe.sharedBudget
    ) -> Set<String> {
        let found = Mutex<Set<String>>([])
        let group = DispatchGroup()
        for path in Set(paths) {
            // Each check that never returns keeps a thread; past the cap a
            // path is not checked at all and counts as absent, rather than
            // drain the pool every other queue in the app draws on.
            guard budget.take() else { continue }
            group.enter()
            run {
                if isDirectory(path) { found.withLock { _ = $0.insert(path) } }
                budget.give()
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + timeout)
        return found.withLock { $0 }
    }

    /// `body`'s answer if it comes within `timeout`, else nil, on a thread of
    /// its own under `budget`. A full budget fails immediately by default.
    /// A background worker may spend part of the same timeout waiting for a
    /// slot. A late answer goes to `abandoned` so descriptors can be closed.
    static func answer<Answer: Sendable>(
        timeout: DispatchTimeInterval, budget: Budget = PathProbe.sharedBudget,
        waitForBudget: Bool = false,
        abandoned: @escaping @Sendable (Answer) -> Void = { _ in },
        onBudgetExhausted: () -> Void = {},
        _ body: @escaping @Sendable () -> Answer
    ) -> Answer? {
        let deadline = waitForBudget ? DispatchTime.now() + timeout : nil
        guard budget.take(until: deadline ?? .now()) else {
            onBudgetExhausted()
            return nil
        }
        let slot = Mutex<(answer: Answer?, waiting: Bool)>((nil, true))
        let done = DispatchSemaphore(value: 0)
        run {
            let answer = body()
            let late = slot.withLock { slot -> Answer? in
                guard slot.waiting else { return answer }
                slot.answer = answer
                return nil
            }
            if let late { abandoned(late) }
            budget.give()
            done.signal()
        }
        _ = done.wait(timeout: deadline ?? (.now() + timeout))
        return slot.withLock { slot in
            slot.waiting = false
            return slot.answer
        }
    }

    /// `directories`, answered on the main actor without holding it: the
    /// waiting happens on a probe thread too, for a launch that has a window to
    /// draw. Never fails to call back; what has not answered counts as absent.
    static func directories(
        among paths: [String], timeout: DispatchTimeInterval,
        isDirectory: @escaping @Sendable (String) -> Bool = PathProbe.isDirectory,
        budget: Budget = PathProbe.sharedBudget,
        then: @escaping @MainActor @Sendable (Set<String>) -> Void
    ) {
        run {
            let found = directories(among: paths, timeout: timeout, isDirectory: isDirectory, budget: budget)
            Task { @MainActor in then(found) }
        }
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    static func isRegularFile(_ path: String) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }
}

/// Whether a `path:line` reference names a local file, answered off the
/// main thread for hover and click — each mouse move over such text used to
/// `stat` on the main thread. Answers are cached briefly. A check that has
/// not answered within `checkTimeout` is answered "no" (its caller is not
/// left waiting), and checks still blocked are capped, so a mount that never
/// answers costs a few threads, never the UI or later lookups.
@MainActor
final class FileReferenceProbe {
    static let shared = FileReferenceProbe()

    /// How long an answer stands: long enough for a hover's mouse moves, short
    /// enough that a file created a moment later is found.
    nonisolated static let lifetime: TimeInterval = 2
    /// How long a caller waits for a check before it counts as "no".
    nonisolated static let checkTimeout: Duration = .seconds(1)
    /// Checks blocked at once; past it a path is answered "no" unchecked.
    nonisolated static let maximumOutstanding = 8
    /// Callers waiting on one path; more are answered "no" at once.
    nonisolated static let maximumWaiters = 4

    private var answers: [String: (isFile: Bool, at: TimeInterval)] = [:]
    private var waiting: [String: [(Bool) -> Void]] = [:]
    private(set) var outstanding = 0
    private let check: @Sendable (String) -> Bool
    private let now: () -> TimeInterval
    private let timeout: Duration
    private let outstandingLimit: Int

    init(
        check: @escaping @Sendable (String) -> Bool = PathProbe.isRegularFile,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        timeout: Duration = FileReferenceProbe.checkTimeout,
        maximumOutstanding: Int = FileReferenceProbe.maximumOutstanding
    ) {
        self.check = check
        self.now = now
        self.timeout = timeout
        self.outstandingLimit = maximumOutstanding
    }

    /// The cached answer, or nil when there is none (yet).
    func cached(_ path: String) -> Bool? {
        guard let answer = answers[path], now() - answer.at < Self.lifetime else { return nil }
        return answer.isFile
    }

    /// Answers `then` exactly once: from the cache, from the check, or "no"
    /// when the check is late or cannot be started.
    func probe(_ path: String, then: @escaping (Bool) -> Void) {
        if let answer = cached(path) {
            then(answer)
            return
        }
        if waiting[path] != nil {
            guard waiting[path]!.count < Self.maximumWaiters else {
                then(false)
                return
            }
            waiting[path]?.append(then)
            return
        }
        guard outstanding < outstandingLimit else {
            then(false)
            return
        }
        waiting[path] = [then]
        outstanding += 1
        let check = check
        PathProbe.run { [weak self] in
            let isFile = check(path)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.outstanding -= 1
                self.finish(path, isFile: isFile)
            }
        }
        let timeout = timeout
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout, clock: .suspending)
            // Late: answered "no" now; the real answer is cached when it comes.
            guard let self, self.waiting[path] != nil else { return }
            self.answer(path, isFile: false)
        }
    }

    private func finish(_ path: String, isFile: Bool) {
        answers[path] = (isFile, now())
        if answers.count > 256 {
            let current = now()
            answers = answers.filter { current - $0.value.at < Self.lifetime }
        }
        answer(path, isFile: isFile)
    }

    private func answer(_ path: String, isFile: Bool) {
        let callbacks = waiting.removeValue(forKey: path) ?? []
        for callback in callbacks { callback(isFile) }
    }
}
