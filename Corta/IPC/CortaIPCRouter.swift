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
import CortaIPC
import Foundation

/// Dispatches authenticated `CortaIPCRequest` actions to `SimctlManager` and
/// the owning `TerminalWindowController`'s simulator sidebar.
nonisolated enum CortaIPCRouter {
    static func handle(_ request: CortaIPCRequest) async -> CortaIPCResponse {
        guard let action = CortaIPCAction(rawValue: request.action) else {
            return .failure(code: "UNKNOWN_ACTION", message: "Unknown action '\(request.action)'.")
        }
        let params = request.params ?? CortaIPCParams()
        do {
            switch action {
            case .simList:
                let filter = params.platform?.lowercased()
                let includeIOS = (filter == nil || filter == "all" || filter == "ios")
                let includeAndroid = (filter == nil || filter == "all" || filter == "android")
                var devices: [CortaIPCDevice] = []
                if includeIOS {
                    let iosDevices = (try? await SimctlManager.listDevices()) ?? []
                    devices.append(contentsOf: iosDevices)
                }
                if includeAndroid {
                    let androidDevices = await AndroidEmulatorManager.listDevices()
                    devices.append(contentsOf: androidDevices)
                }
                return .success(
                    message: "Found \(devices.count) simulator(s).",
                    data: CortaIPCData(devices: devices))

            case .simRun:
                let inferredPlatform: String? = {
                    if let explicit = params.platform?.lowercased(), explicit == "ios" || explicit == "android" {
                        return explicit
                    }
                    if let udid = params.udid, AndroidEmulatorManager.isAndroidUDID(udid) {
                        return "android"
                    }
                    if let app = params.app?.lowercased() {
                        if app.hasSuffix(".apk") { return "android" }
                        if app.hasSuffix(".app") { return "ios" }
                    }
                    return nil
                }()

                let iosDevices = (inferredPlatform == "android") ? [] : ((try? await SimctlManager.listDevices()) ?? [])
                let androidDevices = (inferredPlatform == "ios") ? [] : (await AndroidEmulatorManager.listDevices())
                let allDevices = iosDevices + androidDevices
                var device = try SimctlManager.resolveDevice(
                    from: allDevices, device: params.device, udid: params.udid)
                let isAndroid = device.platform == "android"

                await MainActor.run {
                    guard let windowController = targetWindowController(paneID: request.paneId) else { return }
                    windowController.showSimulatorSidebar(
                        device: device, bundleId: params.bundleId, initialImage: nil, isBooting: true)
                }

                let wasAlreadyBooted = device.state == "Booted"
                if isAndroid {
                    _ = try await AndroidEmulatorManager.bootIfNeeded(udid: device.udid)
                } else {
                    try await SimctlManager.bootIfNeeded(udid: device.udid)
                }
                device.state = "Booted"
                if !wasAlreadyBooted {
                    await MainActor.run {
                        SimulatorLifecycleTracker.shared.markBootedByCorta(udid: device.udid)
                    }
                }

                var launchedBundleId: String?
                if let appPath = params.app, !appPath.isEmpty {
                    launchedBundleId = isAndroid
                        ? try await AndroidEmulatorManager.installAndLaunch(
                            udid: device.udid, apkPath: appPath, packageName: params.bundleId)
                        : try await SimctlManager.installAndLaunch(
                            udid: device.udid, appPath: appPath, bundleId: params.bundleId)
                }

                let initialImage = isAndroid
                    ? (try? await AndroidEmulatorManager.capturePreviewImage(udid: device.udid))
                    : (try? await SimctlManager.capturePreviewImage(udid: device.udid))

                await MainActor.run {
                    guard let windowController = targetWindowController(paneID: request.paneId) else { return }
                    windowController.showSimulatorSidebar(
                        device: device, bundleId: launchedBundleId, initialImage: initialImage, isBooting: false)
                }

                let message: String
                if let launchedBundleId {
                    message = "Launched \(launchedBundleId) on \(device.name) (\(device.runtime))."
                } else {
                    message = "Opened \(device.name) (\(device.runtime)) in Corta simulator sidebar."
                }
                return .success(
                    message: message,
                    data: CortaIPCData(
                        udid: device.udid,
                        deviceName: device.name,
                        runtime: device.runtime,
                        bundleId: launchedBundleId))

            case .simScreenshot:
                let targetUDID = try await resolveTargetUDID(requested: params.udid, paneID: request.paneId)
                let capture = AndroidEmulatorManager.isAndroidUDID(targetUDID)
                    ? try await AndroidEmulatorManager.captureScreenshot(udid: targetUDID, outputPath: params.out)
                    : try await SimctlManager.captureScreenshot(udid: targetUDID, outputPath: params.out)
                await MainActor.run {
                    guard let windowController = targetWindowController(paneID: request.paneId) else { return }
                    windowController.updateSimulatorPreview(from: capture.path)
                }
                return .success(
                    message: "Saved screenshot to \(capture.path)",
                    data: CortaIPCData(
                        udid: targetUDID,
                        screenshot: capture.path,
                        width: capture.width,
                        height: capture.height))

            case .simTap:
                guard let x = params.x, let y = params.y else {
                    throw CortaIPCError(code: "INVALID_PARAMS", message: "sim.tap requires 'x' and 'y'.")
                }
                let targetUDID = try await resolveTargetUDID(requested: params.udid, paneID: request.paneId)
                let screenSize = await screenSizeIfNeeded(coords: [x, y], udid: targetUDID)
                let point = SimulatorHIDBridge.normalize(x: x, y: y, screenSize: screenSize)
                if AndroidEmulatorManager.isAndroidUDID(targetUDID) {
                    try await AndroidEmulatorManager.tap(udid: targetUDID, normalizedPoint: point, screenSize: screenSize)
                } else {
                    try await SimulatorHIDBridge.shared.tap(udid: targetUDID, normalizedPoint: point)
                }
                await MainActor.run {
                    targetWindowController(paneID: request.paneId)?.container.simulatorSidebar?.refreshPreviewSoon()
                }
                return .success(
                    message: String(format: "Tapped (%.3f, %.3f) on %@", point.x, point.y, targetUDID),
                    data: CortaIPCData(udid: targetUDID))

            case .simSwipe:
                guard let fromX = params.fromX, let fromY = params.fromY,
                    let toX = params.toX, let toY = params.toY
                else {
                    throw CortaIPCError(
                        code: "INVALID_PARAMS",
                        message: "sim.swipe requires 'fromX', 'fromY', 'toX', and 'toY'.")
                }
                let targetUDID = try await resolveTargetUDID(requested: params.udid, paneID: request.paneId)
                let screenSize = await screenSizeIfNeeded(coords: [fromX, fromY, toX, toY], udid: targetUDID)
                let fromPoint = SimulatorHIDBridge.normalize(x: fromX, y: fromY, screenSize: screenSize)
                let toPoint = SimulatorHIDBridge.normalize(x: toX, y: toY, screenSize: screenSize)
                if AndroidEmulatorManager.isAndroidUDID(targetUDID) {
                    try await AndroidEmulatorManager.swipe(
                        udid: targetUDID,
                        from: fromPoint,
                        to: toPoint,
                        duration: params.duration ?? 0.28,
                        screenSize: screenSize)
                } else {
                    try await SimulatorHIDBridge.shared.swipe(
                        udid: targetUDID, from: fromPoint, to: toPoint, duration: params.duration ?? 0.28)
                }
                await MainActor.run {
                    targetWindowController(paneID: request.paneId)?.container.simulatorSidebar?.refreshPreviewSoon()
                }
                return .success(
                    message: String(
                        format: "Swiped (%.3f, %.3f) -> (%.3f, %.3f) on %@",
                        fromPoint.x, fromPoint.y, toPoint.x, toPoint.y, targetUDID),
                    data: CortaIPCData(udid: targetUDID))

            case .simClose:
                let shutdown = params.shutdown ?? false
                let closedUDID = await MainActor.run { () -> String? in
                    guard let windowController = targetWindowController(paneID: request.paneId) else { return nil }
                    let udid = windowController.currentSimulatorUDID()
                    windowController.closeSimulatorSidebar(shutdown: false)
                    return udid
                }
                if shutdown, let closedUDID {
                    await MainActor.run {
                        SimulatorLifecycleTracker.shared.markShutdown(udid: closedUDID)
                    }
                    if AndroidEmulatorManager.isAndroidUDID(closedUDID) {
                        try await AndroidEmulatorManager.shutdown(udid: closedUDID)
                    } else {
                        SimulatorHIDBridge.shared.invalidate(udid: closedUDID)
                        try await SimctlManager.shutdown(udid: closedUDID)
                    }
                }
                let message = shutdown && closedUDID != nil
                    ? "Closed simulator sidebar and shut down device \(closedUDID!)."
                    : "Closed simulator sidebar."
                return .success(message: message, data: CortaIPCData(udid: closedUDID))
            }
        } catch let error as CortaIPCError {
            return .failure(code: error.code, message: error.message)
        } catch {
            return .failure(code: "INTERNAL_ERROR", message: error.localizedDescription)
        }
    }

    private static func resolveTargetUDID(requested: String?, paneID: String?) async throws -> String {
        if let requested, !requested.isEmpty {
            return requested
        }
        if let activeUDID = await activeSidebarUDID(paneID: paneID) {
            return activeUDID
        }
        let iosDevices = (try? await SimctlManager.listDevices()) ?? []
        if let booted = iosDevices.first(where: { $0.state == "Booted" }) {
            return booted.udid
        }
        let androidDevices = await AndroidEmulatorManager.listDevices()
        if let booted = androidDevices.first(where: { $0.state == "Booted" }) {
            return booted.udid
        }
        throw CortaIPCError(
            code: "NO_BOOTED_DEVICE",
            message: "No booted iOS Simulator or Android Emulator found. Run 'corta sim run' first.")
    }

    private static func screenSizeIfNeeded(coords: [Double], udid: String) async -> CGSize? {
        guard coords.contains(where: { $0 > 1 }) else { return nil }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            return try? await AndroidEmulatorManager.capturePreviewImage(udid: udid)?.size
        }
        return try? await SimctlManager.capturePreviewImage(udid: udid)?.size
    }

    @MainActor
    private static func activeSidebarUDID(paneID: String?) -> String? {
        targetWindowController(paneID: paneID)?.currentSimulatorUDID()
    }

    @MainActor
    private static func targetWindowController(paneID: String?) -> TerminalWindowController? {
        guard let delegate = NSApp.delegate as? AppDelegate else { return nil }
        let controllers = delegate.terminalWindowControllers
        if let paneID, !paneID.isEmpty,
            let matched = controllers.first(where: { controller in
                controller.tabs.contains { tab in
                    tab.split.panes.contains { $0.ipcPaneID.uuidString == paneID }
                }
            })
        {
            return matched
        }
        if let keyController = NSApp.keyWindow?.windowController as? TerminalWindowController {
            return keyController
        }
        return controllers.first
    }
}
