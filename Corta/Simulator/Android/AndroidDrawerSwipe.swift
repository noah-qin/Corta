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

/// Launcher3 measures a fling in guest pixels. A short, fast pointer drag
/// can stop just below its threshold once the emulator resamples the lift.
/// Keep ordinary drags, the guest back stack and multi-touch untouched.
nonisolated struct AndroidDrawerSwipe {
    let origin: CGPoint
    let started: TimeInterval
    private(set) var furthest: CGFloat
    private(set) var lastMotion: TimeInterval
    private(set) var sideways: CGFloat = 0

    init(_ point: CGPoint, at timestamp: TimeInterval) {
        origin = point
        started = timestamp
        furthest = point.y
        lastMotion = timestamp
    }

    mutating func move(_ point: CGPoint, at timestamp: TimeInterval) {
        sideways = max(sideways, abs(point.x - origin.x))
        if point.y > furthest {
            furthest = point.y
            lastMotion = timestamp
        }
    }

    var canProbe: Bool {
        canProbeOrigin && furthest - origin.y >= 0.025 && sideways < 0.07 && lastMotion - started < 0.20
    }

    func landing(at end: CGPoint, lifted: TimeInterval, inDrawer: Bool) -> CGPoint? {
        let dy = end.y - origin.y
        let elapsed = lifted - started
        guard inDrawer, canProbeOrigin, (0.12..<0.35).contains(dy), elapsed > 0,
            dy / elapsed >= 0.72, lifted - lastMotion < 0.080, furthest - end.y < 0.012,
            max(sideways, abs(end.x - origin.x)) < dy * 0.40 else { return nil }
        let y = min(origin.y + 0.36, end.y + 0.17, 0.96)
        guard y > end.y + 0.008 else { return nil }
        return CGPoint(x: end.x, y: y)
    }

    private var canProbeOrigin: Bool {
        (0.10...0.72).contains(origin.y) && (0.12...0.88).contains(origin.x)
    }

    /// "activity top" includes background tasks and can block on a stopped
    /// app. Query only the focused launcher. Filter entirely on the guest.
    /// Only the result of a positive match leaves the emulator.
    static func isOpen(serial: String) async -> Bool {
        guard !Task.isCancelled, let sdk = AndroidSDKLocator.locate() else { return false }
        let command = """
            launcher=$(dumpsys activity activities | awk '
              /mCurrentFocus=Window[{]/ && $2 ~ /^u[0-9]+$/ {
                  split($3, parts, "/")
                  if (parts[1] == "com.google.android.apps.nexuslauncher" || parts[1] == "com.android.launcher3")
                      print parts[1]
              }')
            case "$launcher" in
            com.google.android.apps.nexuslauncher|com.android.launcher3)
                dumpsys activity "$launcher" | awk '
                  /^[ ]*ACTIVITY / { active=drawer=0 }
                  /mResumed=true/ { active=1 }
                  /mCurrentStableState:AllApps/ { drawer=1 }
                  active && drawer { found=1 }
                  END { if (found) print "open" }' ;;
            esac
            """
        guard let reply = try? await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "shell", command],
            environment: sdk.environment, timeoutSeconds: 0.5),
            reply.status == 0, !Task.isCancelled else { return false }
        return String(decoding: reply.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "open"
    }
}
