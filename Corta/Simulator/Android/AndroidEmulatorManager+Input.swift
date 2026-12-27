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

    static func captureScreenshotToDesktop(udid: String) async throws -> String {
        try await captureScreenshot(udid: udid, outputPath: uniqueDesktopURL(extension: "png").path).path
    }

    static func capturePreviewImage(udid: String) async throws -> NSImage? {
        let png = try await screenPNG(udid: udid)
        _ = try SimulatorTempStorage.dimensions(png)
        return NSImage(data: png)
    }

    static func screenPNG(udid: String) async throws -> Data {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        if metadata(for: udid)?.hasCoverDisplay != true,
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

    /// A touch from the sidebar, in the panel's natural orientation.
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
            let size = panelSize(for: udid)
            if hypot(end.x - start.point.x, end.y - start.point.y) < 0.025 {
                try? await tap(udid: udid, normalizedPoint: end, screenSize: size)
            } else {
                let seconds = Double(held.components.seconds)
                    + Double(held.components.attoseconds) / 1e18
                try? await swipe(
                    udid: udid, from: start.point, to: end,
                    duration: min(max(seconds, 0.12), 1.5), screenSize: size)
            }
        }
    }

    static func tap(udid: String, normalizedPoint: CGPoint, screenSize: CGSize? = nil) async throws {
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let size = await resolveDisplayPixelSize(serial: serial, udid: udid, hint: screenSize)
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
        let size = await resolveDisplayPixelSize(serial: serial, udid: udid, hint: screenSize)
        guard duration.isFinite, (0.05...5).contains(duration) else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "Swipe duration must be 0.05...5 seconds.")
        }
        let (x1, y1) = panelPixel(from, size: size)
        let (endX, endY) = panelPixel(to, size: size)
        let milliseconds = Int((duration * 1000).rounded())
        try await runADBInput(serial: serial, ["swipe", "\(x1)", "\(y1)", "\(endX)", "\(endY)", "\(milliseconds)"])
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

    static func sendMacKeyEvent(
        udid: String, keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags,
        unmodified: String? = nil
    ) {
        let special: (key: String, keyCode: Int)? = switch keyCode {
        case 36, 76: ("Enter", 66)
        case 51: ("Backspace", 67)
        case 117: ("Delete", 112)
        case 48: ("Tab", 61)
        case 53: ("Escape", 111)
        case 126: ("ArrowUp", 19)
        case 125: ("ArrowDown", 20)
        case 123: ("ArrowLeft", 21)
        case 124: ("ArrowRight", 22)
        default: nil
        }

        if let chord = keyChord(key: special?.key ?? unmodified, modifiers: modifiers, special: special != nil) {
            if let serial = cachedSerial(for: udid) {
                AndroidEmulatorInput.shared.send(serial: serial, chord)
            }
            return
        }
        if let special {
            sendKey(udid: udid, key: special.key, action: .press, fallbackKeyCode: special.keyCode)
            return
        }
        guard !modifiers.contains(.command), !modifiers.contains(.control),
            let characters
        else { return }
        let text = printableASCII(characters)
        guard !text.isEmpty else { return }
        dispatch(udid: udid, .text(text)) { serial in
            // `input text` runs in the device's shell: quote it, and spell
            // spaces the way `input` expects.
            let escaped = text
                .replacingOccurrences(of: "'", with: "'\\''")
                .replacingOccurrences(of: " ", with: "%s")
            Task { try? await runADBInput(serial: serial, ["text", "'\(escaped)'"]) }
        }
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

    static func resolveDisplayPixelSize(serial: String, udid: String, hint: CGSize?) async -> CGSize {
        if let hint, hint.width >= 100, hint.height >= 100 {
            return hint
        }
        if metadata(for: udid)?.hasCoverDisplay == true,
            let panel = await displayGeometry(for: udid, serial: serial)?.activePanel { return panel }
        if let cached = screenSizeBySerialCache.withLock({ $0[serial] }) {
            return cached
        }
        if let sdk = AndroidSDKLocator.locate(),
            let out = try? await runProcess(
                executable: sdk.adbPath,
                arguments: ["-s", serial, "shell", "wm", "size"],
                environment: sdk.environment,
                timeoutSeconds: 4),
            out.status == 0
        {
            let text = String(decoding: out.stdout, as: UTF8.self)
            let targetLine = text.split(whereSeparator: \.isNewline)
                .map { String($0) }
                .last(where: { $0.contains("size:") }) ?? text
            if let range = targetLine.range(of: #"\d+x\d+"#, options: .regularExpression) {
                let parts = targetLine[range].split(separator: "x").compactMap { Double($0) }
                if parts.count == 2, parts[0] > 0, parts[1] > 0 {
                    let size = CGSize(width: parts[0], height: parts[1])
                    screenSizeBySerialCache.withLock { $0[serial] = size }
                    return size
                }
            }
        }
        return primaryPanelSize(for: udid)
    }
}
