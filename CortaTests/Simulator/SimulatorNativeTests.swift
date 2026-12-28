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
import CortaIPC
import Foundation
import Testing

@testable import Corta

struct SimulatorNativeTests {
    typealias Message = AndroidEmulatorMessages
    typealias Event = AndroidEmulatorInput.Event

    @MainActor
    @Test func displayChangesExcludeCaptureOnTheSameDevice() async throws {
        let recordings = SimulatorRecordings()
        try recordings.beginDisplayChange("A")
        #expect(throws: CortaIPCError.self) { try recordings.beginDisplayChange("A") }
        try recordings.beginDisplayChange("B")
        recordings.endDisplayChange("B")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        do {
            try await recordings.start("A", owner: "test", out: file.path)
            Issue.record("Recording started during a display change")
        } catch let error as CortaIPCError {
            #expect(error.code == "DEVICE_BUSY")
        }
        #expect(!recordings.isBusy("A"))
        recordings.endDisplayChange("A")
        try recordings.beginDisplayChange("A")
        recordings.endDisplayChange("A")
    }

    @Test func captureConfirmsTheNewDisplayAfterAProbeTimeout() async throws {
        let inner = SimulatorIntegratedPanel(id: 3, type: 0, orientation: 1, lit: true)
        var probes = 0
        func probe() async -> SimulatorIntegratedPanel? {
            probes += 1
            return probes == 2 ? inner : nil
        }
        let current = try await SimulatorIntegratedPanel.confirm(probe: probe)
        #expect(current == inner)
        #expect(probes == 2)
        do {
            _ = try await SimulatorIntegratedPanel.confirm(probe: probe)
            Issue.record("Should not record the previous display when both probes fail")
        } catch let error as CortaIPCError {
            #expect(error.code == "DISPLAY_UNAVAILABLE")
        }
        #expect(probes == 4)
    }

    @Test func onlySupportedSuccessfulDeviceResponsesCanSelectAPanel() {
        func valid(_ version: Int, _ outcome: String) -> Bool {
            let response = #"{"info":{"outcome":"\#(outcome)","jsonVersion":\#(version)}}"#
            return DeviceControlJSON.valid(Data(response.utf8))
        }
        #expect(valid(6, "success"))
        #expect(!valid(7, "success"))
        #expect(!valid(6, "cancelled"))
        #expect(!DeviceControlJSON.valid(Data("portrait".utf8)))
    }

    @Test func lockedDisplayKeepsItsPoseAfterFolding() throws {
        let json = """
            {"result":{"orientation":{"currentDeviceOrientationLocked":true},
            "displays":[{"active":true,"displayId":1,"type":{"integrated":{}},"currentOrientation":"rot270"}]}}
            """
        let panel = try #require(SimulatorIntegratedPanel.activeDisplay(in: Data(json.utf8)))
        #expect(panel.rotationLocked)
        #expect(panel.deviceOrientation == nil)
        #expect(panel.orientation == SimctlManager.PhysicalOrientation.landscapeLeft.rawValue)
    }

    @Test func screenshotCoordinatesFollowTheActiveDigitizer() throws {
        let input = CGPoint(x: 0.25, y: 0.75)
        let cases: [(String, CGPoint)] = [
            ("rot0", input),
            ("rot90", CGPoint(x: 0.75, y: 0.75)),
            ("rot180", CGPoint(x: 0.75, y: 0.25)),
            ("rot270", CGPoint(x: 0.25, y: 0.25)),
        ]
        for (angle, expected) in cases {
            let landscape = angle == "rot90" || angle == "rot270"
            let json = """
                {"result":{"displays":[{"active":true,"displayId":3,"type":{"integrated":{}},
                "nativeSize":[2007,2853],"currentOrientation":"\(angle)"}]}}
                """
            let panel = try #require(SimulatorIntegratedPanel.activeDisplay(in: Data(json.utf8)))
            #expect(panel.visibleSize?.width == (landscape ? 2853 : 2007))
            #expect(panel.visibleSize?.height == (landscape ? 2007 : 2853))
            #expect(panel.digitizerPoint(input) == expected)
            let unknown = json.replacingOccurrences(of: angle, with: "unknown")
            #expect(SimulatorIntegratedPanel.activeDisplay(in: Data(unknown.utf8)) == nil)
        }
    }

