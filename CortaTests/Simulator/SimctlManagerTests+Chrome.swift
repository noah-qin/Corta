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
    @Test("SimulatorDeviceChrome parses phone and tablet chrome metadata without hardcoded models")
    func parsesUniversalChromeProfiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-chrome-\(UUID().uuidString)", isDirectory: true)
        let resources = tempDir.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try writeTabletChrome(to: resources)

        let tabletProfilePlist = try PropertyListSerialization.data(
            fromPropertyList: ["supportedProductFamilyIDs": [2, 1]],
            format: .xml,
            options: 0)
        let tabletCapsPlist = try PropertyListSerialization.data(
            fromPropertyList: [
                "capabilities": [
                    "displays": [[
                        "screenID": "primary",
                        "width": 1640,
                        "height": 2360,
                        "scale": 2.0,
                        "cornerRadiusUL": 18.0,
                    ]],
                ],
            ],
            format: .xml,
            options: 0)

        let tablet = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: tabletCapsPlist,
            profilePlistData: tabletProfilePlist,
            chromeBundleURL: tempDir))
        #expect(tablet.isTablet == true)
        #expect(tablet.logicalScreenSize == CGSize(width: 820, height: 1180))
        #expect(tablet.screenCornerRadiusPoints == 18)
        #expect(tablet.buttons.count == 2)
        #expect(tablet.buttons[0].edge == .right)
        #expect(tablet.buttons[0].lengthPoints == 52)
        #expect(tablet.buttons[1].edge == .top)
        #expect(tablet.buttons[1].alignment == .trailing)
        #expect(tablet.buttons[1].lengthPoints == 63)

        let phoneProfilePlist = try PropertyListSerialization.data(
            fromPropertyList: ["supportedProductFamilyIDs": [1]],
            format: .xml,
            options: 0)
        let phoneFallback = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: nil,
            profilePlistData: phoneProfilePlist,
            chromeBundleURL: nil))
        #expect(phoneFallback.isTablet == false)
        #expect(phoneFallback.buttons.contains { $0.id == "volume-up" && $0.edge == .left })
        #expect(phoneFallback.buttons.contains { $0.id == "power" && $0.edge == .right })
    }

    private func writeTabletChrome(to resources: URL) throws {
        let tabletChromeJSON = Data("""
            {
              "images": {
                "sizing": { "leftWidth": 59, "rightWidth": 59, "topHeight": 59, "bottomHeight": 59 },
                "devicePadding": { "top": 10, "left": 0, "bottom": 0, "right": 10 }
              },
              "inputs": [
                {
                  "name": "volume-up",
                  "accessibilityTitle": "Volume Up",
                  "usagePage": 12,
                  "usage": 233,
                  "image": "VolBTN",
                  "onTop": false,
                  "anchor": "right",
                  "align": "leading",
                  "offsets": { "normal": { "x": -8, "y": 120 } }
                },
                {
                  "name": "power",
                  "accessibilityTitle": "Sleep/Wake",
                  "usagePage": 12,
                  "usage": 48,
                  "image": "PowerBTN",
                  "onTop": false,
                  "anchor": "top",
                  "align": "trailing",
                  "offsets": { "normal": { "x": -84, "y": 8 } }
                },
                {
                  "name": "home",
                  "accessibilityTitle": "Home",
                  "usagePage": 12,
                  "usage": 64,
                  "onTop": true,
                  "anchor": "bottom",
                  "align": "center",
                  "offsets": { "normal": { "x": 0, "y": -60 } }
                }
              ]
            }
            """.utf8)
        try tabletChromeJSON.write(to: resources.appendingPathComponent("chrome.json"))
        try Data("%PDF-1.4\n/MediaBox [0 0 14 52]\n".utf8)
            .write(to: resources.appendingPathComponent("VolBTN.pdf"))
        try Data("%PDF-1.4\n/MediaBox [0 0 63 14]\n".utf8)
            .write(to: resources.appendingPathComponent("PowerBTN.pdf"))
    }

    // Both layouts run on every Xcode version. If the real profiles are installed
    // we also check the same geometry and HID mappings against DeviceKit.
    @Test("Phone metadata maps the action button and filters camera controls")
    func parsesPhoneButtons() throws {
        let parsed = try fixtureProfile(displays: [
            ["displayType": "integrated", "scale": 3, "width": 1206, "height": 2622,
             "cornerRadiusUL": 62, "chromeIdentifier": "phone"],
        ])
        checkPhone(parsed)
    }

    @Test("SimulatorDeviceChrome loads installed DeviceKit metadata for iPhone 18 Pro",
          .enabled(if: installedProfile("iPhone 18 Pro") && FileManager.default.fileExists(
              atPath: "/Library/Developer/DeviceKit/Chrome/phone11.devicechrome")))
    func loadsInstalledChromeMetadataForIPhone18Pro() throws {
        let bundle = URL(fileURLWithPath: "/Library/Developer/DeviceKit/Chrome/phone11.devicechrome")
        checkPhone(try readInstalledProfile("iPhone 18 Pro", chrome: bundle))
    }

    private func checkPhone(_ parsed: SimulatorDeviceChromeProfile) {
        #expect(parsed.logicalScreenSize == CGSize(width: 402, height: 874))
        #expect(parsed.displays.count == 1)
        let primary = parsed.display(matching: CGSize(width: 1206, height: 2622))
        #expect(primary.cornerRadii == .uniform(62))
        #expect(primary.buttons.contains { $0.id == "action" && $0.usagePage == 11 && $0.usage == 45 })
        #expect(primary.buttons.contains { $0.id == "volume-up" && $0.edge == .left })
        #expect(primary.buttons.contains { $0.id == "power" && $0.edge == .right })
        #expect(!primary.buttons.contains { $0.id.lowercased().contains("camera") })
    }

    @Test("The selected screen ID maps the active touch digitizer and simctl display precisely")
    func activePanel() throws {
        let outer = SimulatorIntegratedPanel(id: 1, type: 0, orientation: 1, lit: false)
        let inner = SimulatorIntegratedPanel(id: 3, type: 0, orientation: 1, lit: true)
        let external = SimulatorIntegratedPanel(id: 2, type: 1, orientation: 1, lit: true)
        let selected = inner
        #expect(selected.displayArguments == ["--display=3"])
        #expect(selected.touchTarget == 0x4000_0003)
        #expect(selected.digitizerTarget == 3)
        #expect(outer.digitizerTarget == 0)
        #expect(external.digitizerTarget == 0)
        #expect(outer.touchTarget == 0x4000_0001)
        #expect(external.touchTarget == 1)
    }

    @Test("SimulatorDeviceChrome parses multi-display iPhone Duo and matches active screen")
    func parsesIPhoneDuoMultiDisplay() throws {
        let parsed = try fixtureProfile(displays: [
            ["displayType": "integrated", "scale": 3, "width": 1398, "height": 2034,
             "cornerRadiusUL": 8, "cornerRadiusLL": 8, "cornerRadiusUR": 59, "cornerRadiusLR": 59,
             "chromeIdentifier": "outer"],
            ["displayType": "integrated", "scale": 3, "width": 2007, "height": 2853,
             "cornerRadiusUL": 55, "chromeIdentifier": "inner"],
        ])
        checkDuo(parsed)
    }

    @Test("CoreDevice active display overrides a stale cover backlight and excludes external screens")
    func activeDuoDisplay() {
        let json = """
        {"result":{"displays":[
            {"displayId":1,"type":{"integrated":{}},"active":false,"backlightState":"activeOn","currentOrientation":"rot0"},
            {"displayId":2,"type":{"external":{}},"active":true,"currentOrientation":"rot0"},
            {"displayId":3,"type":{"integrated":{}},"active":true,"currentOrientation":"rot90"}
        ]}}
        """
        let inner = SimulatorIntegratedPanel(id: 3, type: 0, orientation: 3, lit: true, integratedIDs: [1, 3])
        #expect(SimulatorIntegratedPanel.activeDisplay(in: Data(json.utf8)) == inner)
        let both = json.replacingOccurrences(of: "false", with: "true")
        #expect(SimulatorIntegratedPanel.activeDisplay(in: Data(both.utf8)) == nil)
        let unknown = json.replacingOccurrences(of: #""active":false,"#, with: "")
        #expect(SimulatorIntegratedPanel.activeDisplay(in: Data(unknown.utf8)) == nil)
        #expect(SimulatorIntegratedPanel.activeDisplay(in: Data()) == nil)
    }

    @MainActor
    @Test("A renamed Duo shows the action for the opposite panel, including rotated and snapshot previews")
    func hingeActionFollowsActivePanel() throws {
        let model = SimulatorSidebarModel()
        model.device = CortaIPCDevice(udid: "A", name: "Test", runtime: "iOS 27.1", state: "Booted")
        model.hasLiveStream = true
        model.liveSurfaceSize = CGSize(width: 1398, height: 2034)
        #expect(model.hingeAction == nil)
        model.chromeProfile = try duoHingeProfile()
        #expect(model.hingeAction == nil)
        let closed = SimulatorIntegratedPanel(
            id: 1, type: 0, orientation: 1, lit: true, integratedIDs: [3, 1], primaryID: 1)
        let opened = SimulatorIntegratedPanel(
            id: 3, type: 0, orientation: 3, lit: true, integratedIDs: [3, 1], primaryID: 1)
        model.activeIOSPanel = closed
        #expect(model.hingeAction == .unfold)
        #expect(model.hingeAction?.rawValue == 180)
        #expect(model.frameStyle == .device)
        model.frameStyle = .screen
        #expect(model.frameStyle == .screen)
        model.isChangingHinge = true
        #expect(model.waitingForDisplay)
        model.liveSurfaceSize = CGSize(width: 2853, height: 2007)
        model.activeIOSPanel = opened
        #expect(model.hingeAction == .fold)
        #expect(!model.waitingForDisplay)
        #expect(model.isChangingHinge)
        model.isChangingHinge = false
        #expect(!model.waitingForDisplay)
        model.isChangingHinge = true
        #expect(model.waitingForDisplay)
        model.liveSurfaceSize = CGSize(width: 1398, height: 2034)
        model.activeIOSPanel = closed
        #expect(model.hingeAction == .unfold)
        #expect(!model.waitingForDisplay)
        model.isChangingHinge = false
        model.liveSurfaceSize = CGSize(width: 2853, height: 2007)
        model.activeIOSPanel = opened
        #expect(model.hingeAction?.rawValue == 0)
        model.hasLiveStream = false
        #expect(model.hingeAction == nil)
        model.activeIOSPanel = closed
        model.previewImage = NSImage(size: CGSize(width: 466, height: 678))
        #expect(model.hingeAction == .unfold)
        model.previewImage = NSImage(size: CGSize(width: 669, height: 951))
        #expect(model.hingeAction == .unfold)
        model.activeIOSPanel = opened
        #expect(model.hingeAction == .fold)
        model.device?.state = "Shutdown"
        #expect(model.hingeAction == nil)
        model.device = CortaIPCDevice(udid: "B", name: "iPhone Duo", runtime: "iOS 27.2", state: "Booted")
        #expect(model.hingeAction == nil)
    }

    private func duoHingeProfile() throws -> SimulatorDeviceChromeProfile {
        try fixtureProfile(displays: [
            ["displayType": "integrated", "screenID": 1, "scale": 3, "width": 1398, "height": 2034,
             "chromeIdentifier": "outer"],
            ["displayType": "tvOut", "screenID": 2, "width": 720, "height": 480],
            ["displayType": "integrated", "screenID": 3, "scale": 3, "width": 2007, "height": 2853,
             "chromeIdentifier": "inner"],
        ])
    }

    @Test("Duo keeps physical orientation independent of its active display")
    func duoPose() throws {
        let json = """
        {"result":{"orientation":{"currentDeviceOrientation":"portrait","currentDeviceOrientationLocked":true},
        "displays":[
            {"displayId":3,"type":{"integrated":{}},"active":true,"currentOrientation":"rot90","primary":false},
            {"displayId":1,"type":{"integrated":{}},"active":false,"currentOrientation":"rot0","primary":true}
        ]}}
        """
        let panel = try #require(SimulatorIntegratedPanel.activeDisplay(in: Data(json.utf8)))
        #expect(panel.orientation == SimctlManager.PhysicalOrientation.landscapeRight.rawValue)
        #expect(panel.deviceOrientation == .portrait)
        #expect(panel.hingeAction == .fold)
        #expect(panel.rotationLocked)
        let duplicate = json.replacingOccurrences(of: #"displayId":1"#, with: #"displayId":3"#)
        #expect(SimulatorIntegratedPanel.activeDisplay(in: Data(duplicate.utf8)) == nil)
    }

    @Test("DeviceKit iPhone Duo metadata matches both active screens", .enabled(if: installedProfile("iPhone Duo")))
    func loadsInstalledDuo() throws {
        checkDuo(try readInstalledProfile("iPhone Duo", chrome: nil))
    }

    private func checkDuo(_ parsed: SimulatorDeviceChromeProfile) {
        #expect(parsed.displays.count == 2)

        let outer = parsed.display(matching: CGSize(width: 1398, height: 2034))
        #expect(outer.logicalSize == CGSize(width: 466, height: 678))
        #expect(outer.cornerRadii.topLeading == 8)
        #expect(outer.cornerRadii.bottomLeading == 8)
        #expect(outer.cornerRadii.topTrailing == 59)
        #expect(outer.cornerRadii.bottomTrailing == 59)
        #expect(outer.buttons.contains { $0.id == "volume-up" && $0.edge == .top })
        #expect(outer.buttons.contains { $0.id == "power" && $0.edge == .right })

        let inner = parsed.display(matching: CGSize(width: 2007, height: 2853))
        #expect(inner.logicalSize == CGSize(width: 669, height: 951))
        #expect(inner.cornerRadii == .uniform(55))
        #expect(inner.buttons.contains { $0.id == "volume-up" && $0.edge == .left })
        #expect(inner.buttons.contains { $0.id == "power" && $0.edge == .top })
    }

    private static func installedProfile(_ model: String) -> Bool {
        FileManager.default.fileExists(atPath: deviceResources(model).path)
    }

    private static func deviceResources(_ model: String) -> URL {
        URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes")
            .appendingPathComponent("\(model).simdevicetype/Contents/Resources")
    }

    private func readInstalledProfile(_ model: String, chrome: URL?) throws -> SimulatorDeviceChromeProfile {
        let resources = Self.deviceResources(model)
        let capabilities = try Data(contentsOf: resources.appendingPathComponent("capabilities.plist"))
        let profile = try Data(contentsOf: resources.appendingPathComponent("profile.plist"))
        return try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: capabilities, profilePlistData: profile, chromeBundleURL: chrome))
    }

    private func fixtureProfile(displays: [[String: Any]]) throws -> SimulatorDeviceChromeProfile {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let capabilities = try PropertyListSerialization.data(
            fromPropertyList: ["capabilities": ["displays": displays]], format: .xml, options: 0)
        for name in ["phone", "outer", "inner"] {
            let resources = root.appendingPathComponent("\(name)/Contents/Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            let volume = name == "outer" ? "top" : "left"
            let power = name == "inner" ? "top" : "right"
            let json = """
            {"inputs": [
                {"name":"action","anchor":"left","usagePage":11,"usage":45},
                {"name":"volume-up","anchor":"\(volume)","usagePage":12,"usage":233},
                {"name":"power","anchor":"\(power)","usagePage":12,"usage":48},
                {"name":"camera","anchor":"right","onTop":true,"usagePage":12,"usage":1}
            ]}
            """
            try Data(json.utf8).write(to: resources.appendingPathComponent("chrome.json"))
        }
        return try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: capabilities, profilePlistData: nil, chromeBundleURL: nil,
            locateBundle: { root.appendingPathComponent($0) }))
    }

    @Test("SimulatorDTUHIDClient detects all four edges and interior touches")
    func detectsDTUHIDEdges() {
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.5)) == 0)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.02)) == 1)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.02, y: 0.5)) == 2)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.98)) == 3)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 1.0)) == 3)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.98, y: 0.5)) == 4)
        // Corner tie-break picks the closest edge.
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.04, y: 0.99)) == 3)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.01, y: 0.95)) == 2)
        // Just beyond threshold is treated as interior.
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.92)) == 0)
    }
}
