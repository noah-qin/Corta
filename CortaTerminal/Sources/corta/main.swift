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

import CortaIPC
import Darwin
import Foundation

private enum ExitCode {
    static let ok: Int32 = 0
    static let failed: Int32 = 1
    static let usage: Int32 = 2
    static let notInCorta: Int32 = 10
}

private func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

private func writeStdout(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

private let notInCortaMessage =
    "Error: Not running inside a Corta terminal with Simulator CLI enabled "
    + "(CORTA_SOCKET unavailable). Use native 'xcrun simctl' or 'adb' instead."

private func printResponse(
    _ response: CortaIPCResponse, action: CortaIPCAction, bootedOnly: Bool,
    json: Bool) -> Int32 {
    if json {
        var outputResponse = response
        if action == .simList, bootedOnly, let devices = response.data?.devices {
            let visible = devices.filter { $0.state == "Booted" }
            outputResponse.data?.devices = visible
            outputResponse.message = "Found \(visible.count) simulator(s)."
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(outputResponse), let text = String(data: data, encoding: .utf8) {
            writeStdout(text)
        } else {
            writeStdout("{\"ok\":\(response.ok)}")
        }
        return response.ok ? ExitCode.ok : ExitCode.failed
    }

    guard response.ok else {
        if let error = response.error {
            writeStderr("Error [\(error.code)]: \(error.message)")
        } else {
            writeStderr("Error: \(response.message ?? "Command failed.")")
        }
        return ExitCode.failed
    }

    switch action {
    case .simList:
        let devices = response.data?.devices ?? []
        let useColor = isatty(STDOUT_FILENO) == 1
        writeStdout(CLITableFormatter.formatDevices(devices, bootedOnly: bootedOnly, color: useColor))
    case .simScreenshot:
        if let path = response.data?.screenshot {
            writeStdout(path)
        } else if let message = response.message {
            writeStdout(message)
        }
    case .simInspect, .simFind, .simCapabilities, .simStatus:
        if let data = response.data, let bytes = try? JSONEncoder().encode(data) {
            writeStdout(String(decoding: bytes, as: UTF8.self))
        }
    default:
        if let message = response.message {
            writeStdout(message)
        }
    }
    return ExitCode.ok
}

private func localError(_ code: String, _ message: String) {
    if CommandLine.arguments.contains("--json") {
        _ = printResponse(.failure(code: code, message: message), action: .simList, bootedOnly: false, json: true)
    } else {
        writeStderr(message)
    }
}

private func run() -> Int32 {
    let command: CortaCLICommand
    switch CortaCLICommand.parse(Array(CommandLine.arguments.dropFirst())) {
    case .success(let parsed):
        command = parsed
    case .failure(let error):
        localError("INVALID_PARAMS",
            CommandLine.arguments.contains("--json") ? error.message : "Error: \(error.message)\n\n\(error.usage)")
        return ExitCode.usage
    }

    return execute(command)
}

private func absolutePath(_ path: String) -> String {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
}

private func execute(_ command: CortaCLICommand) -> Int32 {
    let action: CortaIPCAction
    let params: CortaIPCParams
    var bootedOnly = false
    let json: Bool

    switch command {
    case .help:
        writeStdout(CortaCLICommand.rootHelp)
        return ExitCode.ok
    case .version:
        writeStdout(CortaCLICommand.versionString)
        return ExitCode.ok
    case .simHelp:
        writeStdout(CortaCLICommand.simHelpText)
        return ExitCode.ok
    case .simList(let onlyBooted, let platform, let wantsJSON):
        action = .simList
        params = CortaIPCParams(platform: platform)
        bootedOnly = onlyBooted
        json = wantsJSON
    case .simRun(let device, let udid, let platform, let app, let bundleId, let wantsJSON):
        action = .simRun
        let resolvedApp = app.map(absolutePath)
        params = CortaIPCParams(device: device, udid: udid, app: resolvedApp, bundleId: bundleId, platform: platform)
        json = wantsJSON
    case .simScreenshot(let out, let udid, let wantsJSON):
        action = .simScreenshot
        let resolvedOut = out.map(absolutePath)
        params = CortaIPCParams(udid: udid, out: resolvedOut)
        json = wantsJSON
    case .simTap(let x, let y, let udid, let wantsJSON):
        action = .simTap
        params = CortaIPCParams(udid: udid, x: x, y: y)
        json = wantsJSON
    case .simSwipe(let fromX, let fromY, let toX, let toY, let duration, let udid, let wantsJSON):
        action = .simSwipe
        params = CortaIPCParams(udid: udid, fromX: fromX, fromY: fromY, toX: toX, toY: toY, duration: duration)
        json = wantsJSON
    case .operation(let operation, var payload, let wantsJSON):
        action = operation
        if let app = payload.app { payload.app = absolutePath(app) }
        if let path = payload.out {
            payload.out = absolutePath(path)
        }
        params = payload
        json = wantsJSON
    case .simClose(let shutdown, let wantsJSON):
        action = .simClose
        params = CortaIPCParams(shutdown: shutdown)
        json = wantsJSON
    }
    return send(action, params, bootedOnly: bootedOnly, json: json)
}

private func send(_ action: CortaIPCAction, _ params: CortaIPCParams, bootedOnly: Bool, json: Bool) -> Int32 {
    let environment = ProcessInfo.processInfo.environment
    guard let socketPath = environment[CortaIPCProtocol.socketVariable], !socketPath.isEmpty,
        let token = environment[CortaIPCProtocol.tokenVariable], !token.isEmpty
    else {
        localError("NOT_IN_CORTA", notInCortaMessage)
        return ExitCode.notInCorta
    }

    let request = CortaIPCRequest(
        token: token,
        paneId: environment[CortaIPCProtocol.paneIDVariable],
        action: action.rawValue,
        params: params
    )
    switch CortaIPCSocket.send(request: request, to: socketPath, timeoutSeconds: action.clientTimeoutSeconds) {
    case .success(let response):
        return printResponse(response, action: action, bootedOnly: bootedOnly, json: json)
    case .failure(let error):
        switch error {
        case .connectFailed:
            localError("NOT_IN_CORTA", notInCortaMessage)
            return ExitCode.notInCorta
        case .encodingFailed(let message):
            localError("IPC_FAILED", "Error: Failed to encode request: \(message)")
            return ExitCode.failed
        case .writeFailed:
            localError("IPC_FAILED", "Error: Failed to send request to Corta.")
            return ExitCode.failed
        case .readFailed:
            localError("IPC_TIMEOUT", "Error: Timed out or lost connection waiting for Corta response.")
            return ExitCode.failed
        case .invalidResponse(let message):
            localError("IPC_FAILED", "Error: Received invalid response from Corta: \(message)")
            return ExitCode.failed
        }
    }
}

exit(run())
