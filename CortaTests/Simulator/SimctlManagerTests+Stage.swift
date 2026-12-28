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
import CoreVideo
import CortaIPC
import Foundation
import IOSurface
import Metal
import Synchronization
import Testing
@testable import Corta

extension SimctlManagerTests {
    @Test("SimulatorDeviceStageLayout fits rotated iPad Pro at full landscape size without scaling")
    func stageLayoutFitsLandscapeIPadPro() {
        let display = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1668, height: 2420),
            logicalSize: CGSize(width: 834, height: 1210),
            cornerRadii: .uniform(30),
            bezelRatio: 0.026,
            buttons: SimulatorDeviceChromeProfile.fallbackButtons(isTablet: true))

        let portrait = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1668, height: 2420),
            availableSize: CGSize(width: 308, height: 700),
            isTurned: false,
            isAndroid: false,
            isTablet: true,
            display: display)
        #expect(portrait.outerSize.width <= 308 - portrait.edgePadding * 2 + 0.5)
        #expect(portrait.outerSize.height <= 700 - portrait.edgePadding * 2 + 0.5)
        #expect(portrait.hasHardwareButtons == true)

        let landscape = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1668, height: 2420),
            availableSize: CGSize(width: 620, height: 700),
            isTurned: true,
            isAndroid: false,
            isTablet: true,
            display: display)
        // Rotated chassis: outer height is horizontal span, outer width is vertical span.
        #expect(landscape.outerSize.height <= 620 - landscape.edgePadding * 2 + 0.5)
        #expect(landscape.outerSize.width <= 700 - landscape.edgePadding * 2 + 0.5)
        // Landscape screen fills the wider panel natively rather than staying portrait-capped.
        #expect(landscape.screenSize.height > portrait.screenSize.height * 1.3)
        let aspect = landscape.screenSize.width / landscape.screenSize.height
        #expect(abs(aspect - (1668.0 / 2420.0)) < 0.002)
    }

    @Test("SimulatorDeviceStageLayout preserves asymmetric iPhone Duo corners and concentric bezel")
    func stageLayoutAsymmetricIPhoneDuoCorners() {
        let outerDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1398, height: 2034),
            logicalSize: CGSize(width: 466, height: 678),
            cornerRadii: SimulatorCornerRadii(
                topLeading: 8,
                topTrailing: 59,
                bottomLeading: 8,
                bottomTrailing: 59),
            bezelRatio: 0.028,
            buttons: SimulatorDeviceChromeProfile.fallbackButtons(isTablet: false))

        let layout = SimulatorDeviceStageLayout(
            panelAspectSize: outerDisplay.pixelSize,
            availableSize: CGSize(width: 320, height: 720),
            isTurned: false,
            isAndroid: false,
            isTablet: false,
            display: outerDisplay)

        #expect(layout.screenCornerRadii.topLeading < layout.screenCornerRadii.topTrailing)
        #expect(abs(layout.outerCornerRadii.topLeading - (layout.screenCornerRadii.topLeading + layout.bezel)) < 0.001)
        #expect(abs(layout.outerCornerRadii.topTrailing - (
            layout.screenCornerRadii.topTrailing + layout.bezel)) < 0.001)
        #expect(layout.outerCornerRadii.bottomLeading == layout.outerCornerRadii.topLeading)
        #expect(layout.outerCornerRadii.bottomTrailing == layout.outerCornerRadii.topTrailing)
    }

    @Test("SimulatorDeviceStageLayout renders Android full-bleed without hardware buttons")
    func stageLayoutAndroidNoButtonsFullCoverage() {
        let phoneDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1080, height: 2400),
            logicalSize: CGSize(width: 411, height: 914),
            cornerRadii: .zero,
            bezelRatio: 0.028,
            buttons: [])

        let phone = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1080, height: 2400),
            availableSize: CGSize(width: 308, height: 700),
            isTurned: false,
            isAndroid: true,
            isTablet: false,
            display: phoneDisplay)
        #expect(phone.hasHardwareButtons == false)
        #expect(phone.outerSize.width <= 308 - phone.edgePadding * 2 + 0.5)
        #expect(phone.outerSize.height <= 700 - phone.edgePadding * 2 + 0.5)
        #expect(phone.screenCornerRadii.topLeading >= 15)
        #expect(phone.screenCornerRadii.topLeading <= 21)
        #expect(abs((phone.screenSize.width / phone.screenSize.height) - (1080.0 / 2400.0)) < 0.002)

        let pixelDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1344, height: 2992),
            logicalSize: CGSize(width: 448, height: 997),
            cornerRadii: .zero,
            bezelRatio: 0.028,
            buttons: [])
        let pixel = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1344, height: 2992),
            availableSize: CGSize(width: 308, height: 700),
            isTurned: false,
            isAndroid: true,
            isTablet: false,
            display: pixelDisplay,
            androidCornerRadiiPixels: .uniform(153),
            androidPanelSize: CGSize(width: 1344, height: 2992))
        let expectedPixelRadius = (153.0 / 1344.0) * 1.12 * pixel.screenSize.width
        #expect(abs(pixel.screenCornerRadii.topLeading - expectedPixelRadius) < 0.05)
        #expect(abs(pixel.outerCornerRadii.topLeading - (pixel.screenCornerRadii.topLeading + pixel.bezel)) < 0.001)

    }

    @Test("Android tablet layout fits a landscape device without hardware buttons")
    func androidTabletLayout() {
        let tabletDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 2560, height: 1600),
            logicalSize: CGSize(width: 1280, height: 800),
            cornerRadii: .zero,
            bezelRatio: 0.024,
            buttons: [])
        let tablet = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 2560, height: 1600),
            availableSize: CGSize(width: 520, height: 700),
            isTurned: false,
            isAndroid: true,
            isTablet: true,
            display: tabletDisplay)
        #expect(tablet.hasHardwareButtons == false)
        #expect(tablet.outerSize.width <= 520 - tablet.edgePadding * 2 + 0.5)
        #expect(tablet.outerSize.height <= 700 - tablet.edgePadding * 2 + 0.5)
        #expect(tablet.screenSize.width > tablet.screenSize.height)
        #expect(abs((tablet.screenSize.width / tablet.screenSize.height) - (2560.0 / 1600.0)) < 0.002)
    }
}
