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
@MainActor
enum CortaIPCRouter {
    private static var busy: Set<String> = []
    private static var inFlight: [String: Int] = [:]

    static func allows(_ action: CortaIPCAction, _ params: CortaIPCParams, configuration: Configuration) -> Bool {
        switch action {
        case .simList, .simCapabilities, .simStatus: true
        case .simWait, .simInspect, .simFind, .simAssert, .simScreenshot, .simRecord: configuration.simulatorCLICapture
        case .simRun: configuration.simulatorCLIInput && (params.app == nil || configuration.simulatorCLIInstall)
        case .simClose: params.shutdown == true ? configuration.simulatorCLIShutdown : configuration.simulatorCLIInput
        case .simLaunch, .simTap, .simSwipe, .simPinch, .simText, .simHome,
            .simKey, .simRotate, .simFold, .simUnfold, .simHinge, .simBack: configuration.simulatorCLIInput
        }
    }

    static func handle(_ request: CortaIPCRequest) async -> CortaIPCResponse {
        guard let action = CortaIPCAction(rawValue: request.action) else {
            return .failure(code: "UNKNOWN_ACTION", message: "Unknown simulator action.")
        }
        let params = request.params ?? CortaIPCParams()
        do {
            try Task.checkCancellation()
            guard let pane = request.paneId, let window = targetWindowController(paneID: pane) else {
                throw CortaIPCError(code: "PANE_NOT_FOUND", message: "The originating terminal pane is closed.")
            }
            let permissions = ConfigurationStore.shared.configuration
            guard permissions.simulatorCLI, allows(action, params, configuration: permissions) else {
                throw CortaIPCError(code: "PERMISSION_DENIED",
                    message: "This action is disabled in Simulator settings.")
            }
            return try await dispatch(action, params, window: window, pane: pane, permissions: permissions)
        } catch let error as CortaIPCError {
            return .failure(code: error.code, message: error.message)
        } catch is CancellationError {
            return .failure(code: "CANCELLED", message: "Operation cancelled.")
        } catch {
            return .failure(code: "INTERNAL_ERROR", message: error.localizedDescription)
        }
    }

