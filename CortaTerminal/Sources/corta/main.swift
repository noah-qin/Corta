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

private func printResponse(_ response: CLIResponse, action: CLIAction, bootedOnly: Bool, json: Bool) -> Int32 {
    if json {
        var outputResponse = response
        if action == .simList, bootedOnly, let devices = response.data?.devices {
            outputResponse.data?.devices = devices.filter { $0.state == "Booted" }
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
    case .simRun, .simTap, .simSwipe, .simClose:
        if let message = response.message {
            writeStdout(message)
        }
    }
    return ExitCode.ok
}

private func run() -> Int32 {
    let command: CLICommand
    switch CLICommand.parse(Array(CommandLine.arguments.dropFirst())) {
    case .success(let parsed):
        command = parsed
    case .failure(let error):
        writeStderr("Error: \(error.message)\n\n\(error.usage)")
        return ExitCode.usage
    }

    let action: CLIAction
    let params: CLIParams
    var bootedOnly = false
    let json: Bool

    switch command {
    case .help:
        writeStdout(CLICommand.rootHelp)
        return ExitCode.ok
    case .version:
        writeStdout(CLICommand.versionString)
        return ExitCode.ok
    case .simHelp:
        writeStdout(CLICommand.simHelpText)
        return ExitCode.ok
    case .simList(let onlyBooted, let platform, let wantsJSON):
        action = .simList
        params = CLIParams(platform: platform)
        bootedOnly = onlyBooted
        json = wantsJSON
    case .simRun(let device, let udid, let platform, let app, let bundleId, let wantsJSON):
        action = .simRun
        let resolvedApp = app.map { path -> String in
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        }
        params = CLIParams(device: device, udid: udid, app: resolvedApp, bundleId: bundleId, platform: platform)
        json = wantsJSON
    case .simScreenshot(let out, let udid, let wantsJSON):
        action = .simScreenshot
        let resolvedOut = out.map { path -> String in
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        }
        params = CLIParams(udid: udid, out: resolvedOut)
        json = wantsJSON
    case .simTap(let x, let y, let udid, let wantsJSON):
        action = .simTap
        params = CLIParams(udid: udid, x: x, y: y)
        json = wantsJSON
    case .simSwipe(let fromX, let fromY, let toX, let toY, let duration, let udid, let wantsJSON):
        action = .simSwipe
        params = CLIParams(udid: udid, fromX: fromX, fromY: fromY, toX: toX, toY: toY, duration: duration)
        json = wantsJSON
    case .simClose(let shutdown, let wantsJSON):
        action = .simClose
        params = CLIParams(shutdown: shutdown)
        json = wantsJSON
    }

    let environment = ProcessInfo.processInfo.environment
    guard let socketPath = environment[CLIProtocol.socketVariable], !socketPath.isEmpty,
        let token = environment[CLIProtocol.tokenVariable], !token.isEmpty
    else {
        writeStderr(notInCortaMessage)
        return ExitCode.notInCorta
    }

    let request = CLIRequest(
        token: token,
        paneId: environment[CLIProtocol.paneIDVariable],
        action: action.rawValue,
        params: params
    )
    switch CLISocket.send(request: request, to: socketPath, timeoutSeconds: action.clientTimeoutSeconds) {
    case .success(let response):
        return printResponse(response, action: action, bootedOnly: bootedOnly, json: json)
    case .failure(let error):
        switch error {
        case .connectFailed:
            writeStderr(notInCortaMessage)
            return ExitCode.notInCorta
        case .encodingFailed(let message):
            writeStderr("Error: Failed to encode request: \(message)")
            return ExitCode.failed
        case .writeFailed:
            writeStderr("Error: Failed to send request to Corta.")
            return ExitCode.failed
        case .readFailed:
            writeStderr("Error: Timed out or lost connection waiting for Corta response.")
            return ExitCode.failed
        case .invalidResponse(let message):
            writeStderr("Error: Received invalid response from Corta: \(message)")
            return ExitCode.failed
        }
    }
}

exit(run())
