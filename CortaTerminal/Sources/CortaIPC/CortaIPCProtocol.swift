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

import Foundation

/// Wire constants for Corta's opt-in local Unix domain socket IPC protocol
/// (NDJSON: one UTF-8 JSON object terminated by `\n` per connection).
public enum CortaIPCProtocol {
    public static let version = 1
    public static let requestLimit = 64 * 1024
    public static let responseLimit = 1024 * 1024

    public static let socketVariable = "CORTA_SOCKET"
    public static let tokenVariable = "CORTA_IPC_TOKEN"
    public static let paneIDVariable = "CORTA_PANE_ID"

    public static let socketDirectoryPrefix = "c-ipc."
    public static let socketFileName = "s"
}

public enum CortaIPCAction: String, Codable, Sendable, Equatable {
    case simList = "sim.list"
    case simRun = "sim.run"
    case simScreenshot = "sim.screenshot"
    case simTap = "sim.tap"
    case simSwipe = "sim.swipe"
    case simPinch = "sim.pinch"
    case simStatus = "sim.status"
    case simCapabilities = "sim.capabilities"
    case simLaunch = "sim.launch"
    case simWait = "sim.wait"
    case simText = "sim.text"
    case simKey = "sim.key"
    case simBack = "sim.back"
    case simHome = "sim.home"
    case simRotate = "sim.rotate"
    case simHinge = "sim.hinge"
    case simFold = "sim.fold"
    case simUnfold = "sim.unfold"
    case simInspect = "sim.inspect"
    case simFind = "sim.find"
    case simAssert = "sim.assert"
    case simRecord = "sim.record"
    case simClose = "sim.close"

    public var clientTimeoutSeconds: Double {
        switch self {
        case .simRun: 245
        case .simRecord: 65
        case .simWait: 135
        case .simInspect, .simFind, .simAssert: 105
        default: 50
        }
    }
}

public struct CortaIPCParams: Codable, Sendable, Equatable {
    public var expectedUDID: String?
    public var selectionEpoch: UInt64?
    public var device: String?
    public var udid: String?
    public var app: String?
    public var bundleId: String?
    public var out: String?
    public var platform: String?
    public var shutdown: Bool?
    public var x: Double?
    public var y: Double?
    public var fromX: Double?
    public var fromY: Double?
    public var toX: Double?
    public var toY: Double?
    public var duration: Double?
    public var text: String?
    public var key: String?
    public var units: String?
    public var timeout: Double?
    public var operation: String?
    public var selector: String?

    public init(
        device: String? = nil,
        udid: String? = nil,
        app: String? = nil,
        bundleId: String? = nil,
        out: String? = nil,
        platform: String? = nil,
        shutdown: Bool? = nil,
        x: Double? = nil,
        y: Double? = nil,
        fromX: Double? = nil,
        fromY: Double? = nil,
        toX: Double? = nil,
        toY: Double? = nil,
        duration: Double? = nil
    ) {
        self.device = device
        self.udid = udid
        self.app = app
        self.bundleId = bundleId
        self.out = out
        self.platform = platform
        self.shutdown = shutdown
        self.x = x
        self.y = y
        self.fromX = fromX
        self.fromY = fromY
        self.toX = toX
        self.toY = toY
        self.duration = duration
    }
}

public struct CortaIPCRequest: Codable, Sendable, Equatable {
    public var version: Int
    public var token: String
    public var paneId: String?
    public var action: String
    public var params: CortaIPCParams?

    public init(
        version: Int = CortaIPCProtocol.version,
        token: String,
        paneId: String? = nil,
        action: String,
        params: CortaIPCParams? = nil
    ) {
        self.version = version
        self.token = token
        self.paneId = paneId
        self.action = action
        self.params = params
    }
}

public struct CortaIPCDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: String { udid }
    public var attachedToCurrentWindow: Bool?
    public var selectionEpoch: UInt64?
    public var udid: String
    public var name: String
    public var runtime: String
    public var state: String
    public var platform: String

    public init(udid: String, name: String, runtime: String, state: String, platform: String = "ios") {
        self.udid = udid
        self.name = name
        self.runtime = runtime
        self.state = state
        self.platform = platform
    }
}

public struct CortaIPCElement: Codable, Sendable, Equatable {
    public var text: String
    public var identifier: String?
    public var role: String?
    public var bounds: [Int]
    public var depth: Int

    public init(text: String, identifier: String? = nil, role: String? = nil, bounds: [Int], depth: Int = 0) {
        self.text = text
        self.identifier = identifier
        self.role = role
        self.bounds = bounds
        self.depth = depth
    }
}

public struct CortaIPCData: Codable, Sendable, Equatable {
    public var scope: String?
    public var windowId: String?
    public var paneId: String?
    public var sidebarVisible: Bool?
    public var selectedDevice: CortaIPCDevice?
    public var bootedCount: Int?
    public var devices: [CortaIPCDevice]?
    public var udid: String?
    public var deviceName: String?
    public var runtime: String?
    public var bundleId: String?
    public var screenshot: String?
    public var platform: String?
    public var state: String?
    public var orientation: String?
    public var connection: String?
    public var foreground: String?
    public var capabilities: [String]?
    public var recording: String?
    public var recordingState: String?
    public var source: String?
    public var elements: [CortaIPCElement]?
    public var width: Int?
    public var height: Int?

    public init(
        devices: [CortaIPCDevice]? = nil,
        udid: String? = nil,
        deviceName: String? = nil,
        runtime: String? = nil,
        bundleId: String? = nil,
        screenshot: String? = nil,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.devices = devices
        self.udid = udid
        self.deviceName = deviceName
        self.runtime = runtime
        self.bundleId = bundleId
        self.screenshot = screenshot
        self.width = width
        self.height = height
    }
}

public struct CortaIPCError: Codable, Sendable, Equatable, Error {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct CortaIPCResponse: Codable, Sendable, Equatable {
    public var version: Int
    public var ok: Bool
    public var message: String?
    public var data: CortaIPCData?
    public var error: CortaIPCError?

    public init(
        version: Int = CortaIPCProtocol.version,
        ok: Bool,
        message: String? = nil,
        data: CortaIPCData? = nil,
        error: CortaIPCError? = nil
    ) {
        self.version = version
        self.ok = ok
        self.message = message
        self.data = data
        self.error = error
    }

    public static func success(message: String? = nil, data: CortaIPCData? = nil) -> Self {
        CortaIPCResponse(ok: true, message: message, data: data)
    }

    public static func failure(code: String, message: String) -> Self {
        CortaIPCResponse(ok: false, error: CortaIPCError(code: code, message: message))
    }

    public func encodeLine() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }
}

extension CortaIPCRequest {
    public func encodeLine() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }
}
