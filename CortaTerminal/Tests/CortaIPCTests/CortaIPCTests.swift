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
import Testing

@testable import CortaIPC

@Suite("CortaIPC")
struct CortaIPCTests {
    @Test func selectedDeviceGuardsAndHinge() throws {
        let arguments = ["sim", "hinge", "130", "--selection-epoch", "42", "--expect-udid", "test-id", "--json"]
        guard case .operation(.simHinge, let params, true) = try CortaCLICommand.parse(arguments).get() else {
            Issue.record("Expected a guarded hinge request")
            return
        }
        #expect(params.expectedUDID == "test-id" && params.selectionEpoch == 42 && params.operation == "130")
        for values in [["hinge", "181"], ["hinge", "-1"], ["hinge", "NaN"], ["hinge", "90.5"],
                       ["home", "--selection-epoch", "-1"], ["tap", "1", "1", "--expect-udid"]] {
            #expect(throws: (any Error).self) { try CortaCLICommand.parse(["sim"] + values).get() }
        }
    }

    @Test("request and response round-trip as single-line NDJSON")
    func ndjsonRoundTrip() throws {
        let request = CortaIPCRequest(
            token: "abc123",
            paneId: "pane-1",
            action: CortaIPCAction.simRun.rawValue,
            params: CortaIPCParams(device: "iPhone 16", app: "/tmp/MyApp.app"))
        let encodedRequest = try request.encodeLine()
        #expect(encodedRequest.last == 0x0A)
        let body = encodedRequest.dropLast()
        #expect(!body.contains(0x0A))
        let decodedRequest = try JSONDecoder().decode(CortaIPCRequest.self, from: Data(body))
        #expect(decodedRequest == request)

        let response = CortaIPCResponse.success(
            message: "Launched",
            data: CortaIPCData(
                udid: "1111-2222",
                deviceName: "iPhone 16",
                runtime: "iOS 26.0",
                bundleId: "com.example.App",
                screenshot: "/tmp/shot.png",
                width: 1179,
                height: 2556))
        let encodedResponse = try response.encodeLine()
        #expect(encodedResponse.last == 0x0A)
        let decodedResponse = try JSONDecoder().decode(
            CortaIPCResponse.self, from: Data(encodedResponse.dropLast()))
        #expect(decodedResponse == response)
    }

    @Test func multilineFailureDoesNotSplitOrConsumeTheNextResponse() throws {
        let failure = CortaIPCResponse.failure(code: "invalid", message: "路径\r\n\"quoted\"\nline")
        let success = CortaIPCResponse.success(message: "ready")
        let stream = try failure.encodeLine() + success.encodeLine()
        #expect(stream.last == 0x0A)
        let lines = stream.split(separator: 0x0A, omittingEmptySubsequences: false)
        try #require(lines.count == 3)
        #expect(lines[2].isEmpty)
        let decoded = try lines.prefix(2).map { try JSONDecoder().decode(CortaIPCResponse.self, from: $0) }
        #expect(decoded == [failure, success])
    }

    @Test func unknownRootCommandReturnsRootUsage() throws {
        guard case .failure(let error) = CortaCLICommand.parse(["unknown", "--help"]) else {
            Issue.record("An unknown command must fail even with a trailing help flag")
            return
        }
        #expect(error.usage == CortaCLICommand.rootHelp)
        #expect(error.message.contains("unknown"))
    }

    @Test("socketAddress enforces macOS sun_path length limit")
    func socketAddressLengthLimit() {
        #expect(CortaIPCSocket.socketAddress("") == nil)
        #expect(CortaIPCSocket.socketAddress("/tmp/c.sock") != nil)
        let tooLong = "/" + String(repeating: "a", count: 104)
        #expect(CortaIPCSocket.socketAddress(tooLong) == nil)
    }

    @Test("constantTimeEqual compares tokens accurately")
    func constantTimeEqualCheck() {
        #expect(CortaIPCSocket.constantTimeEqual("deadbeef", "deadbeef"))
        #expect(!CortaIPCSocket.constantTimeEqual("deadbeef", "deadbeee"))
        #expect(!CortaIPCSocket.constantTimeEqual("short", "longer-token"))
    }

