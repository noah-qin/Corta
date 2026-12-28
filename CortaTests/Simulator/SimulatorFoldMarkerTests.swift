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
import SwiftUI
import Synchronization
import Testing

@testable import Corta

/// The opt-in guest draws red above green. Only its test window is sampled.
nonisolated struct FoldMarkerDetector {
    enum Marker: String { case upright, inverted, sideways, dark, missing }

    private var red = SIMD3<Int>(repeating: 0)
    private var green = SIMD3<Int>(repeating: 0)
    private var bright = 0

    mutating func sample(_ pixel: UInt32, x: Int, y: Int) {
        guard pixel >> 24 > 128 else { return }
        let r = (pixel >> 16) & 255, g = (pixel >> 8) & 255, b = pixel & 255
        if r > 170 && g < 120 && b < 120 { red &+= SIMD3(x, y, 1) }
        if g > 120 && r < 130 && b < 155 && g > r + 40 { green &+= SIMD3(x, y, 1) }
        if max(r, g, b) > 70 && abs(x) < 40 && abs(y) < 80 { bright += 1 }
    }

    var pose: Marker {
        guard red.z >= 4 && green.z >= 4 else { return bright < 5 ? .dark : .missing }
        let dx = red.x / red.z - green.x / green.z
        let dy = red.y / red.z - green.y / green.z
        if abs(dx) >= abs(dy) { return .sideways }
        return dy < 0 ? .upright : .inverted
    }

    static func detect(_ base: UnsafeMutableRawPointer, width: Int, height: Int, rowBytes: Int) -> Marker {
        var detector = Self()
        for y in stride(from: height / 5, to: height * 4 / 5, by: 16) {
            for x in stride(from: width / 5, to: width * 4 / 5, by: 16) {
                let pixel = base.load(fromByteOffset: y * rowBytes + 4 * x, as: UInt32.self)
                detector.sample(pixel, x: x - width / 2, y: y - height / 2)
            }
        }
        return detector.pose
    }
}

/// The test can stay behind other apps. ScreenCaptureKit sees only this panel.
final class MotionPanel: NSPanel {
    /// Reference run with Xcode's DeviceView and pose control only. Never
    /// replace the selected device in the user's own Device Hub window.
    static func plainViewer(id: String) async throws -> MotionPanel {
        try #require(ProcessInfo.processInfo.environment["CORTA_FOLD_MARKERS"] == "1")
        let uuid = try #require(UUID(uuidString: id))
        let device = try #require(await SimulatorDeviceKit.view(udid: id))
        let provider = try #require(await SimulatorDeviceKit.actionProvider())
        var controls = provider(uuid) { print("Corta provider error", $0) }
        for _ in 0..<25 where controls.count < 2 {
            try await Task.sleep(for: .milliseconds(200))
            controls = provider(uuid) { print("Corta provider error", $0) }
        }
        try #require(controls.count == 2)
        let rect = NSRect(x: 50, y: 40, width: 670, height: 820)
        let window = MotionPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                                 backing: .buffered, defer: false)
        let view = ZStack {
            Color.white
            device.scaleEffect(0.57).position(x: 335, y: 385)
            controls[1].labelStyle(.iconOnly).fixedSize().position(x: 412, y: 762)
        }.frame(width: rect.width, height: rect.height)
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(rect.size)
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        window.orderBack(nil)
        return window
    }

    override var occlusionState: NSWindow.OcclusionState {
        if ProcessInfo.processInfo.environment["CORTA_FOLD_MARKERS"] == "1" { return .visible }
        return super.occlusionState
    }
}

extension OutlineObserver {
    func checkMotion(index: Int, since start: Double) {
        let records = poses.withLock { $0.filter { $0.0 >= start } }
        var previous: FoldMarkerDetector.Marker?
        var transitions = [String]()
        for (time, value) in records where value != previous {
            transitions.append("\(Int((time - start) * 1000))=\(value.rawValue)")
            previous = value
        }
        print("Corta native markers", index, records.count, transitions.joined(separator: ","))
        #expect(!records.isEmpty && records.allSatisfy { $0.1 == .upright })
    }
}

struct SimulatorFoldMarkerTests {
    @Test func distinguishesOrientationAndBlankFrames() {
        var detector = FoldMarkerDetector()
        #expect(detector.pose == .dark)
        for i in 0..<6 { detector.sample(0xffffffff, x: 0, y: i) }
        #expect(detector.pose == .missing)
        for (x, y, pose) in [(0, -20, FoldMarkerDetector.Marker.upright), (20, 0, .sideways), (0, 20, .inverted)] {
            detector = FoldMarkerDetector()
            for i in 0..<6 {
                detector.sample(0xffff0000, x: x, y: y + i)
                detector.sample(0xff00ff00, x: -x, y: -y + i)
            }
            #expect(detector.pose == pose)
        }
    }
}
