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

import CoreGraphics
import CortaIPC
import Foundation

/// A verified active built-in display, not an estimate from screen geometry.
/// Only the framebuffer/touch mapping uses the panel's current rotation.
nonisolated struct SimulatorIntegratedPanel: Sendable, Equatable {
    typealias Orientation = SimctlManager.PhysicalOrientation
    let id: UInt32
    let type: UInt64
    let orientation: UInt32
    let lit: Bool
    var nativeSize: CGSize?
    var rotationLocked = false
    var deviceOrientation: Orientation?
    var nativeOrientation: Orientation?
    var integratedIDs: [UInt32] = []
    var primaryID: UInt32?
    var uniqueID: UUID?

    var hingeAction: SimulatorHingeAction? {
        guard integratedIDs.count == 2, let primaryID else { return nil }
        return id == primaryID ? .unfold : .fold
    }

    /// CoreDevice v6 reports the pose in the active digitizer's axes.
    /// With the Duo's long edge vertical the cover reports portrait, but
    /// the open panel reports landscapeRight. The picker and XCTest use
    /// the hinge's axes on both panels. Never infer this from app rotation.
    var chassisOrientation: Orientation? {
        hingeAction == .fold ? deviceOrientation?.rotated(.left) : deviceOrientation
    }

    /// A live single-screen IOSurface is fixed to the chassis. SpringBoard
    /// and portrait-only apps can keep reporting rot0 for all four poses.
    /// Screenshots have already been turned into display coordinates.
    func previewOrientation(nativeDuo: Bool, liveSingleScreen: Bool = false) -> Orientation? {
        if nativeDuo { return chassisOrientation }
        if liveSingleScreen, integratedIDs.count == 1, let chassisOrientation { return chassisOrientation }
        return Orientation(rawValue: orientation)
    }

    var visibleSize: CGSize? {
        guard let nativeSize, let rotation = Orientation(rawValue: orientation) else { return nil }
        return rotation.isLandscape ? CGSize(width: nativeSize.height, height: nativeSize.width) : nativeSize
    }

    // The live overlay is inside rotationEffect, so SwiftUI already
    // converted its points back to surface axes. Screenshots are upright.
    func digitizerPoint(_ visible: CGPoint, surfaceLocal: Bool = false) -> CGPoint {
        var point = CGPoint(x: min(1, max(0, visible.x)), y: min(1, max(0, visible.y)))
        if !surfaceLocal { point = Self.inverse(point, rotation: Orientation(rawValue: orientation)) }
        return Self.inverse(point, rotation: nativeOrientation)
    }

    private static func inverse(_ point: CGPoint, rotation: Orientation?) -> CGPoint {
        switch rotation {
        case .portrait, nil: point
        case .landscapeRight: CGPoint(x: point.y, y: 1 - point.x)
        case .portraitUpsideDown: CGPoint(x: 1 - point.x, y: 1 - point.y)
        case .landscapeLeft: CGPoint(x: 1 - point.y, y: point.x)
        }
    }

    var touchTarget: UInt32 { type == 1 || type == 2 ? 1 : id | 0x4000_0000 }
    var digitizerTarget: UInt64 { type == 0 && id > 1 ? UInt64(id) : 0 }
    var displayArguments: [String] { ["--display=\(id)"] }

    static func current(udid: String, timeout: Double = 4) async -> Self? {
        let arguments = ["devicectl", "device", "info", "displays", "--device", udid, "--json-output", "-", "--quiet"]
        guard let output = try? await SimulatorProbes.shared.request(udid.simulatorKey, run: {
            try await SimctlManager.runXcrun(arguments, timeoutSeconds: timeout)
        }),
            !Task.isCancelled, output.status == 0, DeviceControlJSON.valid(output.stdout) else { return nil }
        return activeDisplay(in: output.stdout)
    }

    static func confirmed(udid: String) async throws -> Self {
        try await confirm { await current(udid: udid) }
    }

    static func confirm(probe: () async -> Self?) async throws -> Self {
        for attempt in 0..<2 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(100)) }
            try Task.checkCancellation()
            let panel = await probe()
            try Task.checkCancellation()
            if let panel { return panel }
        }
        throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Could not confirm the active display.")
    }

    static func activeDisplay(in data: Data) -> Self? {
        guard let result = try? JSONDecoder().decode(Response.self, from: data).result else { return nil }
        let integrated = result.displays.filter { $0.type.integrated != nil }
        let ids = integrated.compactMap(\.displayId)
        guard let display = selectedDisplay(in: integrated), let id = display.displayId, id > 0,
            ids.count == integrated.count, Set(ids).count == ids.count,
            let angle = Self.rotation(display.currentOrientation) else { return nil }
        let primary = integrated.filter { $0.primary == true }
        guard primary.count <= 1 else { return nil }
        var panel = Self(id: id, type: 0, orientation: angle.rawValue, lit: true)
        panel.integratedIDs = ids
        panel.primaryID = primary.count == 1 ? primary.first?.displayId : nil
        panel.rotationLocked = result.orientation?.currentDeviceOrientationLocked == true
        panel.nativeOrientation = rotation(display.nativeOrientation)
        panel.deviceOrientation = result.orientation?.pose
        panel.uniqueID = display.uniqueId.flatMap(UUID.init(uuidString:))
        if let size = display.nativeSize, size.count == 2, size.allSatisfy({ (1...16_384).contains($0) }) {
            panel.nativeSize = CGSize(width: size[0], height: size[1])
        }
        return panel
    }

    private static func selectedDisplay(in integrated: [Display]) -> Display? {
        // devicectl v6 can omit "active" on the only built-in display (iPhone Air).
        // An explicit false still wins. A Duo's primary display can be inactive.
        if integrated.count == 1, let only = integrated.first, only.primary == true, only.active == nil {
            return only
        }
        guard integrated.allSatisfy({ $0.active != nil }) else { return nil }
        let active = integrated.filter { $0.active == true }
        return active.count == 1 ? active.first : nil
    }

    private static func rotation(_ value: String?) -> Orientation? {
        switch value {
        case "rot0": .portrait
        case "rot90": .landscapeRight
        case "rot180": .portraitUpsideDown
        case "rot270": .landscapeLeft
        default: nil
        }
    }

    private struct Response: Decodable {
        let result: Inventory
    }

    private struct Inventory: Decodable {
        let displays: [Display]
        let orientation: Pose?
    }

    private struct Pose: Decodable {
        let currentDeviceNonFlatOrientation: String?
        let currentDeviceOrientation: String?
        let currentDeviceOrientationLocked: Bool?

        var pose: Orientation? {
            Orientation.named(currentDeviceNonFlatOrientation) ?? Orientation.named(currentDeviceOrientation)
        }
    }

    private struct Display: Decodable {
        let type: DisplayType
        let displayId: UInt32?
        let active: Bool?
        let primary: Bool?
        let uniqueId: String?
        let currentOrientation: String?
        let nativeOrientation: String?
        let nativeSize: [Int]?
    }

    private struct DisplayType: Decodable {
        let integrated: Integrated?
    }

    private struct Integrated: Decodable {}
}

