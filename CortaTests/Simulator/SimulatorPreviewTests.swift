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
    @MainActor @Test func duoWaitsForAVisibleNativeScreenOnEachAttachment() {
        let root = CALayer(), host = CALayer(), panel = CALayer()
        let size = CGSize(width: 626, height: 890)
        panel.bounds = CGRect(origin: .zero, size: size)
        host.addSublayer(panel)
        root.addSublayer(host)
        host.isHidden = true
        #expect(!SimulatorDuoPreparation.hasVisibleScreen(in: root, sizes: [size]))
        host.isHidden = false
        #expect(SimulatorDuoPreparation.hasVisibleScreen(in: root, sizes: [size]))
        let inner = CGSize(width: 669, height: 951)
        #expect(SimulatorDuoPreparation.hasVisibleScreen(in: root, sizes: [inner]))
        #expect(!SimulatorDuoPreparation.hasVisibleScreen(in: root, sizes: [CGSize(width: 466, height: 678)]))
        panel.opacity = 0
        #expect(!SimulatorDuoPreparation.hasVisibleScreen(in: root, sizes: [size]))
        let model = SimulatorSidebarModel()
        model.nativeDisplayID = "A"
        let session = model.nativeSession
        model.nativeCanvasReady = true
        #expect(!model.nativeControlsReady)
        model.nativePoseInput = true
        #expect(model.nativeControlsReady)
        model.nativePose = .open
        model.nativeDisplayID = nil
        #expect(!model.nativeCanvasReady && model.nativePose == nil)
        #expect(!model.nativeControlsReady && model.nativeSession != session)
        model.nativePoseInput = true
        #expect(!model.nativeControlsReady)
    }

    @Test func singlePrimaryPanelDoesNotRequireAnActiveFlag() throws {
        // devicectl JSON v6 on a booted iPhone Air, iOS 27.3.
        let json = """
        {"info":{"jsonVersion":6,"outcome":"success"},"result":{
            "displays":[{"type":{"integrated":{}},"displayId":1,"primary":true,
                         "nativeSize":[1260,2736],"currentOrientation":"rot0","nativeOrientation":"rot0"}],
            "orientation":{"currentDeviceNonFlatOrientation":"portrait","currentDeviceOrientation":"unknown",
                           "currentDeviceOrientationLocked":false}
        }}
        """
        let payload = Data(json.utf8)
        #expect(DeviceControlJSON.valid(payload))
        let panel = try #require(SimulatorIntegratedPanel.activeDisplay(in: payload))
        #expect(panel.integratedIDs == [1])
        #expect(panel.displayArguments == ["--display=1"])
        #expect(panel.visibleSize == CGSize(width: 1260, height: 2736))
        #expect(panel.deviceOrientation == .portrait)
        #expect(panel.hingeAction == nil)
    }

    @Test func missingActivityIsOnlySafeForAnUnambiguousPrimaryPanel() {
        let main = #"{"displayId":7,"type":{"integrated":{}},"primary":true,"currentOrientation":"rot90"}"#
        let external = #"{"displayId":2,"type":{"external":{}},"active":true,"currentOrientation":"rot0"}"#
        let other = #"{"displayId":3,"type":{"integrated":{}},"active":false,"currentOrientation":"rot0"}"#
        func selected(_ displays: [String]) -> UInt32? {
            let payload = #"{"result":{"displays":[\#(displays.joined(separator: ","))]}}"#
            return SimulatorIntegratedPanel.activeDisplay(in: Data(payload.utf8))?.id
        }
        #expect(selected([external, main]) == 7)
        #expect(selected([main, other]) == nil)
        #expect(selected([main, main]) == nil)
        #expect(selected([external]) == nil)
        #expect(selected([main.replacingOccurrences(of: "true", with: "false")]) == nil)
        let disabled = main.replacingOccurrences(of: #""primary":true"#, with: #""primary":true,"active":false"#)
        #expect(selected([disabled]) == nil)
        #expect(selected([main.replacingOccurrences(of: #""displayId":7,"#, with: "")]) == nil)
        #expect(selected([main.replacingOccurrences(of: "rot90", with: "unknown")]) == nil)
    }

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
        #expect(request(960) == 2208)
        #expect(request(960, saving: true) == 1024)
        #expect(request(1280) == 2208)
        #expect(request(1500) == 2208)
        #expect(request(2200) == 2208)
        #expect(request(5000) == 2208)
        #expect(request(.infinity) <= 512)
        let pixel = CGSize(width: 1344, height: 2992)
        let edge = AndroidScreenStream.previewLongEdge(1262, displaySize: pixel, powerSaver: false)
        #expect(edge == 2992)
        let frame = AndroidScreenStream.requestedFrameSize(displaySize: pixel, longEdge: edge)
        #expect(frame.width == 1344 && frame.height == 2992)
        #expect(AndroidScreenStream.previewLongEdge(1262, displaySize: pixel, powerSaver: true) == 1280)
        #expect(AndroidScreenStream.previewLongEdge(600, displaySize: pixel, powerSaver: false) == 1536)
    }

    @Test func sparseSwipesEndAtTheActualLift() {
        let start = CGPoint(x: 0.45, y: 0.30), end = CGPoint(x: 0.45, y: 0.52)
        func samples(_ moves: Int, _ elapsed: TimeInterval, _ target: CGPoint) -> [CGPoint] {
            AndroidPointerSamples.interpolate(from: start, to: target, bounds: CGSize(width: 320, height: 720),
                                               moves: moves, elapsed: elapsed)
        }
        let points = samples(1, 0.1, end)
        #expect(points.count == 3 && points.last == end)
        #expect(points.allSatisfy { (start.y...end.y).contains($0.y) && $0.x == end.x })
        #expect(samples(3, 0.1, end).isEmpty)
        #expect(samples(1, 0.3, end).isEmpty)
        #expect(samples(1, 0.1, start).isEmpty)
    }

    @Test func displayModeRoundTripsProtoDefaults() {
        typealias Message = AndroidEmulatorMessages
        #expect(Message.displayMode([]) == .phone)
        #expect(Message.displayModeRequest(.tablet) == [8, 2])
        #expect(Message.displayMode([8, 3]) == .desktop)
        #expect(Message.displayMode([8, 4]) == nil)
        #expect(Message.displayMode([8]) == nil)
    }

    @Test func aPortraitOnlyAppDoesNotPinTheLivePhoneOrRotateTouchTwice() {
        typealias Pose = SimctlManager.PhysicalOrientation
        var panel = SimulatorIntegratedPanel(id: 1, type: 0, orientation: Pose.portrait.rawValue, lit: true)
        panel.integratedIDs = [1]
        let local = CGPoint(x: 0.25, y: 0.75)
        for pose in [Pose.landscapeRight, .portraitUpsideDown, .landscapeLeft, .portrait] {
            panel.deviceOrientation = pose
            #expect(panel.previewOrientation(nativeDuo: false, liveSingleScreen: true) == pose)
            #expect(panel.previewOrientation(nativeDuo: false) == .portrait)
            #expect(panel.digitizerPoint(local, surfaceLocal: true) == local)
        }
        panel = SimulatorIntegratedPanel(id: 1, type: 0, orientation: Pose.landscapeLeft.rawValue, lit: true)
        panel.integratedIDs = [1]
        #expect(panel.previewOrientation(nativeDuo: false, liveSingleScreen: true) == .landscapeLeft)
        panel.deviceOrientation = .portrait
        panel.integratedIDs = [1, 3]
        #expect(panel.previewOrientation(nativeDuo: false, liveSingleScreen: true) == .landscapeLeft)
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