    @Test func nativeFrameFitsBothAxesWithoutMagnifying() {
        let phone = CGSize(width: 382, height: 762.5)
        let available = CGSize(width: 560, height: 720)
        let portrait = SimulatorDeviceKitPreview.fit(phone, in: available)
        #expect(abs(phone.height * portrait - 704) < 0.001)
        let rotated = CGSize(width: phone.height, height: phone.width)
        let landscape = SimulatorDeviceKitPreview.fit(rotated, in: available)
        #expect(abs(rotated.width * landscape - 544) < 0.001)
        #expect(SimulatorDeviceKitPreview.fit(phone, in: CGSize(width: 960, height: 960)) == 1)
        #expect(SimulatorDeviceKitPreview.fit(.zero, in: available) == 1)
    }

    @Test func bothDisplaysReserveTheSameFoldingCanvas() {
        func screen(_ id: Int, width: CGFloat, height: CGFloat) -> SimulatorDisplaySpec {
            let size = CGSize(width: width, height: height)
            return SimulatorDisplaySpec(screenID: id, pixelSize: size, logicalSize: size, cornerRadii: .zero,
                                        bezelRatio: 0, buttons: [])
        }
        let panels = [screen(1, width: 466, height: 678), screen(3, width: 669, height: 951)]
        let available = CGSize(width: 560, height: 720)
        for width in [CGFloat(332), 560, 720] {
            let viewport = CGSize(width: width, height: available.height)
            let scale = SimulatorDeviceKitPreview.foldingScale(displays: panels, available: viewport)
            #expect(abs(scale * 951 * 1.035 - (width - 16)) < 0.001)
            #expect(scale == SimulatorDeviceKitPreview.foldingScale(displays: panels.reversed(), available: viewport))
        }
    }

    @Test func nativePreviewDisablesImplicitClipboardSharingPerDevice() throws {
        let target = UUID()
        let other = UUID().uuidString
        let original: [String: Any] = [
            "AppleLocale": "zh_CN",
            "DevicePreferences": [
                target.uuidString: ["pasteboardSyncEnabled": true, "preserve": true],
                other: ["pasteboardSyncEnabled": true],
            ],
        ]
        let isolated = SimulatorDeviceKit.clipboardArguments(for: target, preserving: original)
        let devices = try #require(isolated["DevicePreferences"] as? [String: [String: Bool]])
        #expect(devices[target.uuidString]?["pasteboardSyncEnabled"] == false)
        #expect(devices[target.uuidString.lowercased()]?["pasteboardSyncEnabled"] == false)
        #expect(devices[target.uuidString]?["preserve"] == true)
        #expect(devices[other]?["pasteboardSyncEnabled"] == true)
        #expect(isolated["AppleLocale"] as? String == "zh_CN")
    }

