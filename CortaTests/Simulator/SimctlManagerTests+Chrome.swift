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

    @Test("SimulatorDeviceChrome loads installed DeviceKit metadata for iPhone 18 Pro")
    func loadsInstalledChromeMetadataForIPhone18Pro() throws {
        let deviceType = "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/iPhone 18 Pro.simdevicetype"
        let chrome = "/Library/Developer/DeviceKit/Chrome/phone11.devicechrome"
        try #require(FileManager.default.fileExists(atPath: deviceType))
        try #require(FileManager.default.fileExists(atPath: chrome))

        let resources = URL(fileURLWithPath: deviceType).appendingPathComponent("Contents/Resources")
        let capabilities = try Data(contentsOf: resources.appendingPathComponent("capabilities.plist"))
        let profile = try Data(contentsOf: resources.appendingPathComponent("profile.plist"))
        let parsed = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: capabilities,
            profilePlistData: profile,
            chromeBundleURL: URL(fileURLWithPath: chrome),
            deviceResourcesURL: resources))

        #expect(parsed.logicalScreenSize == CGSize(width: 402, height: 874))
        #expect(parsed.displays.count == 1)
        let primary = parsed.display(matching: CGSize(width: 1206, height: 2622))
        #expect(primary.cornerRadii == .uniform(62))
        #expect(primary.buttons.contains { $0.id == "action" && $0.usagePage == 11 && $0.usage == 45 })
        #expect(primary.buttons.contains { $0.id == "volume-up" && $0.edge == .left })
        #expect(primary.buttons.contains { $0.id == "power" && $0.edge == .right })
        #expect(!primary.buttons.contains { $0.id.lowercased().contains("camera") })
    }

    @Test("SimulatorDeviceChrome parses multi-display iPhone Duo and matches active screen")
    func parsesIPhoneDuoMultiDisplay() throws {
        let deviceType = "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/iPhone Duo.simdevicetype"
        try #require(FileManager.default.fileExists(atPath: deviceType))

        let resources = URL(fileURLWithPath: deviceType).appendingPathComponent("Contents/Resources")
        let capabilities = try Data(contentsOf: resources.appendingPathComponent("capabilities.plist"))
        let profile = try Data(contentsOf: resources.appendingPathComponent("profile.plist"))
        let parsed = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: capabilities,
            profilePlistData: profile,
            chromeBundleURL: nil,
            deviceResourcesURL: resources))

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
