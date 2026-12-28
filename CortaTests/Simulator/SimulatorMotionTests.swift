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
import CoreMedia
import CoreVideo
import CortaIPC
import QuartzCore
@preconcurrency import ScreenCaptureKit
import Synchronization
import Testing

@testable import Corta

/// DeviceKit owns its own layer. Count changes in the moving blue stripes
/// of the disposable fixture using only this process's nonactivating panel.
/// This measures visible content changes, not DeviceKit's GPU submissions.
struct SimulatorMotionTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_FOLD"] != nil))
    func firstFold() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_FOLD"])
        let device = try await unfoldedFixture(id)
        if ProcessInfo.processInfo.environment["CORTA_TEST_PLAIN_DEVICEKIT"] == "1" {
            let window = try await MotionPanel.plainViewer(id: id)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .seconds(4))
            try await observeFolds(nil, window: window, id: id)
            return
        }
        let sidebar = SimulatorSidebarViewController()
        let window = Self.window(sidebar)
        defer { sidebar.stop(); window.orderOut(nil) }
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await waitForCanvas(sidebar, window: window, id: id)
        try await observeFolds(sidebar, window: window, id: id)
    }

    @MainActor func unfoldedFixture(_ id: String) async throws -> CortaIPCDevice {
        let devices = try await SimctlManager.listDevices()
        let device = try #require(devices.first {
            $0.udid == id && $0.state == "Booted" && $0.name.hasPrefix("Corta-Isolated-")
        })
        let initial = try await SimulatorIntegratedPanel.confirmed(udid: id)
        if initial.hingeAction == .unfold {
            _ = try await SimulatorHIDBridge.shared.switchDisplay(.unfold, udid: id, from: initial)
            try await Task.sleep(for: .seconds(1))
        }
        return device
    }

    @MainActor private func observeFolds(
        _ sidebar: SimulatorSidebarViewController?, window: NSWindow, id: String
    ) async throws {
        let capture = try await Self.capture(window)
        let observer = OutlineObserver()
        let stream = SCStream(filter: capture.0, configuration: capture.1, delegate: nil)
        try stream.addStreamOutput(observer, type: .screen, sampleHandlerQueue: observer.queue)
        try await stream.startCapture()
        do {
            try await Self.save(capture, name: "duo-initial")
            let host = try #require(sidebar?.view.subviews.first ?? window.contentView)
            for index in 0..<4 {
                let close = index.isMultiple(of: 2)
                let start = CACurrentMediaTime()
                try postPose(to: window, host: host, index: index, closing: close)
                try await Task.sleep(for: .milliseconds(2400))
                let sample = observer.samples.withLock { $0.filter { $0.time >= start } }
                if observer.checkMarkers { observer.checkMotion(index: index, since: start) }
                let widths = sample.map { $0.width }
                try #require(!widths.isEmpty)
                let minimum = try #require(widths.min())
                let height = try #require(sample.map { $0.height }.min())
                let threshold = Int(min(window.frame.width, window.frame.height) * window.backingScaleFactor * 0.2)
                print("Corta minimum outline", index, minimum, height)
                #expect(min(minimum, height) > threshold, "Duo stopped edge-on")
                let report = sample.map { "\(Int(($0.time - start) * 1000))=\($0.width)" }
                print("Corta widths", index, report.joined(separator: ","))
                if let sidebar {
                    print("Corta pose after", sidebar.model.nativePose as Any, sidebar.model.hidError as Any)
                    #expect(sidebar.model.nativeDisplayID == id && sidebar.screenStream == nil)
                }
                if index == 0 { try await Self.save(capture, name: "duo-after") }
                let panel = try await SimulatorIntegratedPanel.confirmed(udid: id)
                try #require((panel.id == panel.primaryID) == close)
            }
        } catch {
            try? await stream.stopCapture()
            throw error
        }
        try await stream.stopCapture()
    }

    @MainActor func waitForCanvas(
        _ sidebar: SimulatorSidebarViewController, window: NSWindow, id: String
    ) async throws {
        let attached = CACurrentMediaTime()
        let deadline = ContinuousClock.now + .seconds(32)
        while !sidebar.model.nativeControlsReady, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        print("Corta ready", CACurrentMediaTime() - attached, sidebar.model.chromeProfile.displays.map(\.logicalSize))
        print("Corta initial pose", sidebar.model.nativePose as Any, sidebar.model.nativePoseRevision)
        try #require(sidebar.model.nativeControlsReady && sidebar.model.nativePoseInput == true)
        try #require(window.occlusionState.contains(.visible) && sidebar.model.nativeDisplayID == id)
        try #require(sidebar.model.isDualScreenIOS)
    }

    @MainActor private func postPose(to window: NSWindow, host: NSView, index: Int, closing: Bool) throws {
        let point = NSPoint(x: host.frame.midX + (closing ? 43 : 111), y: host.frame.minY + 58)
        print("Corta fold", index, closing ? "close" : "open", point, CACurrentMediaTime())
        // Events are routed to this test panel alone, with no global mouse input.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: CACurrentMediaTime(),
                windowNumber: window.windowNumber, context: nil, eventNumber: index + 1,
                clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: false)
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_PIXEL"] == "1"))
    func pixelPreview() async throws {
        let id = AndroidEmulatorManager.makeUDID(avdName: "Corta_Test_Pixel_10")
        let devices = await AndroidEmulatorManager.listDevices()
        let device = try #require(devices.first { $0.udid == id && $0.state == "Booted" })
        let sidebar = SimulatorSidebarViewController()
        let window = Self.window(sidebar)
        defer { sidebar.stop(); window.orderOut(nil) }
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await Task.sleep(for: .seconds(4))
        try #require(window.occlusionState.contains(.visible) && sidebar.model.isPresenting)
        let capture = try await Self.capture(window)
        try await Self.save(capture, name: "pixel")
        let stream = try #require(sidebar.androidScreenStream)
        let start = stream.metrics
        let started = CACurrentMediaTime()
        try await Task.sleep(for: .seconds(8))
        let end = stream.metrics
        print("Corta Pixel", sidebar.model.liveSurfaceSize, sidebar.androidDisplayPixelSize,
              "received/s", Double(end.received - start.received) / (CACurrentMediaTime() - started),
              "source gaps", end.skipped - start.skipped)
        #expect(sidebar.model.chromeProfile.androidSkin?.mask != nil)
        #expect(sidebar.liveDisplayController.renderer.hasPresented)
    }

    @MainActor static func window(_ sidebar: SimulatorSidebarViewController) -> NSPanel {
        let rect = NSRect(x: 50, y: 40, width: 670, height: 820)
        let monitor = ProcessInfo.processInfo.environment["CORTA_FOLD_MARKERS"] == "1"
        let window = MotionPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                             backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.setContentSize(rect.size)
        sidebar.model.canvasColor = .white
        if monitor {
            window.ignoresMouseEvents = true
            window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
            window.orderBack(nil)
        } else {
            window.orderFront(nil)
        }
        return window
    }

    typealias Capture = (SCContentFilter, SCStreamConfiguration)
    @MainActor static func capture(_ window: NSWindow) async throws -> Capture {
        let own = try await SCShareableContent.currentProcess
        let item = try #require(own.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let settings = SCStreamConfiguration()
        settings.width = Int(window.frame.width * window.backingScaleFactor)
        settings.height = Int(window.frame.height * window.backingScaleFactor)
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        return (SCContentFilter(desktopIndependentWindow: item), settings)
    }

    @MainActor static func save(_ capture: Capture, name: String) async throws {
        guard ProcessInfo.processInfo.environment["CORTA_TEST_CAPTURE"] == "1" else { return }
        let image = try await SCScreenshotManager.captureImage(contentFilter: capture.0, configuration: capture.1)
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Corta-\(name)-\(UUID()).png")
        try png.write(to: file, options: .withoutOverwriting)
        print("Corta fixture", file.path)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_NATIVE"] != nil))
    func nativeMotion() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_NATIVE"])
        let devices = try await SimctlManager.listDevices()
        let device = try #require(devices.first {
            $0.udid == id && $0.state == "Booted" && $0.name.hasPrefix("Corta-Isolated-")
        })
        let sidebar = SimulatorSidebarViewController()
        let rect = NSRect(x: 40, y: 60, width: 320, height: 620)
        let window = NSPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                             backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.setContentSize(rect.size)
        window.orderFront(nil)
        defer { sidebar.stop(); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))
        try #require(window.occlusionState.contains(.visible), "A visible desktop is required for this test.")
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await Task.sleep(for: .seconds(5))
        try #require(sidebar.model.nativeDisplayID == id && sidebar.screenStream == nil)
        let own = try await SCShareableContent.currentProcess
        let item = try #require(own.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: item)
        let settings = SCStreamConfiguration()
        settings.width = Int(rect.width * window.backingScaleFactor)
        settings.height = Int(rect.height * window.backingScaleFactor)
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        let stream = SCStream(filter: filter, configuration: settings, delegate: nil)
        let observer = StripeObserver()
        try stream.addStreamOutput(observer, type: .screen, sampleHandlerQueue: observer.queue)
        try await stream.startCapture()
        do { try await Task.sleep(for: .seconds(12)) } catch {
            try await stream.stopCapture()
            throw error
        }
        try await stream.stopCapture()
        let sample = observer.result
        print("Corta native captured", sample.count, "changes", sample.changes, "seconds", sample.elapsed)
        #expect(sample.elapsed >= 10)
        #expect(Double(sample.changes) > sample.elapsed * 58)
    }
}

