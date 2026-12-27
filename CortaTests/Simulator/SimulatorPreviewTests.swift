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

import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import Corta

struct SimulatorPreviewTests {
    @Test func resizableOnlyUsesDeclaredModeGeometry() {
        let sizes = AndroidAVDMetadata.resizableSizes(
            "phone-0-1080-2340-420,tablet-2-1920-1200-240,unknown-9-8-7-3,oversized-1-99999-23-1")
        #expect(sizes.count == 2)
        var info = AndroidEmulatorMessages.Display()
        info.resolveMode(using: [:])
        #expect(info.mode == nil)
        info.resolveMode(using: sizes)
        #expect(info.mode == .phone)
        #expect(info.modeSize == CGSize(width: 1080, height: 2340))
        info.mode = .tablet
        info.resolveMode(using: sizes)
        #expect(info.modeSize == CGSize(width: 1920, height: 1200))
        info.mode = .desktop
        info.resolveMode(using: sizes)
        #expect(info.modeSize == nil)
    }

    @Test func previewQualityRespectsBudgetAndPanel() {
        let panel = CGSize(width: 1840, height: 2208)
        func request(_ pixels: CGFloat, saving: Bool = false) -> Int {
            AndroidScreenStream.previewLongEdge(pixels, displaySize: panel, powerSaver: saving)
        }
        #expect(request(960) == 1536)
        #expect(request(960, saving: true) == 1024)
        #expect(request(1280) == 2048)
        #expect(request(1500) == 2048)
        #expect(request(2200) == 2208)
        #expect(request(5000) == 2208)
        #expect(request(.infinity) <= 512)
    }

    @Test func onlyQuickDownwardDrawerFlickContinues() {
        let start = CGPoint(x: 0.45, y: 0.30)
        let end = CGPoint(x: 0.45, y: 0.52)
        var swipe = AndroidDrawerSwipe(start, at: 1)
        #expect(!swipe.canProbe)
        swipe.move(end, at: 1.13)
        #expect(swipe.canProbe)
        #expect((swipe.landing(at: end, lifted: 1.14, inDrawer: true)?.y ?? 0) > end.y)
        #expect(swipe.landing(at: end, lifted: 1.14, inDrawer: false) == nil)
        #expect(swipe.landing(at: end, lifted: 1.27, inDrawer: true) == nil)
        #expect(swipe.landing(at: end, lifted: 1, inDrawer: true) == nil)
        #expect(swipe.landing(at: start, lifted: 1.14, inDrawer: true) == nil)
        swipe.move(CGPoint(x: 0.45, y: 0.55), at: 1.15)
        #expect(swipe.landing(at: end, lifted: 1.16, inDrawer: true) == nil)
    }

    @Test func neverExtendEdgeScrollHorizontalDragOrUpwardFlick() {
        for (x, y, dx, dy) in [(0.02, 0.3, 0, 0.2), (0.4, 0.01, 0, 0.2), (0.3, 0.4, 0.3, 0.2),
                               (0.4, 0.5, 0, -0.2), (0.4, 0.4, 0, 0.05), (0.4, 0.3, 0, 0.5)] {
            let end = CGPoint(x: x + dx, y: y + dy)
            var swipe = AndroidDrawerSwipe(CGPoint(x: x, y: y), at: 0)
            swipe.move(end, at: 0.12)
            #expect(swipe.landing(at: end, lifted: 0.13, inDrawer: true) == nil)
        }
    }

    @Test func switchingPanelsCannotSupplyASecondChassisRotation() {
        var panel = SimulatorIntegratedPanel(
            id: 3, type: 0, orientation: SimctlManager.PhysicalOrientation.landscapeLeft.rawValue, lit: true)
        #expect(panel.previewOrientation(nativeDuo: true) == nil)
        #expect(panel.previewOrientation(nativeDuo: false) == .landscapeLeft)
        panel.deviceOrientation = .portrait
        #expect(panel.previewOrientation(nativeDuo: true) == .portrait)
        panel.deviceOrientation = .landscapeRight
        #expect(panel.previewOrientation(nativeDuo: true) == .landscapeRight)
        #expect(panel.previewOrientation(nativeDuo: false) == .landscapeLeft)
    }

    @Test func nativePoseFollowsOnlyValidMechanicalAngles() {
        #expect(SimulatorNativePose(angle: 0) == .closed)
        #expect(SimulatorNativePose(angle: 90) == .partial)
        #expect(SimulatorNativePose(angle: 130) == .partial)
        #expect(SimulatorNativePose(angle: 180) == .open)
        #expect(SimulatorNativePose(angle: .nan) == nil)
        #expect(SimulatorNativePose(angle: -1) == nil)
        #expect(SimulatorNativePose(angle: 181) == nil)
    }
}
