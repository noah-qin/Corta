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

import Testing
import UserNotifications

@testable import Corta

/// Without shell integration a task ends after a quiet period, measured from
/// the reader's last batch — output reaches the main actor at most once a
/// frame, and not at all while a hidden pane's frames are paused.
struct TaskNotifierIdleTests {
    private static let second: UInt64 = 1_000_000_000

    @Test func recentOutputOwesTheRestOfTheGrace() throws {
        let remaining = try #require(
            TaskNotifier.remainingGrace(now: 10 * Self.second, lastActivity: 10 * Self.second - Self.second / 2))
        #expect(abs(remaining - 1.0) < 1e-9)
    }

    @Test func aFullGraceOfQuietFinishes() {
        let grace = UInt64(1.5 * Double(Self.second))
        #expect(TaskNotifier.remainingGrace(now: 10 * Self.second, lastActivity: 10 * Self.second - grace) == nil)
        #expect(TaskNotifier.remainingGrace(now: 10 * Self.second, lastActivity: 0) == nil)
    }

    /// A batch stamped after the timer read the clock is still recent.
    @Test func outputStampedAfterNowOwesTheWholeGrace() {
        #expect(TaskNotifier.remainingGrace(now: Self.second, lastActivity: 2 * Self.second) == 1.5)
    }

    @MainActor
    @Test func remembersOnlyTheCurrentJobsName() async throws {
        let notifier = TaskNotifier()
        notifier.taskThreshold = { 0 }
        notifier.title = { "Builds" }
        var delivered: [UNNotificationContent] = []
        notifier.taskDelivery = { delivered.append($0.content) }
        var samples = 0
        var process: String?
        notifier.foregroundProcessName = {
            samples += 1
            return process
        }

        for (index, name) in ["clang++", nil, "bad\nname", "a\u{202E}b", "tool --secret"].enumerated() {
            notifier.noteCommandRunning(true, exitStatus: nil, commandID: nil, in: nil)
            process = name
            await waitUntil("foreground job sample") { samples > index }
            process = nil // The shell owns the terminal again at OSC 133 D.
            notifier.noteCommandRunning(false, exitStatus: 7, commandID: index, in: nil)
            let content = try #require(delivered.last)
            #expect(content.title == "Builds")
            let prefix = index == 0 ? "clang++ — " : ""
            #expect(content.body.hasPrefix(prefix + L10n.format("notification.failed", 7)))
            #expect(content.userInfo["commandID"] as? Int == index)
            #expect(content.userInfo["paneID"] as? String == notifier.paneID.uuidString)
        }
        #expect(delivered.count == 5)
    }

    @MainActor
    @Test func replacementSessionCanUseTheIdleHeuristic() async throws {
        let notifier = TaskNotifier()
        notifier.taskThreshold = { 0 }
        var delivered: [UNNotificationContent] = []
        notifier.taskDelivery = { delivered.append($0.content) }
        notifier.foregroundProcessName = { "old" }
        notifier.noteCommandRunning(true, exitStatus: nil, commandID: nil, in: nil)
        notifier.cancel()
        notifier.foregroundProcessName = { "make" }
        notifier.noteCommandSubmitted(in: nil)
        await waitUntil("idle notification") { !delivered.isEmpty }
        let content = try #require(delivered.first)
        #expect(content.body.hasPrefix("make — "))
        #expect(content.userInfo["commandID"] == nil)
    }
}
