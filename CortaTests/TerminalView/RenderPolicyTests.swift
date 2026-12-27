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

import Metal
import QuartzCore
import Testing

@testable import Corta

/// `RenderPolicy`'s frame-rate ceiling adaptation, checked against
/// `FrameScheduler`'s remembered `preferredFrameRateRange` rather than a
/// live `CAMetalDisplayLink` (which needs a real window and vsync to do
/// anything observable) — `FrameScheduler.preferredFrameRateRange`'s getter
/// returns the last-requested value regardless of whether a link exists
/// (`FrameScheduler.swift`), which is exactly the seam this suite needs.
@MainActor
@Suite("RenderPolicy")
struct RenderPolicyTests {
    private static func makeScheduler() -> FrameScheduler {
        FrameScheduler(metalLayer: CAMetalLayer())
    }

    @Test func constructingWithNoWindowDoesNotCrash() {
        let scheduler = Self.makeScheduler()
        // Real thermal/Low Power Mode state on the test machine is not
        // something this suite controls, so this only asserts init and
        // `apply()` run to completion without crashing on a `nil` window —
        // the deterministic policy behaviour (scrolling) is covered below.
        let policy = RenderPolicy(scheduler: scheduler, window: nil)
        _ = policy
    }

    @Test func scrollingLiftsTheCeilingToUnrestricted() {
        let scheduler = Self.makeScheduler()
        // A restricted starting point the policy would not otherwise
        // choose on its own here, so lifting it is observable.
        scheduler.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: 10, preferred: 5)
        let policy = RenderPolicy(scheduler: scheduler, window: nil)

        policy.scrollingStateChanged(true)
        #expect(scheduler.preferredFrameRateRange.maximum == CAFrameRateRange.default.maximum)
    }

    @Test func endingTheScrollReAppliesTheNonScrollingPolicy() {
        let scheduler = Self.makeScheduler()
        let policy = RenderPolicy(scheduler: scheduler, window: nil)

        // A value neither "scrolling" nor any real non-scrolling policy
        // state would land on, so seeing it gone after `false` proves the
        // transition re-ran `apply()` rather than merely leaving the
        // scrolling override in place.
        scheduler.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: 12345, preferred: 1)
        policy.scrollingStateChanged(true)
        #expect(scheduler.preferredFrameRateRange.maximum == CAFrameRateRange.default.maximum)

        scheduler.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: 12345, preferred: 1)
        policy.scrollingStateChanged(false)
        #expect(scheduler.preferredFrameRateRange.maximum != 12345)
    }

    @Test func repeatedIdenticalScrollStateDoesNotReapplyUnnecessarily() {
        let scheduler = Self.makeScheduler()
        let policy = RenderPolicy(scheduler: scheduler, window: nil)
        policy.scrollingStateChanged(true)
        scheduler.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: 10, preferred: 5)
        // Reporting "still scrolling" again must not reapply the policy
        // (which would stomp the value set above back to unrestricted) —
        // `RenderPolicy.scrollingStateChanged` guards on an actual change.
        policy.scrollingStateChanged(true)
        #expect(scheduler.preferredFrameRateRange.maximum == 10)
    }
    /// The table, restated: pressure caps unless interaction outranks it,
    /// interaction gets the panel's full rate, a quiet or background
    /// window idles low, and an idle window on a 120 Hz panel draws at 60.
    private static func expectDecision(for inputs: RenderPolicy.Inputs) {
        let range = RenderPolicy.range(for: inputs)
        let interacting = inputs.isTyping || inputs.isScrolling
        let fps = inputs.maximumFramesPerSecond
        if inputs.thermalState == .critical || (inputs.thermalState == .serious && !interacting) {
            #expect(range.maximum == 20 && range.preferred == 10)
        } else if interacting {
            if fps == 120 {
                #expect(range.minimum == 60 && range.maximum == 120 && range.preferred == 120)
            } else { #expect(range == .default) }
        } else if inputs.isLowPowerModeEnabled || !inputs.isWindowActive {
            #expect(range.maximum == 30 && range.preferred == 15)
        } else if fps == 120 {
            #expect(range.maximum == 120 && range.preferred == 60)
        } else { #expect(range == .default) }
    }

    @Test("Inactive splits yield to the focused editor, including on a ProMotion panel")
    func passiveSplits() {
        for fps in [60, 120] {
            var pane = RenderPolicy.Inputs(isScrolling: false, isTyping: false, thermalState: .nominal,
                isLowPowerModeEnabled: false, isWindowActive: true, maximumFramesPerSecond: fps, isFocusedPane: false)
            #expect(RenderPolicy.range(for: pane).maximum == 30)
            pane.isScrolling = true
            Self.expectDecision(for: pane)
            pane.isScrolling = false
            pane.isTyping = true
            Self.expectDecision(for: pane)
            pane.thermalState = .critical
            Self.expectDecision(for: pane)
            pane.thermalState = .nominal
            pane.isTyping = false
            pane.isFocusedPane = true
            Self.expectDecision(for: pane)
        }
    }

    @Test func decisionTable() {
        for fps in [60, 120] {
            for thermal in [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical] {
                for lowPower in [false, true] {
                    for active in [false, true] {
                        for typing in [false, true] {
                            for scrolling in [false, true] {
                                Self.expectDecision(for: .init(
                                    isScrolling: scrolling, isTyping: typing, thermalState: thermal,
                                    isLowPowerModeEnabled: lowPower, isWindowActive: active,
                                    maximumFramesPerSecond: fps))
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func typingGraceIsRearmedAndEventuallyExpires() {
        let scheduler = Self.makeScheduler()
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        var clock: TimeInterval = 100
        let policy = RenderPolicy(scheduler: scheduler, window: nil,
            scheduleTypingExpiry: { scheduled.append(($0, $1)) }, now: { clock })
        policy.noteInput()
        #expect(policy.isTyping)
        clock += 0.4
        policy.noteInput()
        // One expiry per run of keystrokes, not one per keystroke.
        #expect(scheduled.count == 1)
        #expect(scheduled[0].0 == RenderPolicy.typingGrace)
        // It fires a grace after the first key; the second key's remains.
        clock += 0.6
        scheduled[0].1.perform()
        #expect(policy.isTyping)
        #expect(scheduled.count == 2)
        #expect(abs(scheduled[1].0 - 0.4) < 1e-9)
        clock += 0.4
        scheduled[1].1.perform()
        #expect(!policy.isTyping)
    }

}