    private static func dispatch(
        _ action: CortaIPCAction, _ params: CortaIPCParams, window: TerminalWindowController,
        pane: String, permissions: Configuration
    ) async throws -> CortaIPCResponse {
        let active = window.currentSimulatorUDID()
        let model = window.container.simulatorSidebar?.model
        func verifySelection() throws {
            if let expected = params.expectedUDID,
                window.currentSimulatorUDID()?.simulatorKey != expected.simulatorKey {
                throw changed
            }
            if let expected = params.selectionEpoch {
                guard let current = window.container.simulatorSidebar?.model, current === model,
                    current.selectionEpoch == expected else { throw changed }
            }
        }
        try verifySelection()
        if action == .simClose, params.shutdown != true {
            if let target = params.udid, target.simulatorKey != active?.simulatorKey { throw changed }
            window.closeSimulatorSidebar(shutdown: false)
            SimulatorRecordings.shared.stopAll(pane: pane)
            return .success(message: "Closed simulator sidebar.", data: CortaIPCData(udid: active))
        }
        if let platform = params.platform, !["ios", "android", "all"].contains(platform) { throw invalid }
        if params.device != nil && params.udid != nil { throw invalid }
        let requested = params.udid ?? (params.device == nil && params.platform == nil ? active : nil)
        if action == .simRun { window.simulatorRequestID = UUID() }
        let epoch = window.simulatorRequestID
        func verifyPane() throws {
            try Task.checkCancellation()
            try verifySelection()
            guard targetWindowController(paneID: pane) === window,
                window.simulatorRequestID == epoch else { throw changed }
        }
        let platform = try resolvePlatform(action, params: params, requested: requested)
        let inventory: [CortaIPCDevice]
        if action == .simStatus, let model, let active,
            model.availableDevices.contains(where: { $0.udid.simulatorKey == active.simulatorKey }) {
            // This window already tracks device-set changes. Status still
            // confirms the actual display before exposing dimensions.
            inventory = model.availableDevices
        } else {
            inventory = try await list(action == .simStatus ? nil : platform)
        }
        try verifyPane()
        let devices = inventory.map { item in
            var device = item
            device.attachedToCurrentWindow = item.udid.simulatorKey == active?.simulatorKey
            if device.attachedToCurrentWindow == true { device.selectionEpoch = model?.selectionEpoch }
            return device
        }
        func contextualized(_ data: CortaIPCData) -> CortaIPCData {
            var result = data
            result.scope = "window_sidebar"
            result.windowId = window.simulatorContextID.uuidString
            result.paneId = pane
            result.sidebarVisible = window.container.isSimulatorSidebarVisible
            result.selectedDevice = devices.first { $0.attachedToCurrentWindow == true }
            result.bootedCount = devices.filter { $0.state == "Booted" }.count
            return result
        }
        if action == .simList {
            return .success(message: "Found \(devices.count) simulator(s).",
                            data: contextualized(CortaIPCData(devices: devices)))
        }
        if action == .simStatus, requested == nil, params.device == nil {
            return .success(message: "No device selected in this sidebar.", data: contextualized(CortaIPCData()))
        }
        let device = try select(devices, udid: requested, name: params.device, boot: action == .simRun)
        if let active, action != .simRun, active.simulatorKey != device.udid.simulatorKey { throw changed }
        let exclusive = try reserve(device.udid, for: action)
        defer { release(device.udid, exclusive: exclusive) }
        if action == .simClose {
            try await shutDown(device, active: active, window: window)
            try verifyPane()
            window.closeSimulatorSidebar(shutdown: false)
            return .success(message: "Device shut down.", data: CortaIPCData(udid: device.udid))
        }
        if action == .simRun {
            return try await open(device, params: params, window: window, verifyPane: verifyPane)
        }
        var response = try await execute(action, params,
            device: device, pane: pane, sidebar: window.container.simulatorSidebar)
        try verifyPane()
        if action == .simStatus, let data = response.data { response.data = contextualized(data) }
        filterCapabilities(&response, permissions: permissions, udid: device.udid)
        return response
    }

    private static func reserve(_ id: String, for action: CortaIPCAction) throws -> Bool {
        guard inFlight[id, default: 0] < 3 else {
            throw CortaIPCError(code: "DEVICE_BUSY", message: "Too many concurrent requests for this device.")
        }
        let exclusive = ![.simStatus, .simCapabilities, .simWait].contains(action)
        guard !exclusive || busy.insert(id).inserted else {
            throw CortaIPCError(code: "DEVICE_BUSY", message: "Another operation is in progress on this device.")
        }
        inFlight[id, default: 0] += 1
        return exclusive
    }

    private static func release(_ id: String, exclusive: Bool) {
        inFlight[id, default: 1] -= 1
        if inFlight[id] == 0 { inFlight[id] = nil }
        if exclusive { busy.remove(id) }
    }

    private static func shutDown(
        _ device: CortaIPCDevice, active: String?, window: TerminalWindowController
    ) async throws {
        let id = device.udid
        let android = device.platform == "android"
        guard active == id, SimulatorLifecycleTracker.shared.isOwnedByCorta(udid: id),
            (NSApp.delegate as? AppDelegate)?.terminalWindowControllers.contains(where: {
                $0 !== window && $0.currentSimulatorUDID() == id
            }) == false
        else { throw CortaIPCError(code: "NOT_OWNED",
            message: "Only an unshared Corta-owned device can be shut down.") }
        if SimulatorRecordings.shared.isBusy(id) {
            throw CortaIPCError(code: "RECORD_BUSY", message: "Finish the recording before shutdown.")
        }
        if android {
            try await AndroidEmulatorManager.shutdown(udid: id)
        } else {
            SimulatorHIDBridge.shared.invalidate(udid: id)
            try await SimctlManager.shutdown(udid: id)
        }
        SimulatorLifecycleTracker.shared.markShutdown(udid: id)
    }

