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
import Foundation
import Testing

@testable import Corta

struct SimulatorCompatibilityTests {
    @MainActor @Test func missingHostIsRejected() async {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        do {
            try await SimctlManager.openInteractiveWindow(udid: "test", host: url, activate: false)
            Issue.record("A missing simulator host was opened")
        } catch {
            #expect((error as? CocoaError)?.code == .fileNoSuchFile)
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_HOST"] != nil))
    func launchesOnceAndReusesTheSameHost() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_HOST"])
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let identifier = "dev.noahqin.corta.tests.Host"
        try #require(Bundle(url: url)?.bundleIdentifier == identifier)
        try #require(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty)
        let first = try await SimctlManager.openInteractiveWindow(udid: "test", host: url, activate: false)
        defer { first.terminate() }
        let next = try await SimctlManager.openInteractiveWindow(udid: "test", host: url, activate: false)
        #expect(first.processIdentifier == next.processIdentifier)
        #expect(!next.isTerminated && !next.isActive)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_RUNNING_HOST"] == "1"))
    func detectsInstalledInteractiveHostWithoutActivation() throws {
        let url = try #require(SimctlManager.interactiveHost())
        let running = try #require(SimctlManager.runningInteractiveHost(at: url))
        #expect(!running.isTerminated && running.processIdentifier > 0)
        #expect(running.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
        print("Corta existing host", url.lastPathComponent, running.processIdentifier)
    }

    @Test func unavailableTabletProfilesDoNotBecomePhones() {
        for (name, tablet) in [("iPad-Pro", true), ("iPhone-Air", false)] {
            let id = "com.apple.CoreSimulator.SimDeviceType." + name
            let profile = SimulatorDeviceChrome.resolve(
                udid: nil, deviceTypeIdentifier: id, bundlePathHint: "/missing/\(name).simdevicetype")
            #expect(profile.isTablet == tablet)
            let display = profile.display(matching: .zero)
            #expect(display.shell == nil)
            #expect(display.logicalSize.width > 0 && display.logicalSize.height > 0)
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_CHROME"] == "1"))
    func installedArtwork() async throws {
        let types = try await SimctlManager.listDeviceTypes().filter {
            $0.productFamily == "iPhone" || $0.productFamily == "iPad"
        }
        try #require(!types.isEmpty)
        var native = 0, fallback = 0
        for type in types {
            let profile = await Task.detached {
                SimulatorDeviceChrome.resolve(udid: nil, deviceTypeIdentifier: type.identifier,
                                              bundlePathHint: type.bundlePath)
            }.value
            #expect(profile.isTablet == (type.productFamily == "iPad"), "\(type.name)")
            for panel in profile.displays.isEmpty ? [profile.display(matching: .zero)] : profile.displays {
                let image = panel.shell.flatMap { SimulatorShellImages.image($0) }
                if image != nil {
                    native += 1
                } else {
                    fallback += 1
                    print("Corta compact chrome", type.name, panel.screenID)
                }
                let style = SimulatorDeviceStage.resolvedStyle(.device, display: panel, android: false)
                #expect(style == (image == nil ? .compact : .device))
                for turned in [false, true] {
                    let layout = SimulatorDeviceStageLayout(
                        panelAspectSize: panel.pixelSize, availableSize: CGSize(width: 320, height: 640),
                        isTurned: turned, isAndroid: false, isTablet: profile.isTablet,
                        display: panel, style: style, backingScale: 2)
                    #expect(layout.screenSize.width > 0 && layout.screenSize.height > 0)
                    #expect((turned ? layout.screenSize.height : layout.screenSize.width) <= 320)
                    #expect((turned ? layout.screenSize.width : layout.screenSize.height) <= 640)
                }
            }
        }
        print("Corta chrome models", types.count, "native panels", native, "fallback", fallback)
        #expect(native > 0)
    }

    @MainActor @Test func panFollowsThePointerInDocumentCoordinates() {
        let origin = CGPoint(x: 100, y: 80)
        for scale: CGFloat in [1.25, 1.5, 2] {
            for flipped in [false, true] {
                let target = CGPoint(x: 12 + 10 * scale, y: 20 - 15 * scale)
                let output = SimulatorViewport.panOrigin(from: origin, pointer: CGPoint(x: 12, y: 20),
                                                         to: target, scale: scale, flipped: flipped)
                #expect(output == CGPoint(x: 90, y: flipped ? 65 : 95))
            }
        }
    }

    @Test func touchMappingRoundTripsAcrossPanelTransforms() {
        let points: [CGPoint] = [.init(x: 0, y: 0), .init(x: 1, y: 0), .init(x: 0, y: 1),
                                 .init(x: 1, y: 1), .init(x: 0.5, y: 0.5), .init(x: 0.23, y: 0.77)]
        let angles: [SimctlManager.PhysicalOrientation] = [
            .portrait, .landscapeRight, .portraitUpsideDown, .landscapeLeft,
        ]
        func rotate(_ point: CGPoint, turns: Int) -> CGPoint {
            (0..<turns).reduce(point) { value, _ in CGPoint(x: 1 - value.y, y: value.x) }
        }
        for native in angles.indices {
            for display in angles.indices {
                var panel = SimulatorIntegratedPanel(id: 3, type: 0, orientation: angles[display].rawValue, lit: true)
                panel.nativeOrientation = angles[native]
                for point in points {
                    let surface = rotate(point, turns: native)
                    let image = rotate(surface, turns: display)
                    for restored in [panel.digitizerPoint(image), panel.digitizerPoint(surface, surfaceLocal: true)] {
                        #expect(abs(restored.x - point.x) < 1e-8 && abs(restored.y - point.y) < 1e-8)
                    }
                }
            }
        }
    }
}
