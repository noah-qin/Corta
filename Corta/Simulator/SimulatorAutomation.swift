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
import Vision

nonisolated enum SimulatorAutomation {
    static func input(
        _ text: String, udid: String, verify: @MainActor @Sendable () throws -> Void
    ) async throws {
        guard (1...4096).contains(text.utf8.count), !text.utf8.contains(0) else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "Expected 1 to 4096 bytes of text.")
        }
        try await verify()
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            guard let serial = await AndroidEmulatorManager.resolvedSerial(for: udid) else {
                throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Emulator unavailable.")
            }
            try await AndroidPasteQueue.shared.paste(text, serial: serial) {
                try verify()
                guard AndroidEmulatorManager.cachedSerial(for: udid) == serial else {
                    throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "The selected emulator changed.")
                }
            }
        } else {
            // Prefer the keyboard for short strings so common test inputs do
            // not change the clipboard or require paste permission.
            if text.utf8.count <= 64, let strokes = try? keyboardStrokes(text) {
                try await type(strokes, udid: udid)
                return
            }
            if let helper = accessibilityHelper {
                let result = try await runAccessibility(helper, udid: udid, input: Data(text.utf8))
                switch result.status {
                case 0: return
                case 2, 5, 6, 7: break // Unavailable before any edit.
                case 3: throw CortaIPCError(code: "NO_FOCUSED_FIELD",
                    message: "Focus an editable, non-secure field first.")
                default: throw CortaIPCError(code: "INPUT_UNVERIFIED",
                    message: "Check the field before retrying input.")
                }
            }
            if try await preparePaste(text, udid: udid) {
                try await SimulatorHIDBridge.shared.performKey(udid: udid, page: 7, usage: 25, modifiers: .command)
            } else {
                try await type(keyboardStrokes(text), udid: udid)
            }
        }
    }

    // adb shell joins arguments on the device. Keep the fallback to a
    // restricted alphabet, including input's own escape for a space.
    static func androidInputArgument(_ text: String) -> String? {
        guard (1...512).contains(text.utf8.count),
            text.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || [32, 43, 45, 46, 64, 95].contains($0) }) else { return nil }
        return "'\(text.replacingOccurrences(of: " ", with: "%s"))'"
    }

    private static func preparePaste(_ text: String, udid: String) async throws -> Bool {
        let copy = try await SimulatorCommand.run(
            "/usr/bin/xcrun", ["simctl", "pbcopy", udid], timeout: 8,
            timeoutCode: "PASTE_TIMEOUT", input: Data(text.utf8))
        guard copy.status == 0 else { return false }
        // Some runtimes accept pbcopy but leave the guest clipboard empty.
        // Never paste stale content into the focused field.
        let paste = try await SimulatorCommand.run(
            "/usr/bin/xcrun", ["simctl", "pbpaste", udid], timeout: 8, timeoutCode: "PASTE_TIMEOUT")
        return paste.status == 0 && paste.stdout == Data(text.utf8)
    }

    private static func type(_ strokes: [(UInt32, Bool)], udid: String) async throws {
        for stroke in strokes {
            try Task.checkCancellation()
            try await SimulatorHIDBridge.shared.performKey(
                udid: udid, page: 7, usage: stroke.0, modifiers: stroke.1 ? .shift : [])
        }
    }

    static func keyboardStrokes(_ text: String) throws -> [(UInt32, Bool)] {
        let plain = Array("abcdefghijklmnopqrstuvwxyz1234567890\n\u{0}\u{0}\t -=[]\\\u{0};'\u{60},./")
        let shifted = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ!@#$%^&*()\n\u{0}\u{0}\t _+{}|\u{0}:\"~<>?")
        guard text.count <= 512 else { throw unsupported }
        return try text.map { character in
            if let offset = plain.firstIndex(of: character) { return (UInt32(offset + 4), false) }
            if let offset = shifted.firstIndex(of: character) { return (UInt32(offset + 4), true) }
            throw CortaIPCError(code: "PASTE_UNAVAILABLE",
                                message: "Guest clipboard did not accept the requested text. No keys were sent.")
        }
    }

    static func key(_ key: String, udid: String) async throws {
        let codes: [String: (Int, UInt32)] = [
            "enter": (66, 40), "delete": (67, 42), "tab": (61, 43), "escape": (111, 41),
            "left": (21, 80), "right": (22, 79), "up": (19, 82), "down": (20, 81),
            "home": (3, 64), "back": (4, 0),
        ]
        guard let codes = codes[key] else { throw CortaIPCError(code: "INVALID_PARAMS", message: "Unknown key.") }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            guard let serial = await AndroidEmulatorManager.resolvedSerial(for: udid) else {
                throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Emulator unavailable.")
            }
            try await AndroidEmulatorManager.runADBInput(serial: serial, ["keyevent", String(codes.0)])
        } else {
            guard key != "back" else { throw unsupported }
            try await SimulatorHIDBridge.shared.performKey(udid: udid, page: key == "home" ? 12 : 7, usage: codes.1)
        }
    }

    static let unsupported = CortaIPCError(code: "UNSUPPORTED", message: "Operation unavailable on this platform.")

    static var accessibilityHelper: URL? {
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let helper = folder.appendingPathComponent("corta-sim-ax")
        return FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil
    }

    static var helperEnvironment: [String: String] {
        ProcessInfo.processInfo.environment.filter {
            ["HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL", "DEVELOPER_DIR"].contains($0.key)
        }
    }

    @concurrent private static func runAccessibility(
        _ helper: URL, udid: String, input: Data
    ) async throws -> SimulatorCommand.Output {
        let panel = try await SimulatorIntegratedPanel.confirmed(udid: udid)
        let developer = SimulatorHIDBridge.resolveDeveloperDirectory()
        return try await SimulatorCommand.run(helper.path, [udid, developer, "insert", String(panel.id)],
            environment: helperEnvironment, timeout: 13, timeoutCode: "AX_TIMEOUT", input: input)
    }

    private struct NativeElement: Decodable {
        let text, role, identifier: String
        let bounds: [Double]
        let depth: Int
    }

    static func nativeElements(_ data: Data, size: CGSize) throws -> [CortaIPCElement] {
        guard data.count <= 2_097_152, size.width.isFinite, size.height.isFinite,
              (1...8192).contains(size.width), (1...8192).contains(size.height) else { throw unsupported }
        let items = try JSONDecoder().decode([NativeElement].self, from: data)
        guard !items.isEmpty, items.count <= 400 else { throw unsupported }
        return try items.map { item in
            let b = item.bounds
            guard b.count == 4, b.allSatisfy({ (0...1).contains($0) }),
                b[2] > b[0], b[3] > b[1], (0..<32).contains(item.depth) else { throw unsupported }
            let pixels = b.enumerated().map { index, value in
                Int((value * (index.isMultiple(of: 2) ? size.width : size.height)).rounded())
            }
            return CortaIPCElement(text: item.text, identifier: item.identifier.isEmpty ? nil : item.identifier,
                                   role: item.role, bounds: pixels, depth: item.depth)
        }
    }

    /// A launch can expose a temporary empty hierarchy. Only retry reads.
    /// Replaying text insertion could duplicate edits.
    private static func readHierarchy(_ helper: URL, udid: String, sizeHint: CGSize?) async throws
        -> [CortaIPCElement]? {
        for attempt in 0...1 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(300)) }
            try Task.checkCancellation()
            guard let panel = try? await SimulatorIntegratedPanel.confirmed(udid: udid),
                  let data = try? await SimulatorAccessibilityPool.shared.read(helper, udid: udid, display: panel.id)
            else { continue }
            let size: CGSize
            if let known = panel.visibleSize ?? sizeHint {
                size = known
            } else {
                size = try await visibleSize(panel, udid: udid)
            }
            if let items = try? nativeElements(data, size: size) { return items }
        }
        return nil
    }

    @concurrent static func inspect(udid: String, sizeHint: CGSize?, requiresID: Bool) async throws
        -> (source: String, elements: [CortaIPCElement]) {
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            guard let sdk = AndroidSDKLocator.locate(),
                  let serial = await AndroidEmulatorManager.resolvedSerial(for: udid)
            else { throw unsupported }
            let result = try await AndroidEmulatorManager.runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial, "exec-out", "uiautomator", "dump", "/dev/tty"],
                environment: sdk.environment, timeoutSeconds: 12)
            guard result.status == 0 else { throw unsupported }
            return ("uiautomator", try AndroidHierarchy.parse(result.stdout))
        }
        if SimulatorTestRunner.enabled(udid),
           let hierarchy = try? await SimulatorTestRunner.shared.hierarchy(udid: udid),
           !hierarchy.isEmpty {
            let size: CGSize
            if let sizeHint {
                size = sizeHint
            } else {
                size = try await screenSize(udid: udid)
            }
            if let items = try? nativeElements(hierarchy, size: size) { return ("xcui", items) }
        }
        try Task.checkCancellation()
        if let helper = accessibilityHelper,
            let items = try await readHierarchy(helper, udid: udid, sizeHint: sizeHint) {
            return ("accessibility", items)
        }
        try Task.checkCancellation()
        guard !requiresID else {
            throw CortaIPCError(code: "ACCESSIBILITY_UNAVAILABLE",
                message: "Native iOS identifiers are unavailable. Retry or use --text.")
        }
        let png = try await SimctlManager.screenPNG(udid: udid)
        let size = try SimulatorTempStorage.dimensions(png)
        var request = RecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"].map { Locale.Language(identifier: $0) }
        request.usesLanguageCorrection = false
        let observations = try await request.perform(on: png)
        try Task.checkCancellation()
        let items: [CortaIPCElement] = observations.prefix(300).compactMap { item in
            guard let candidate = item.topCandidates(1).first else { return nil }
            let box = item.boundingBox.cgRect
            let w = CGFloat(size.width), h = CGFloat(size.height)
            return CortaIPCElement(text: String(candidate.string.prefix(256)), bounds: [
                Int(w * box.minX), Int(h * (1 - box.maxY)), Int(w * box.maxX), Int(h * (1 - box.minY)),
            ])
        }
        return ("ocr", items)
    }

    static func screenSize(udid: String, canCapture: Bool = true) async throws -> CGSize {
        let android = AndroidEmulatorManager.isAndroidUDID(udid)
        if android, let serial = await AndroidEmulatorManager.resolvedSerial(for: udid),
            let size = await AndroidEmulatorManager.windowSize(serial: serial) { return size }
        // Gesture input can use known dimensions without permission to
        // inspect the screen. Reading a PNG is itself a capture.
        try Task.checkCancellation()
        guard canCapture else {
            throw CortaIPCError(code: "PERMISSION_DENIED",
                message: "Screen access is required to determine this device's dimensions.")
        }
        if android {
            let size = try SimulatorTempStorage.dimensions(await AndroidEmulatorManager.screenPNG(udid: udid))
            return CGSize(width: size.width, height: size.height)
        }
        let panel = try await SimulatorIntegratedPanel.confirmed(udid: udid)
        return try await visibleSize(panel, udid: udid)
    }

    static func visibleSize(_ panel: SimulatorIntegratedPanel, udid: String) async throws -> CGSize {
        if let size = panel.visibleSize { return size }
        let png = try await SimctlManager.screenPNG(udid: udid, displayID: panel.id, mask: .ignored)
        let size = try SimulatorTempStorage.dimensions(png)
        return CGSize(width: size.width, height: size.height)
    }

    static func currentSize(_ report: String) -> CGSize? {
        // dumpsys can list an auxiliary display first.
        let displays = report.matches(of: /\bmDisplayId=(\d+)\b/)
        var active = report
        if !displays.isEmpty {
            guard let primary = displays.first(where: { $0.1 == "0" }) else { return nil }
            let start = primary.range.upperBound
            let end = displays.first(where: { $0.range.lowerBound >= start })?.range.lowerBound ?? report.endIndex
            active = String(report[start..<end])
        }
        guard let range = active.range(of: #"\bcur=\d{1,4}x\d{1,4}\b"#, options: .regularExpression) else { return nil }
        let dims = active[range].dropFirst(4).split(separator: "x").compactMap { Int($0) }
        guard dims.count == 2, dims.allSatisfy({ (1...8192).contains($0) }) else { return nil }
        return CGSize(width: dims[0], height: dims[1])
    }
}