    private static func open(
        _ target: CortaIPCDevice, params: CortaIPCParams, window: TerminalWindowController,
        verifyPane: () throws -> Void
    ) async throws -> CortaIPCResponse {
        var device = target
        let id = device.udid
        let android = device.platform == "android"
        try validateLaunch(params, android: android)
        if android {
            _ = try await AndroidEmulatorManager.bootIfNeeded(udid: id)
        } else {
            try await SimctlManager.bootIfNeeded(udid: id)
        }
        device.state = "Booted"
        try verifyPane()
        let bundle = try await launch(params, udid: id, android: android)
        try verifyPane()
        // Only present a successfully booted target. Errors leave the previous sidebar intact.
        window.showSimulatorSidebar(device: device, bundleId: bundle, initialImage: nil, isBooting: false)
        var data = CortaIPCData(udid: id, deviceName: device.name, runtime: device.runtime, bundleId: bundle)
        data.state = device.state
        data.platform = device.platform
        if android { data.foreground = bundle }
        return .success(message: bundle.map { "Launched \($0) on \(device.name)." } ?? "Opened \(device.name).",
            data: data)
    }
}

extension CortaIPCRouter {
    private static func resolvePlatform(
        _ action: CortaIPCAction, params: CortaIPCParams, requested: String?
    ) throws -> String? {
        var platform = params.platform
        if action != .simList, let requested {
            let actual = AndroidEmulatorManager.isAndroidUDID(requested) ? "android" : "ios"
            if let platform, platform != actual && platform != "all" { throw invalid }
            platform = actual
        } else if let path = params.app, platform == nil {
            platform = path.lowercased().hasSuffix(".apk") ? "android" : "ios"
        }
        return platform
    }

    private static func filterCapabilities(
        _ response: inout CortaIPCResponse, permissions: Configuration, udid id: String
    ) {
        if let actions = response.data?.capabilities {
            response.data?.capabilities = actions.filter { name in
                if name == "id" { return permissions.simulatorCLICapture }
                guard let value = CortaIPCAction(rawValue: "sim." + name) else { return true }
                return allows(value, CortaIPCParams(), configuration: permissions)
            }
            if permissions.simulatorCLIInstall && permissions.simulatorCLIInput {
                response.data?.capabilities?.append("install")
            }
            if permissions.simulatorCLIShutdown && SimulatorLifecycleTracker.shared.isOwnedByCorta(udid: id) {
                response.data?.capabilities?.append("shutdown")
            }
        }
    }

    static let invalid = CortaIPCError(code: "INVALID_PARAMS", message: "Invalid simulator arguments.")
    private static let changed = CortaIPCError(code: "DEVICE_CHANGED",
        message: "Target changed. Select the device using sim run --udid.")

    static func select(_ devices: [CortaIPCDevice], udid: String?, name: String?, boot: Bool) throws -> CortaIPCDevice {
        if let udid {
            guard !udid.isEmpty else { throw invalid }
            return try SimctlManager.resolveDevice(from: devices, device: nil, udid: udid)
        }
        let matches = devices.filter { device in
            guard let name else { return true }
            return device.platform == "android" ? name
                == device.name : name.caseInsensitiveCompare(device.name) == .orderedSame
        }
        let online = matches.filter { $0.state == "Booted" }
        if online.count == 1 { return online[0] }
        if boot, matches.count == 1 { return matches[0] }
        if online.count > 1 || (boot && matches.count > 1) {
            throw CortaIPCError(code: "AMBIGUOUS_DEVICE", message: "Multiple matching devices. Pass --udid.")
        }
        throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "No matching device. Run sim list and sim run --udid.")
    }

    static func list(_ platform: String?) async throws -> [CortaIPCDevice] {
        if platform == "android" { return await AndroidEmulatorManager.listDevices() }
        if platform == "ios" { return try await SimctlManager.listDevices() }
        let (ios, android) = await SimulatorDeviceRegistry.shared.inventory()
        return ((try? ios.get()) ?? []) + android
    }

    private static func validateLaunch(_ params: CortaIPCParams, android: Bool) throws {
        if let bundle = params.bundleId {
            guard !bundle.isEmpty, !bundle.hasPrefix("-"), bundle.utf8.count <= 255,
                bundle.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                    (97...122).contains($0) || [45, 46, 95].contains($0) }) else { throw invalid }
        }
        if let app = params.app {
            guard app.hasPrefix("/"), app.lowercased().hasSuffix(android ? ".apk" : ".app"),
                FileManager.default.fileExists(atPath: app) else { throw invalid }
        }
    }

    private static func launch(_ params: CortaIPCParams, udid: String, android: Bool) async throws -> String? {
        if let path = params.app {
            return android
                ? try await AndroidEmulatorManager.installAndLaunch(udid: udid,
                    apkPath: path, packageName: params.bundleId)
                : try await SimctlManager.installAndLaunch(udid: udid, appPath: path, bundleId: params.bundleId)
        }
        if let bundle = params.bundleId {
            if android {
                try await AndroidEmulatorManager.launchApp(udid: udid, bundleId: bundle)
            } else {
                try await SimctlManager.launchApp(udid: udid, bundleId: bundle)
            }
        }
        return params.bundleId
    }
}