nonisolated enum DeviceControlJSON {
    static func valid(_ data: Data) -> Bool {
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return false }
        guard header.info.outcome == "success", header.info.jsonVersion > 0 else { return false }
        // Forward compatibility is limited to payloads with a fully understood display schema.
        return header.info.jsonVersion <= 6 || SimulatorIntegratedPanel.activeDisplay(in: data) != nil
    }

    private struct Header: Decodable {
        let info: Info
    }

    private struct Info: Decodable {
        let outcome: String
        let jsonVersion: Int
    }
}

/// A preview series can reuse a single integrated display ID for this device.
/// Commands, recordings and multi-panel captures always confirm a fresh selection.
actor SimulatorPreviewDisplay {
    static let shared = SimulatorPreviewDisplay()
    private struct Entry {
        let id: String
        let displayID: UInt32
        let expires: ContinuousClock.Instant
    }

    private var entries: [String: Entry] = [:]
    private var revisions: [String: Int] = [:]

    func invalidate(_ id: String) async {
        let key = id.simulatorKey
        revisions[key, default: 0] &+= 1
        entries[key] = nil
        await SimulatorProbes.shared.invalidate(key)
    }

    func resolve(_ id: String) async throws -> (displayID: UInt32, update: SimulatorIntegratedPanel?) {
        let key = id.simulatorKey
        if let last = entries[key], ContinuousClock.now < last.expires { return (last.displayID, nil) }
        let token = revisions[key]
        let panel = try await SimulatorIntegratedPanel.confirmed(udid: id)
        guard revisions[key] == token else { throw CancellationError() }
        if panel.integratedIDs.count == 1 {
            entries = entries.filter { $0.value.expires > .now }
            entries[key] = Entry(id: key, displayID: panel.id, expires: .now + .seconds(30))
        }
        return (panel.id, panel)
    }
}