    @Test("CLI parser handles all valid commands and flags")
    func cliParserValidCommands() throws {
        #expect(try CortaCLICommand.parse([]).get() == .help)
        #expect(try CortaCLICommand.parse(["--help"]).get() == .help)
        #expect(try CortaCLICommand.parse(["--version"]).get() == .version)
        #expect(try CortaCLICommand.parse(["sim", "--help"]).get() == .simHelp)
        #expect(try CortaCLICommand.parse(["sim", "list"]).get() == .simList(bootedOnly: false, platform: nil,
            json: false))
        #expect(try CortaCLICommand.parse(["sim", "list",
            "--booted"]).get() == .simList(bootedOnly: true, platform: nil, json: false))
        #expect(
            try CortaCLICommand.parse(["sim", "list", "--platform", "android", "--booted", "--json"]).get()
                == .simList(bootedOnly: true, platform: "android", json: true))
        #expect(try CortaCLICommand.parse(["sim", "list", "--platform", "ios",
            "--json"]).get() == .simList(bootedOnly: false, platform: "ios", json: true))
        #expect(
            try CortaCLICommand.parse([
                "sim", "run",
                "--device", "iPhone 16",
                "--udid", "ABCD-1234",
                "--platform", "ios",
                "--app", "/path/MyApp.app",
                "--bundle-id", "com.example.App",
                "--json",
            ]).get()
                == .simRun(
                    device: "iPhone 16",
                    udid: "ABCD-1234",
                    platform: "ios",
                    app: "/path/MyApp.app",
                    bundleId: "com.example.App",
                    json: true))
        #expect(
            try CortaCLICommand.parse([
                "sim", "run",
                "--platform", "android",
                "--app", "/tmp/app.apk",
            ]).get()
                == .simRun(
                    device: nil,
                    udid: nil,
                    platform: "android",
                    app: "/tmp/app.apk",
                    bundleId: nil,
                    json: false))
    }

    @Test("CLI parser handles screenshots, gestures and close")
    func cliParserDeviceCommands() throws {
        #expect(
            try CortaCLICommand.parse(["sim", "screenshot", "--out", "/tmp/a.png"]).get()
                == .simScreenshot(out: "/tmp/a.png", udid: nil, json: false))
        #expect(
            try CortaCLICommand.parse(["sim", "tap", "--x", "0.5", "--y", "0.75", "--json"]).get()
                == .simTap(x: 0.5, y: 0.75, udid: nil, json: true))
        #expect(
            try CortaCLICommand.parse([
                "sim", "swipe",
                "--from-x", "0.8", "--from-y", "0.5",
                "--to-x", "0.2", "--to-y", "0.5",
                "--duration", "0.35",
            ]).get()
                == .simSwipe(fromX: 0.8, fromY: 0.5, toX: 0.2, toY: 0.5, duration: 0.35, udid: nil, json: false))
        #expect(
            try CortaCLICommand.parse(["sim", "close", "--shutdown", "--json"]).get()
                == .simClose(shutdown: true, json: true))
    }

    @Test func pinchCenterAndDirection() throws {
        let command = try CortaCLICommand.parse(["sim", "pinch", "out", "--x", "0.4", "--y", "0.3", "--json"]).get()
        guard case .operation(.simPinch, let params, true) = command else {
            Issue.record("Pinch should use the authorized operation path")
            return
        }
        #expect(params.x == 0.4 && params.y == 0.3 && params.operation == "out")
        _ = try CortaCLICommand.parse(["sim", "pinch", "in"]).get()
    }

    @Test("CLI parser rejects unknown commands and missing flag values")
    func cliParserErrors() {
        for badArgs in [
            ["unknown"],
            ["sim", "bogus"],
            ["sim", "pinch", "zoom"],
            ["sim", "pinch", "in", "--x", "0.2"],
            ["sim", "pinch", "out", "--x", "nan", "--y", "0.3"],
            ["sim", "pinch", "out", "--x", "0", "--y", "0.3"],
            ["sim", "run", "--device"],
            ["sim", "run", "--app"],
            ["sim", "screenshot", "--out"],
            ["sim", "list", "--nope"],
            ["sim", "list", "--platform", "windows"],
            ["sim", "run", "--platform", "all"],
        ] {
            if case .success = CortaCLICommand.parse(badArgs) {
                Issue.record("Expected parse error for \(badArgs)")
            }
        }
    }

    @Test("displayWidth counts CJK characters as two columns so tables align")
    func cjkDisplayWidthAlignment() {
        let cjk = "Same Sky · 中文检查"
        let ascii = "Same Sky · Demo"
        // "Same Sky · " (11) + 4 CJK chars * 2 (8) = 19
        #expect(CortaCLITableLayout.displayWidth(cjk) == 19)
        #expect(CortaCLITableLayout.truncate("A中文Z", maxWidth: 4) == "A中…")
        #expect(CortaCLITableLayout.truncate("模拟", maxWidth: 4) == "模拟")
        // "Same Sky · Demo" = 15
        #expect(CortaCLITableLayout.displayWidth(ascii) == 15)
        let paddedCJK = CortaCLITableLayout.pad(cjk, to: 24)
        let paddedASCII = CortaCLITableLayout.pad(ascii, to: 24)
        #expect(CortaCLITableLayout.displayWidth(paddedCJK) == 24)
        #expect(CortaCLITableLayout.displayWidth(paddedASCII) == 24)
    }

    @Test("Automation commands preserve target and reject malformed input")
    func automation() throws {
        for args in [["status"], ["capabilities"], ["wait", "--text", "设置", "--timeout", "3"],
                     ["record", "start", "--out", "test.mp4"], ["record", "stop"], ["record", "retry"],
                     ["text", "中文 test"], ["key", "enter"], ["rotate", "right"], ["fold"], ["unfold"],
                     ["launch", "--bundle-id", "abc"],
                     ["tap", "--units", "px", "--x", "1", "--y", "0"], ["close", "--shutdown"]] {
            let command = try CortaCLICommand.parse(["sim"] + args + ["--udid", "android:Pixel_XL", "--json"]).get()
            guard case .operation(let action, let payload, true) = command else {
                Issue.record("Unexpected command")
                continue
            }
            #expect(action.rawValue == "sim." + args[0])
            #expect(payload.udid == "android:Pixel_XL")
        }
        for args in [["record", "stop", "--out", "x"], ["wait", "--timeout", "nan"], ["launch"], ["find"],
                     ["tap", "--x", "inf", "--y", "0"], ["tap", "--x", "-1", "--y", "1"],
                     ["fold", "extra"], ["unfold", "0"], ["rotate", "sideways"],
                     ["key", "unknown"], ["text", ""], ["record", "foreign"]] {
            #expect(throws: CortaCLICommand.ParseError.self) { _ = try CortaCLICommand.parse(["sim"] + args).get() }
        }
    }
}

extension CortaIPCTests {
    @Test func ambiguousDeviceOptionsFailBeforeDispatch() {
        let commands = [
            ["run"], ["screenshot"], ["tap", "--x", "1", "--y", "0"],
            ["swipe", "--from-x", "0", "--from-y", "0", "--to-x", "1", "--to-y", "1"],
        ]
        for command in commands {
            for options in [["--udid", "android:Twin", "--udid", "android:twin"], ["--udid", "--json"]] {
                let args = ["sim"] + command + options + ["--selection-epoch", "7"]
                #expect(throws: CortaCLICommand.ParseError.self) { try CortaCLICommand.parse(args).get() }
            }
        }
        for option in ["--device", "--platform"] {
            let args = ["sim", "run", option, "ios", option, "android"]
            #expect(throws: CortaCLICommand.ParseError.self) { try CortaCLICommand.parse(args).get() }
        }
    }
}