    @Test func nativeZoomOnlyTracksThePhysicalHinge() {
        let zoom = SimulatorDeviceKitPreview.canvasZoom
        for angle: Double in [0, 6, 12] {
            #expect(zoom(angle) == 1.24)
        }
        for angle: Double in [-1, 107, 130, 180, 181, .infinity, .nan] {
            #expect(zoom(angle) == 1)
        }
        let opening = (0...180).map { zoom(Double($0)) }
        #expect(zip(opening, opening.dropFirst()).allSatisfy { first, second in
            first >= second && first - second < 0.004
        })
        for angle: Double in [0, 55, 130, 30, 180, 0, 175, 20] {
            #expect(zoom(angle) == opening[Int(angle)])
        }
    }

    @Test func sourceMetadataUsesPanelCoordinates() throws {
        let folded = [UInt8](arrayLiteral: 8, 100, 16, 80, 24, 11, 32, 12)
        var format = Message.field(2, bytes: [8, 1])
        format += Message.field(7, bytes: folded) + Message.field(8, varint: 1)
        let packet = Message.field(1, bytes: format) + [40, 4, 48, 72]
        let frame = try #require(Message.frame(from: packet[...]))
        #expect(frame.sequence == 4)
        #expect(frame.timestampUs == 72)
        #expect(frame.display.mode == .foldable)
        #expect(frame.display.orientation == .landscapeLeft)
        #expect(frame.display.folded == CGRect(x: 11, y: 12, width: 100, height: 80))
        let first = frame.display.pixel(.zero, panel: CGSize(width: 400, height: 600))
        #expect(first.x == 110 && first.y == 12)
        let last = frame.display.pixel(CGPoint(x: 1, y: 1), panel: CGSize(width: 400, height: 600))
        #expect(last.x == 11 && last.y == 91)
    }

    @MainActor
    @Test func magnificationRequestsNativeDetailAndRestoresTheBackingSize() throws {
        let panel = CGSize(width: 1_080, height: 1_800)
        let layout = SimulatorDeviceStageLayout(
            panelAspectSize: panel, availableSize: CGSize(width: 420, height: 640),
            isTurned: false, isAndroid: true, isTablet: false,
            display: SimulatorDeviceChromeProfile.defaultPhone.display(matching: panel))
        #expect(layout.previewZoom(2, backingScale: 1, panel: panel) == 2)
        let zoom = layout.previewZoom(2, backingScale: 2, panel: panel)
        #expect(zoom > 1 && zoom < 2)
        #expect(layout.pixelSize(scale: 2 * zoom) == panel)
        #expect(layout.previewZoom(1, backingScale: 2, panel: panel) == 1)
        #expect(layout.previewZoom(2, backingScale: 2, panel: .zero) == 1)

        let view = SimulatorMetalSurfaceView(frame: NSRect(origin: .zero, size: layout.screenSize))
        let normal = layout.pixelSize(scale: 2)
        view.requestedPixelSize = layout.pixelSize(scale: 2 * zoom)
        view.refreshDrawableSize()
        let enlarged = try #require(view.metalLayer?.drawableSize)
        #expect(enlarged.height > normal.height)
        #expect(enlarged == panel)
        view.requestedPixelSize = normal
        view.refreshDrawableSize()
        #expect(view.metalLayer?.drawableSize == normal)
    }

    @Test func redirectedTouchUsesSourceLcdNotCoverCrop() {
        let display = Message.Display(rotation: 0, folded: CGRect(x: 1_120, y: 20, width: 1_080, height: 1_800))
        let panel = CGSize(width: 2_208, height: 1_840)
        let center = CGPoint(x: 0.5, y: 0.5)
        let crop = display.pixel(center, panel: panel)
        #expect(crop.x == 1_660 && crop.y == 920)
        let routed = display.pixel(center, panel: panel, redirect: true)
        #expect(routed.x == 1_104 && routed.y == 920)
        let quarter = display.pixel(CGPoint(x: 0.25, y: 0.75), panel: panel, redirect: true)
        #expect(quarter.x == 552 && quarter.y == 1_380)
    }

    @Test func chordAndInterruptedTouchHaveBalancedReleases() throws {
        let chord = try #require(
            AndroidEmulatorManager.keyChord(key: "A", modifiers: [.shift, .control], special: false))
        #expect(chord == [.key("Control", .down), .key("Shift", .down), .key("a", .press),
                          .key("Shift", .up), .key("Control", .up)])
        #expect(AndroidEmulatorManager.keyChord(key: "a", modifiers: .command, special: false) == nil)
        var held = AndroidEmulatorInput.HeldInput()
        for key in chord.prefix(3) { held.record(key) }
        held.record(.touch(x: 13, y: 20, pressed: true, isDrag: false))
        let lift = Event.touch(x: 13, y: 20, pressed: false, isDrag: false)
        #expect(held.releases == ([lift] + chord.suffix(2)).compactMap(\.streamPayload))
        held.record(lift)
        for key in chord.suffix(2) { held.record(key) }
        #expect(held.isEmpty)
        let release = Message.touch(x: 0, y: 0, pressed: false) + Message.touch(x: 1, y: 1, pressed: false, id: 1)
        held.record(.contacts([], release: release))
        held.record(.mouse(x: 20, y: 30, buttons: 2))
        #expect(held.releases.count == 2)
        held.record(.contacts(release))
        held.record(.mouse(x: 20, y: 30, buttons: 0))
        #expect(held.isEmpty)
    }

}