extension CortaIPCRouter {
    static func execute(
        _ action: CortaIPCAction, _ params: CortaIPCParams, device: CortaIPCDevice,
        pane: String, sidebar: SimulatorSidebarViewController? = nil
    ) async throws -> CortaIPCResponse {
        let id = device.udid
        let android = device.platform == "android"
        var data = CortaIPCData(udid: id, deviceName: device.name, runtime: device.runtime)
        data.platform = device.platform
        data.state = device.state
        var message = "Completed \(action.rawValue) on \(id)."
        guard device.state == "Booted" || [.simStatus, .simCapabilities, .simWait, .simRecord].contains(action) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Device is not booted.")
        }
        switch action {
        case .simStatus, .simCapabilities:
            data = try await status(data, device: device, pane: pane, sidebar: sidebar)
        case .simLaunch:
            try validateLaunch(params, android: android)
            guard params.app == nil, params.bundleId != nil else { throw invalid }
            data.bundleId = try await launch(params, udid: id, android: android)
            if android { data.foreground = data.bundleId }
        case .simScreenshot:
            let capture = android
                ? try await AndroidEmulatorManager.captureScreenshot(udid: id, outputPath: params.out)
                : try await SimctlManager.captureScreenshot(udid: id, outputPath: params.out)
            data.screenshot = capture.path
            data.width = capture.width
            data.height = capture.height
            message = "Saved screenshot to \(capture.path)"
        case .simRecord:
            try await record(params, device: device, pane: pane, data: &data)
            message = data.recording ?? data.recordingState ?? ""
        case .simText:
            guard let text = params.text else { throw invalid }
            try await SimulatorAutomation.input(text, udid: id)
            message = "Text input sent to \(id)."
        case .simKey, .simHome, .simBack:
            let key = action == .simHome ? "home" : action == .simBack ? "back" : params.key ?? ""
            try await SimulatorAutomation.key(key, udid: id)
        case .simHinge:
            guard let value = params.operation, let angle = Int(value), (0...180).contains(angle) else { throw invalid }
            try await switchPanel(device, opening: angle > 0, sidebar: sidebar, angle: angle)
        case .simFold, .simUnfold:
            guard params.operation == nil else { throw invalid }
            try await switchPanel(device, opening: action == .simUnfold, sidebar: sidebar)
        case .simRotate:
            try await rotate(params, device: device, sidebar: sidebar, data: &data)
        case .simTap, .simSwipe, .simPinch:
            try await gesture(action, params, device: device, sidebar: sidebar)
        case .simWait, .simInspect, .simFind, .simAssert:
            data = try await query(action, params, device: device, data: data, sidebar: sidebar)
            message = "Matched \(data.elements?.count ?? 0) item(s) on \(id)."
        default: throw invalid
        }
        refreshIfPolling(sidebar, id: id, after: action)
        return .success(message: message, data: data)
    }

    private static func refreshIfPolling(
        _ sidebar: SimulatorSidebarViewController?, id: String, after action: CortaIPCAction
    ) {
        if sidebar?.model.device?.udid == id, sidebar?.model.isPolling == true,
            [.simTap, .simSwipe, .simPinch, .simText, .simKey, .simHome, .simBack, .simRotate,
             .simFold, .simUnfold, .simHinge, .simLaunch].contains(action) {
            sidebar?.refreshPreviewSoon()
        }
    }

    private static func record(
        _ params: CortaIPCParams, device: CortaIPCDevice, pane: String, data: inout CortaIPCData
    ) async throws {
        let id = device.udid
        let recordings = SimulatorRecordings.shared
        switch params.operation {
        case "start":
            guard device.state == "Booted" else { throw invalid }
            try await recordings.start(id, owner: pane, out: params.out)
        case "stop", "retry":
            _ = try await recordings.finish(id, owner: pane, retry: params.operation == "retry", out: params.out)
        case "status": break
        default: throw invalid
        }
        data.recordingState = recordings.state(id, owner: pane)
        data.recording = recordings.output(id, owner: pane)
    }

    private static func rotate(
        _ params: CortaIPCParams, device: CortaIPCDevice,
        sidebar: SimulatorSidebarViewController?, data: inout CortaIPCData
    ) async throws {
        let id = device.udid
        let android = device.platform == "android"
        guard let direction = SimctlManager.RotationDirection(rawValue: params.operation ?? "") else {
            throw invalid
        }
        let orientation = android ? try await AndroidEmulatorManager.rotate(udid: id, direction: direction)
            : try await SimctlManager.rotate(udid: id, direction: direction)
        if let orientation {
            data.orientation = String(describing: orientation)
            await sidebar?.syncPhysicalOrientation(orientation, udid: id)
        }
    }

    private static func gesture(
        _ action: CortaIPCAction, _ params: CortaIPCParams, device: CortaIPCDevice,
        sidebar: SimulatorSidebarViewController?
    ) async throws {
        let id = device.udid
        let android = device.platform == "android"
        if action == .simPinch { return try await pinch(params, device: device) }
        let duration = params.duration ?? 0.28
        guard duration.isFinite, (0.05...5).contains(duration) else { throw invalid }
        let coordinates = action == .simTap ? [params.x,
            params.y] : [params.fromX, params.fromY, params.toX, params.toY]
        let values = coordinates.compactMap { $0 }
        guard values.count == coordinates.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }),
            [nil, "px", "normalized"].contains(params.units) else { throw invalid }
        let pixels = params.units == "px" || (params.units == nil && values.contains { $0 > 1 })
        let panel = android ? nil : try await SimulatorHIDBridge.shared.inputPanel(for: id)
        var size = panel?.visibleSize
        if size == nil, android || pixels {
            size = try await screenSize(id, sidebar: sidebar)
        }
        try Task.checkCancellation()
        let from = try point(values[0], values[1], pixels: pixels, size: size)
        if action == .simTap {
            if let panel {
                try await SimulatorHIDBridge.shared.tap(
                    udid: id, normalizedPoint: panel.digitizerPoint(from), panel: panel)
            } else {
                try await AndroidEmulatorManager.tap(udid: id, normalizedPoint: from, screenSize: size)
            }
        } else {
            let to = try point(values[2], values[3], pixels: pixels, size: size)
            if let panel {
                try await SimulatorHIDBridge.shared.swipe(udid: id, from: panel.digitizerPoint(from),
                    to: panel.digitizerPoint(to), duration: duration, panel: panel)
            } else {
                try await AndroidEmulatorManager.swipe(udid: id, from: from, to: to,
                    duration: duration, screenSize: size)
            }
        }
    }

    private static func targetWindowController(paneID: String) -> TerminalWindowController? {
        (NSApp.delegate as? AppDelegate)?.terminalWindowControllers.first { controller in
            controller.tabs.contains { tab in
                tab.split.panes.contains { $0.ipcPaneID.uuidString == paneID }
            }
        }
    }
}