private nonisolated final class StripeObserver: NSObject, SCStreamOutput, Sendable {
    struct Sample {
        var count = 0
        var changes = 0
        var lastPattern: [UInt8] = []
        var first: Double?
        var elapsed: Double = 0
    }

    let queue = DispatchQueue(label: "dev.noahqin.CortaTests.content")
    private let state = Mutex(Sample())
    var result: Sample { state.withLock { $0 } }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = buffer.imageBuffer,
            CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let stride = CVPixelBufferGetBytesPerRow(image)
        let column = CVPixelBufferGetWidth(image) / 2 * 4
        let height = CVPixelBufferGetHeight(image)
        var pattern = [UInt8]()
        for y in (height * 2 / 5)..<(height * 3 / 5) {
            let offset = stride * y + column
            let blue = base.load(fromByteOffset: offset, as: UInt8.self)
            let red = base.load(fromByteOffset: offset + 2, as: UInt8.self)
            pattern.append(blue > 160 && blue > red ? (blue - red) / 8 : 0)
        }
        let timestamp = buffer.presentationTimeStamp.seconds
        state.withLock { result in
            if result.first == nil { result.first = timestamp }
            result.elapsed = timestamp - (result.first ?? timestamp)
            result.count += 1
            if pattern != result.lastPattern && pattern.contains(where: { $0 > 4 }) {
                result.changes += 1
                result.lastPattern = pattern
            }
        }
    }
}

