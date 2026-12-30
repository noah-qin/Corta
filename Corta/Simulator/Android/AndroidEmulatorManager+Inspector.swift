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
    @concurrent static func fetchInspectorState(serial: String, publish: SimulatorInspectorField.Publish) async {
        guard let sdk = AndroidSDKLocator.locate() else { return }
        await SimulatorInspectorField.readAll(publish: publish) { field in
            let arguments: [String] = switch field {
            case .appearance: ["cmd", "uimode", "night"]
            case .contentSize: ["settings", "get", "system", "font_scale"]
            case .contrast: ["settings", "get", "secure", "high_text_contrast_enabled"]
            case .motion: ["settings", "list", "global"]
            }
            let output = try? await runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial, "shell"] + arguments,
                environment: sdk.environment, timeoutSeconds: 4)
            guard let output, output.status == 0 else { return SimulatorInspectorState() }
            let text = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return inspectorState(field, text: text)
        }
    }

    private static let animationKeys = [
        "animator_duration_scale", "transition_animation_scale", "window_animation_scale",
    ]

    static func inspectorState(_ field: SimulatorInspectorField, text: String) -> SimulatorInspectorState {
        var state = SimulatorInspectorState()
        switch field {
        case .appearance:
            switch text.lowercased() {
            case "night mode: yes", "yes": state.appearance = .dark
            case "night mode: no", "no": state.appearance = .light
            default: break
            }
        case .contentSize:
            if let scale = Double(text), scale.isFinite, scale > 0 {
                state.contentSize = nearestContentSize(forFontScale: scale)
            }
        case .contrast:
            if text == "1" || text == "0" { state.increaseContrast = text == "1" }
        case .motion:
            // Both controls replace all three settings. A mixed or incomplete
            // set must not appear to confirm either preset.
            var scales: [String: Double] = [:]
            for line in text.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, animationKeys.contains(String(parts[0])) else { continue }
                guard let value = Double(parts[1]), value.isFinite, value >= 0,
                    scales.updateValue(value, forKey: String(parts[0])) == nil else { return state }
            }
            guard scales.count == animationKeys.count, let scale = scales.values.first,
                scales.values.allSatisfy({ $0 == scale }) else { return state }
            state.reduceMotion = scale == 0
            state.slowAnimations = scale == 5
        }
        return state
    }

    private static func nearestContentSize(forFontScale scale: Double) -> SimulatorContentSize {
        contentSizeFontScales.min { abs($0.value - scale) < abs($1.value - scale) }?.key ?? .large
    }

    static func setAppearance(target: SimulatorActionTarget, appearance: SimulatorAppearance) async throws {
        try await runADBSetting(
            udid: target.udid, expectedSerial: target.androidSerial,
            shellArgs: ["cmd", "uimode", "night", appearance == .dark ? "yes" : "no"],
            fallbackError: "Failed to set Android appearance.")
    }

    static func setContentSize(target: SimulatorActionTarget, size: SimulatorContentSize) async throws {
        let scale = contentSizeFontScales[size] ?? 1.0
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), scale)
        try await runADBSetting(
            udid: target.udid, expectedSerial: target.androidSerial,
            shellArgs: ["settings", "put", "system", "font_scale", formatted],
            fallbackError: "Failed to set Android font scale.")
    }

    static func setIncreaseContrast(target: SimulatorActionTarget, enabled: Bool) async throws {
        try await runADBSetting(
            udid: target.udid, expectedSerial: target.androidSerial,
            shellArgs: ["settings", "put", "secure", "high_text_contrast_enabled", enabled ? "1" : "0"],
            fallbackError: "Failed to update Android high contrast setting.")
    }

    static func setReduceMotion(target: SimulatorActionTarget, enabled: Bool) async throws {
        let value = enabled ? "0" : "1"
        try await setAnimationScales(target: target, value: value)
    }

    static func setSlowAnimations(target: SimulatorActionTarget, enabled: Bool) async throws {
        let value = enabled ? "5" : "1"
        try await setAnimationScales(target: target, value: value)
    }

    private static func setAnimationScales(target: SimulatorActionTarget, value: String) async throws {
        for key in animationKeys {
            try await runADBSetting(
                udid: target.udid, expectedSerial: target.androidSerial,
                shellArgs: ["settings", "put", "global", key, value],
                fallbackError: "Failed to update Android animation scale.")
        }
    }

    static func setLocation(target: SimulatorActionTarget, latitude: Double, longitude: Double) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = target.androidSerial, cachedSerial(for: target.udid) == serial
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        if (try? await AndroidEmulatorControl.request(
            serial, "setGps", AndroidEmulatorMessages.gps(latitude, longitude))) != nil { return }
        try Task.checkCancellation()
        guard cachedSerial(for: target.udid) == serial else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "The selected emulator changed.")
        }
        let args = ["-s", serial] + formatGeoFixCommand(latitude: latitude, longitude: longitude)
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: args,
            environment: sdk.environment,
            timeoutSeconds: 6)
        let response = String(decoding: out.stdout, as: UTF8.self)
        guard out.status == 0, !response.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("KO:") })
        else {
            throw processError(code: "ADB_LOCATION_FAILED", stderr: out.stderr,
                fallback: "Failed to set Android location.")
        }
    }

    static func clearLocation(udid: String) async throws {
        // Android emulator does not provide a native clear geo fix command;
        // callers simply reset the UI selector to "None".
    }
}
