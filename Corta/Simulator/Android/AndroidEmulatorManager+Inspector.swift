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
    static func fetchInspectorState(udid: String) async -> SimulatorInspectorState {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else { return SimulatorInspectorState() }

        async let nightOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "cmd", "uimode", "night"],
            environment: sdk.environment,
            timeoutSeconds: 4)
        async let fontOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "get", "system", "font_scale"],
            environment: sdk.environment,
            timeoutSeconds: 4)
        async let contrastOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "get", "secure", "high_text_contrast_enabled"],
            environment: sdk.environment,
            timeoutSeconds: 4)
        async let animOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "get", "global", "animator_duration_scale"],
            environment: sdk.environment,
            timeoutSeconds: 4)

        var state = SimulatorInspectorState()
        if let out = await nightOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).lowercased()
            switch text.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "night mode: yes", "yes": state.appearance = .dark
            case "night mode: no", "no": state.appearance = .light
            default: break
            }
        }
        if let out = await fontOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let scale = Double(text), scale.isFinite, scale > 0 {
                state.contentSize = nearestContentSize(forFontScale: scale)
            }
        }
        if let out = await contrastOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text == "1" || text == "0" { state.increaseContrast = text == "1" }
        }
        if let out = await animOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let scale = Double(text), scale.isFinite, scale >= 0 {
                state.reduceMotion = (scale == 0)
            }
        }
        return state
    }

    private static func nearestContentSize(forFontScale scale: Double) -> SimulatorContentSize {
        contentSizeFontScales.min { abs($0.value - scale) < abs($1.value - scale) }?.key ?? .large
    }

    static func setAppearance(udid: String, appearance: SimulatorAppearance) async throws {
        try await runADBSetting(
            udid: udid,
            shellArgs: ["cmd", "uimode", "night", appearance == .dark ? "yes" : "no"],
            fallbackError: "Failed to set Android appearance.")
    }

    static func setContentSize(udid: String, size: SimulatorContentSize) async throws {
        let scale = contentSizeFontScales[size] ?? 1.0
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), scale)
        try await runADBSetting(
            udid: udid,
            shellArgs: ["settings", "put", "system", "font_scale", formatted],
            fallbackError: "Failed to set Android font scale.")
    }

    static func setIncreaseContrast(udid: String, enabled: Bool) async throws {
        try await runADBSetting(
            udid: udid,
            shellArgs: ["settings", "put", "secure", "high_text_contrast_enabled", enabled ? "1" : "0"],
            fallbackError: "Failed to update Android high contrast setting.")
    }

    static func setReduceMotion(udid: String, enabled: Bool) async throws {
        let value = enabled ? "0" : "1"
        try await setAnimationScales(udid: udid, value: value)
    }

    static func setSlowAnimations(udid: String, enabled: Bool) async throws {
        let value = enabled ? "5" : "1"
        try await setAnimationScales(udid: udid, value: value)
    }

    private static func setAnimationScales(udid: String, value: String) async throws {
        for key in ["animator_duration_scale", "transition_animation_scale", "window_animation_scale"] {
            try await runADBSetting(
                udid: udid,
                shellArgs: ["settings", "put", "global", key, value],
                fallbackError: "Failed to update Android animation scale.")
        }
    }

    static func setLocation(udid: String, latitude: Double, longitude: Double) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        if (try? await AndroidEmulatorControl.request(
            serial, "setGps", AndroidEmulatorMessages.gps(latitude, longitude))) != nil { return }
        try Task.checkCancellation()
        let args = ["-s", serial] + formatGeoFixCommand(latitude: latitude, longitude: longitude)
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: args,
            environment: sdk.environment,
            timeoutSeconds: 6)
        guard out.status == 0 else {
            throw processError(code: "ADB_LOCATION_FAILED", stderr: out.stderr,
                fallback: "Failed to set Android location.")
        }
    }

    static func clearLocation(udid: String) async throws {
        // Android emulator does not provide a native clear geo fix command;
        // callers simply reset the UI selector to "None".
    }
}