nonisolated final class OutlineObserver: NSObject, SCStreamOutput, Sendable {
    struct Sample {
        let time: Double
        let width: Int
        let height: Int
        let tilt: Int
    }
    let checkMarkers = ProcessInfo.processInfo.environment["CORTA_FOLD_MARKERS"] == "1"
    let poses = Mutex<[(Double, FoldMarkerDetector.Marker)]>([])
    let samples = Mutex<[Sample]>([])
    let queue = DispatchQueue(label: "dev.noahqin.CortaTests.fold")
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = buffer.imageBuffer,
            CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let width = CVPixelBufferGetWidth(image)
        let row = base.advanced(by: CVPixelBufferGetHeight(image) / 2 * CVPixelBufferGetBytesPerRow(image))
        let columns = (width / 24)..<(width - width / 24)
        let dark = { (x: Int) in row.load(fromByteOffset: x * 4 + 2, as: UInt8.self) < 210 }
        let span = (columns.last(where: dark) ?? 0) - (columns.first(where: dark) ?? 0)
        let height = CVPixelBufferGetHeight(image)
        let column = base.advanced(by: (width / 2) * 4 + 2)
        let stride = CVPixelBufferGetBytesPerRow(image)
        // Exclude the toolbar and header. At a horizontal edge-on pose,
        // the center row is still wide while this column collapses.
        let rows = (height / 8)..<(height * 7 / 8)
        let ink = { (y: Int) in column.load(fromByteOffset: y * stride, as: UInt8.self) < 210 }
        let vertical = (rows.last(where: ink) ?? 0) - (rows.first(where: ink) ?? 0)
        // The diagonals have almost equal spans for an axis-aligned phone,
        // even while its size changes. A genuine quarter-turn separates them.
        let reach = min(width / 2 - 1, height * 3 / 8)
        func diagonal(_ sign: Int) -> Int {
            let step = stride + sign * 4
            let center = column.advanced(by: height / 2 * stride)
            let dots = (-reach)...reach
            let ink = { (offset: Int) in center.load(fromByteOffset: step * offset, as: UInt8.self) < 210 }
            return (dots.last(where: ink) ?? 0) - (dots.first(where: ink) ?? 0)
        }
        let tilt = diagonal(-1) - diagonal(1)
        let time = buffer.presentationTimeStamp.seconds
        if checkMarkers {
            let pose = FoldMarkerDetector.detect(base, width: width, height: height, rowBytes: stride)
            poses.withLock { $0.append((time, pose)) }
        }
        samples.withLock {
            if $0.last?.width != span || $0.last?.height != vertical {
                $0.append(Sample(time: time, width: span, height: vertical, tilt: tilt))
            }
        }
    }
}
