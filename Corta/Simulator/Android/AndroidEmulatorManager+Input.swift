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
import CortaIPC
import Darwin
import Foundation
import ImageIO
import os
import Synchronization

nonisolated extension AndroidEmulatorManager {
    // MARK: - Screenshots, preview, & video recording

    static func captureScreenshot(
        udid: String, outputPath: String?
    ) async throws -> SimulatorTempStorage.Screenshot {
        let png = try await screenPNG(udid: udid)
        return try SimulatorTempStorage.saveScreenshot(png, outputPath: outputPath)
    }

    static func capturePreviewImage(udid: String) async throws -> NSImage? {
        let png = try await screenPNG(udid: udid, preview: true)
        _ = try SimulatorTempStorage.dimensions(png)
        return NSImage(data: png)
    }

    static func screenPNG(udid: String, preview: Bool = false) async throws -> Data {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        // The emulator streams the physical panel, which can stay portrait
        // when Android is locked to landscape. Only the device preview uses
        // that orientation. Exports and automation follow the guest display.
        if preview, metadata(for: udid)?.hasCoverDisplay != true, cachedGeometry(for: udid)?.displayID == nil,
            let png = try? await AndroidEmulatorControl.screenshot(serial),
            (try? SimulatorTempStorage.dimensions(png)) != nil { return png }
        try Task.checkCancellation()
        let id = try await captureDisplayID(udid: udid, serial: serial)
        let selector = id.map { ["-d", String($0)] } ?? []
        let output = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "exec-out", "screencap", "-p"] + selector,
            environment: sdk.environment,
            timeoutSeconds: 15)
        guard output.status == 0, !output.stdout.isEmpty else {
            throw processError(code: "ADB_SCREENSHOT_FAILED", stderr: output.stderr,
                fallback: "Failed to capture Android screenshot.")
        }
        return output.stdout
    }

    // MARK: - Touch, swipe, hardware keys, & keyboard

    private typealias GestureStart = (point: CGPoint, time: ContinuousClock.Instant)
    private static let gestureStart = Mutex<[String: GestureStart]>([:])

    /// The sidebar supplies a point in visible orientation. Only gRPC needs panel coordinates.
    static func enqueueTouch(
        udid: String,
        normalizedPoint: CGPoint,
        phase: SimulatorHIDBridge.TouchPhase,
        display: AndroidEmulatorMessages.Display = .init()
    ) {
        guard let serial = cachedSerial(for: udid) else { return }
        let start = gestureStart.withLock { starts -> GestureStart? in
            if phase == .began { starts[serial] = (normalizedPoint, .now) }
            return phase == .ended ? starts.removeValue(forKey: serial) : nil
        }
        let pixel = display.pixel(normalizedPoint, udid: udid)
        var fallback: (@Sendable () -> Void)?
        if phase == .ended, let start {
            fallback = { sendAsShellGesture(udid: udid, from: start, to: normalizedPoint) }
        }
        AndroidEmulatorInput.shared.send(
            serial: serial,
            .touch(x: pixel.x, y: pixel.y, pressed: phase != .ended, isDrag: phase == .moved),
            onUnavailable: fallback)
    }

    static func panelSize(for udid: String) -> CGSize {
        if let panel = cachedGeometry(for: udid)?.activePanel { return panel }
        return primaryPanelSize(for: udid)
    }

    static func primaryPanelSize(for udid: String) -> CGSize {
        if let meta = metadata(for: udid), meta.lcdWidth > 0, meta.lcdHeight > 0 {
            return CGSize(width: meta.lcdWidth, height: meta.lcdHeight)
        }
        return CGSize(width: 1080, height: 2400)
    }

    static func panelPixel(_ normalized: CGPoint, size: CGSize) -> (x: Int, y: Int) {
        let x = Int((min(max(normalized.x, 0), 1) * size.width).rounded())
        let y = Int((min(max(normalized.y, 0), 1) * size.height).rounded())
        return (min(x, max(0, Int(size.width) - 1)), min(y, max(0, Int(size.height) - 1)))
    }

    /// Without the emulator's control service a drag can only be replayed
    /// through `input` once it ends.
    private static func sendAsShellGesture(
        udid: String,
        from start: (point: CGPoint, time: ContinuousClock.Instant),
        to end: CGPoint
    ) {
        let held = start.time.duration(to: .now)
        Task {
            if hypot(end.x - start.point.x, end.y - start.point.y) < 0.025 {
                try? await tap(udid: udid, normalizedPoint: end)
            } else {
                let seconds = Double(held.components.seconds)
                    + Double(held.components.attoseconds) / 1e18
                try? await swipe(
                    udid: udid, from: start.point, to: end,
                    duration: min(max(seconds, 0.12), 1.5))
            }
        }
    }

    static func tap(udid: String, normalizedPoint: CGPoint, screenSize: CGSize? = nil) async throws {
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let size = try await resolveDisplayPixelSize(serial: serial, udid: udid, hint: screenSize)
        let (pixelX, pixelY) = panelPixel(normalizedPoint, size: size)
        try await runADBInput(serial: serial, ["tap", "\(pixelX)", "\(pixelY)"])
    }

    static func swipe(
        udid: String,
        from: CGPoint,
        to: CGPoint,
        duration: Double = 0.28,
        screenSize: CGSize? = nil
    ) async throws {
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let size = try await resolveDisplayPixelSize(serial: serial, udid: udid, hint: screenSize)
        guard duration.isFinite, (0.05...5).contains(duration) else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "Swipe duration must be 0.05...5 seconds.")
        }
        let (x1, y1) = panelPixel(from, size: size)
        let (endX, endY) = panelPixel(to, size: size)
        let milliseconds = Int((duration * 1000).rounded())
        try await runADBInput(serial: serial, ["swipe", "\(x1)", "\(y1)", "\(endX)", "\(endY)", "\(milliseconds)"])
    }

    /// The emulator's wheel RPC silently drops events on touch-only AVDs.
    /// Keep the stream for rotary encoders, mice and unrecognized images.
    static func useShellWheel(help: String, devices: String) -> Bool {
        guard help.contains("mouse"), help.contains("scroll <x> <y>"), help.contains("--axis"),
            help.contains("VSCROLL"), help.contains("HSCROLL")
        else { return false }
        let sources = devices.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { $0.hasPrefix("Sources:") }
        return sources.contains { $0.contains("TOUCHSCREEN") }
            && !sources.contains { $0.contains("MOUSE") || $0.contains("ROTARY") }
    }

    static func useShellWheel(serial: String) async throws -> Bool {
        guard let sdk = AndroidSDKLocator.locate() else { return false }
        func read(_ command: [String]) async throws -> String {
            let result = try await runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial, "shell"] + command,
                environment: sdk.environment, timeoutSeconds: 3)
            return result.status == 0 ? String(decoding: result.stdout, as: UTF8.self) : ""
        }
        let help = try await read(["input", "help"])
        guard help.contains("scroll <x> <y>") else { return false }
        let devices = try await read(["dumpsys", "input"])
        return useShellWheel(help: help, devices: devices)
    }

    static func runADBInput(serial: String, _ arguments: [String]) async throws {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        let output = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "input"] + arguments,
            environment: sdk.environment,
            timeoutSeconds: 10)
        guard output.status == 0 else {
            throw processError(
                code: "ADB_INPUT_FAILED", stderr: output.stderr, fallback: "Failed to send Android input.")
        }
    }

    /// A button on the device or its navigation bar. `key` is the W3C name the
    /// emulator takes; `keyCode` serves the `adb` fallback.
    enum HardwareKey: CaseIterable, Sendable {
        case power, volumeUp, volumeDown, back, home, overview

        var key: String {
            switch self {
            case .power: "Power"
            case .volumeUp: "AudioVolumeUp"
            case .volumeDown: "AudioVolumeDown"
            case .back: "GoBack"
            case .home: "GoHome"
            case .overview: "AppSwitch"
            }
        }

        var keyCode: Int {
            switch self {
            case .power: 26
            case .volumeUp: 24
            case .volumeDown: 25
            case .back: 4
            case .home: 3
            case .overview: 187
            }
        }
    }

    /// Sends a press, or one half of it so a held button long-presses.
    static func press(
        udid: String, _ button: HardwareKey,
        action: AndroidEmulatorMessages.KeyAction = .press
    ) {
        sendKey(
            udid: udid, key: button.key, action: action,
            fallbackKeyCode: action == .down ? nil : button.keyCode)
    }

    private static func sendKey(
        udid: String, key: String, action: AndroidEmulatorMessages.KeyAction,
        fallbackKeyCode: Int?
    ) {
        dispatch(udid: udid, .key(key, action)) { serial in
            guard let fallbackKeyCode else { return }
            Task { try? await runADBInput(serial: serial, ["keyevent", "\(fallbackKeyCode)"]) }
        }
    }

    private static func dispatch(
        udid: String, _ event: AndroidEmulatorInput.Event,
        onUnavailable: @escaping @Sendable (String) -> Void
    ) {
        if let serial = cachedSerial(for: udid) {
            AndroidEmulatorInput.shared.send(serial: serial, event) { onUnavailable(serial) }
            return
        }
        Task {
            guard let serial = await resolvedSerial(for: udid) else { return }
            AndroidEmulatorInput.shared.send(serial: serial, event) { onUnavailable(serial) }
        }
    }

    static func supportsKeyDuration(_ help: String) -> Bool {
        help.split(whereSeparator: \.isNewline).contains { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("keyevent ") && line.contains("--duration ")
        }
    }

    /// Probe before the first Return, never by trying a press and replaying it.
    static func supportsKeyDuration(serial: String) async -> Bool {
        guard let sdk = AndroidSDKLocator.locate(),
            let output = try? await runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial, "shell", "input", "help"],
                environment: sdk.environment, timeoutSeconds: 2),
            output.status == 0 else { return false }
        return supportsKeyDuration(String(decoding: output.stdout + output.stderr, as: UTF8.self))
    }

    enum CapturedKey: Equatable, Sendable {
        case chord([AndroidEmulatorInput.Event])
        case stroke(AndroidEmulatorInput.Event?, adb: [String])

        var adb: [String]? {
            switch self {
            case .stroke(_, let command): return command
            case .chord(let events):
                var command = ["keycombination"]
                for case .key(let name, let action) in events where action != .up {
                    guard let code = Self.androidCode(name) else { return nil }
                    command.append(String(code))
                }
                return command
            }
        }

        private static func androidCode(_ key: String) -> Int? {
            if key == "Control" { return 113 }
            if key == "Shift" { return 59 }
            if let special = SimulatorEditingKey.allCases.first(where: { $0.android.key == key }) {
                return special.android.keyCode
            }
            guard key.utf8.count == 1, let byte = key.utf8.first else { return nil }
            switch byte {
            case 97...122: return 29 + Int(byte) - 97 // KEYCODE_A to KEYCODE_Z
            case 48...57: return 7 + Int(byte) - 48 // KEYCODE_0 to KEYCODE_9
            case 32: return 62
            default: return nil
            }
        }

        func send(serial: String, verify: @MainActor @Sendable () throws -> Void) async throws {
            try Task.checkCancellation()
            try await verify()
            let events: [AndroidEmulatorInput.Event]
            switch self {
            case .chord(let chord): events = chord
            case .stroke(let event, _): events = [event].compactMap { $0 }
            }
            let accepted = try await AndroidEmulatorInput.shared.submit(serial: serial, events: events)
            if !accepted {
                try Task.checkCancellation()
                try await verify()
                guard let adb else {
                    throw CortaIPCError(code: "INPUT_UNAVAILABLE", message: "Android key combination unavailable.")
                }
                try await AndroidEmulatorManager.runADBInput(serial: serial, adb)
            }
            // Injection can finish before the IME applies its edit. Keep
            // successive text and control events out of the same IME batch.
            try await Task.sleep(for: .milliseconds(35))
        }
    }

    static func capturedKey(
        keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags,
        unmodified: String? = nil, holdEnter: Bool = false
    ) -> CapturedKey? {
        let key = SimulatorEditingKey(rawValue: keyCode)
        if let chord = keyChord(key: key?.android.key ?? unmodified, modifiers: modifiers, special: key != nil) {
            return .chord(chord)
        }
        if let key {
            // The emulator can consume Escape. An immediate Enter key-up
            // can overtake key-down between the IME and the activity.
            // Send one Android input command with a short dwell if supported.
            let hold = key.isEnter && holdEnter ? ["--duration", "40"] : []
            let command = ["keyevent"] + hold + [String(key.android.keyCode)]
            if key == .escape || key.isEnter { return .stroke(nil, adb: command) }
            return .stroke(.key(key.android.key, .press), adb: command)
        }
        guard !modifiers.contains(.command), !modifiers.contains(.control),
            let characters
        else { return nil }
        let text = printableASCII(characters)
        guard !text.isEmpty else { return nil }
        // ADB runs on the guest shell. Quote it and spell spaces the way
        // input expects, even for a single printable character.
        let escaped = text
            .replacingOccurrences(of: "'", with: "'\\''")
            .replacingOccurrences(of: " ", with: "%s")
        return .stroke(.text(text), adb: ["text", "'\(escaped)'"])
    }

    /// Send a complete chord as one ordered batch. No host modifier is
    /// left down if capture ends before the Mac sends a flagsChanged event.
    static func keyChord(
        key: String?, modifiers: NSEvent.ModifierFlags, special: Bool
    ) -> [AndroidEmulatorInput.Event]? {
        guard modifiers.isDisjoint(with: [.command, .option]), let key,
              special || (key.utf8.count == 1 && !printableASCII(key).isEmpty),
              modifiers.contains(.control) || (special && modifiers.contains(.shift)) else { return nil }
        var held: [String] = []
        if modifiers.contains(.control) { held.append("Control") }
        if modifiers.contains(.shift) { held.append("Shift") }
        var events: [AndroidEmulatorInput.Event] = held.map { .key($0, .down) }
        events.append(.key(special ? key : key.lowercased(), .press))
        events += held.reversed().map { .key($0, .up) }
        return events
    }

    static func printableASCII(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { (0x20...0x7E).contains($0.value) }))
    }

    /// ADB gestures are in current window coordinates. The LCD or wm size can
    /// stay portrait across rotations, and caching it can send touches offscreen.
    static func resolveDisplayPixelSize(serial: String, udid: String, hint: CGSize?) async throws -> CGSize {
        if let hint, hint.width.isFinite, hint.height.isFinite,
           (1...8192).contains(hint.width), (1...8192).contains(hint.height) { return hint }
        guard let size = await windowSize(serial: serial), cachedSerial(for: udid) == serial else {
            throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Waiting for the active Android display.")
        }
        return size
    }

    static func windowSize(serial: String) async -> CGSize? {
        guard let sdk = AndroidSDKLocator.locate(),
              let output = try? await runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial, "shell", "dumpsys", "window", "displays"],
                environment: sdk.environment, timeoutSeconds: 4),
              output.status == 0, !Task.isCancelled else { return nil }
        return SimulatorAutomation.currentSize(String(decoding: output.stdout, as: UTF8.self))
    }
}