nonisolated final class AndroidHierarchy: NSObject, XMLParserDelegate {
    private var items: [CortaIPCElement] = []
    private var depth = 0
    private var hiddenAt: Int?

    static func parse(_ data: Data) throws -> [CortaIPCElement] {
        let invalid = CortaIPCError(code: "INSPECTION_FAILED", message: "No valid Android accessibility hierarchy.")
        guard data.count <= 4 * 1024 * 1024,
            let start = data.range(of: Data("<hierarchy".utf8)),
            let end = data.range(of: Data("</hierarchy>".utf8)), end.lowerBound > start.lowerBound,
            data.range(of: Data("<!".utf8)) == nil else { throw invalid }
        let parser = XMLParser(data: data.subdata(in: start.lowerBound..<end.upperBound))
        parser.shouldResolveExternalEntities = false
        let delegate = AndroidHierarchy()
        parser.delegate = delegate
        guard parser.parse() else { throw invalid }
        return delegate.items
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attrs: [String: String]) {
        guard name == "node" else { return }
        depth += 1
        if depth > 128 { parser.abortParsing(); return }
        guard hiddenAt == nil, items.count < 400 else { return }
        if attrs["password"] == "true" { hiddenAt = depth; return }
        let bounds = (attrs["bounds"] ?? "").split { "[],".contains($0) }.compactMap { Int($0) }
        guard bounds.count == 4 else { return }
        let text = [attrs["text"],
            attrs["content-desc"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        items.append(CortaIPCElement(text: String(text.prefix(256)),
            identifier: attrs["resource-id"].map { String($0.prefix(160)) },
                                     role: attrs["class"].map { String($0.prefix(100)) }, bounds: bounds, depth: depth))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "node" else { return }
        if hiddenAt == depth { hiddenAt = nil }
        depth -= 1
    }
}