extension SimulatorNativeTests {
    @Test func disconnectBeforeUnaryReplyStillReleasesInput() {
        var held = AndroidEmulatorInput.HeldInput()
        held.sending(.touch(x: 40, y: 12, pressed: true, isDrag: false))
        held.sending(.touch(x: 48, y: 57, pressed: true, isDrag: true))
        held.sending(.key("Shift", .down))
        held.sending(.mouse(x: 60, y: 30, buttons: 2))
        let up: [Event] = [.touch(x: 48, y: 57, pressed: false, isDrag: false),
                           .mouse(x: 60, y: 30, buttons: 0), .key("Shift", .up)]
        for event in up { held.sending(event) }
        #expect(held.releaseEvents == up)
        for event in up { held.record(event) }
        #expect(held.isEmpty)
        held.sending(.contacts([1, 2], release: [3, 4]))
        held.sending(.contacts([3, 4]))
        #expect(held.releaseEvents == [.contacts([3, 4])])
        held.record(.contacts([3, 4]))
        #expect(held.isEmpty)
    }

    @Test func rejectsDamagedMetadata() {
        #expect(Message.frame(from: [10, 4, 18, 2, 8, 4]) == nil)
        #expect(Message.frame(from: [10, 4, 58, 2, 8, 128]) == nil)
        #expect(Message.frame(from: [10, 2, 18, 0])?.display.orientation == .portrait)
        #expect(Message.posture([24, 2]) == .halfOpen)
        #expect(Message.posture([24, 99]) == nil)
    }

    @Test func sourceGapsHandleWrapAndNewSubscriptions() {
        var metrics = AndroidStreamStatistics()
        metrics.record(.init(sequence: UInt64(UInt32.max)), generation: 1)
        metrics.record(.init(sequence: 0), generation: 1)
        metrics.record(.init(sequence: 3), generation: 1)
        metrics.record(.init(sequence: 37, timestampUs: 101), generation: 2)
        #expect(metrics.skipped == 2)
        #expect(metrics.received == 4)
        #expect(metrics.timestampUs == 101)
    }

    @Test func orderedInputCarriesBothFingersAndWheel() throws {
        let contacts = Message.touch(x: 10, y: 20, pressed: true)
            + Message.touch(x: 20, y: 10, pressed: true, id: 1)
        let payload = try #require(Event.contacts(contacts).streamPayload)
        #expect(Message.nested(2, in: payload[...]) == contacts[...])
        #expect(Event.mouse(x: 10, y: 20, buttons: 2).streamPayload?.first == 26)
        #expect(Event.key("GoHome", .press).streamPayload?.first == 10)
        #expect(Event.wheel(dx: -1, dy: 2).streamPayload?.first == 50)
        #expect(Event.clipboard("text").streamPayload == nil)
    }

    @Test func successfulTerminationAloneDoesNotImplyBooted() {
        #expect(SimctlManager.bootReportedFailure(Data("Data Migration Failed".utf8)))
        #expect(SimctlManager.bootReportedFailure(Data("Status=3\n\tData Migration Failed\n".utf8)))
        #expect(!SimctlManager.bootReportedFailure(Data("Monitoring boot status for Data Migration Failed.".utf8)))
        #expect(!SimctlManager.bootReportedFailure(Data("Finished".utf8)))
    }
}
