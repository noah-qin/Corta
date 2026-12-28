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
import OSLog

/// Every `CORTA_*` switch the app reads from its launch environment, and
/// the only place that reads one (`docs/TESTING.md`, "Environment
/// switches").
///
/// They are measurement and staging seams, deliberately not config keys
/// (D10): nobody should tune them, and a launch that sets none behaves as
/// shipped. Each accessor is pure over the environment it is given, so a
/// test passes a dictionary instead of changing the process (D13).
/// `ChildEnvironment` strips the `CORTA_` prefix, so none reaches a shell.
nonisolated enum DiagnosticsEnvironment {
    /// The variable names, for documentation and the stripping test.
    enum Switch: String, CaseIterable {
        case mainStall = "CORTA_MAIN_STALL"
        case frameDriver = "CORTA_FRAME_DRIVER"
        case frameLatency = "CORTA_FRAME_LATENCY"
        case maxDrawables = "CORTA_MAX_DRAWABLES"
        case xcuiDevice = "CORTA_XCUI_DEVICE"
        case xcuiBundle = "CORTA_XCUI_BUNDLE"
        case simulatorMetrics = "CORTA_SIMULATOR_METRICS"
        case renderMetrics = "CORTA_RENDER_METRICS"
        case renderMetricsFrames = "CORTA_RENDER_METRICS_FRAMES"
        case renderMetricsKeystrokes = "CORTA_RENDER_METRICS_KEYSTROKES"
        case restoreWindows = "CORTA_RESTORE_WINDOWS"
        case sftpSSH = "CORTA_SFTP_SSH"
        case stageDirectory = "CORTA_STAGE_DIR"
        case directFullScreen = "CORTA_DIRECT_FULLSCREEN"
        case accessibilityTrace = "CORTA_ACCESSIBILITY_TRACE"

        /// Whether a Release build reads it. Program substitution and deliberate main-thread stalls are
        /// withheld; the remaining switches measure or stage a build.
        var isHonouredInRelease: Bool { self != .sftpSSH && self != .mainStall }
    }

    typealias Environment = [String: String]

    private static func value(_ name: Switch, in environment: Environment) -> String? {
        environment[name.rawValue]
    }

    static func xcuiDevice(in environment: Environment = ProcessInfo.processInfo.environment) -> UUID? {
        value(.xcuiDevice, in: environment).flatMap(UUID.init(uuidString:))
    }

    static func xcuiBundle(in environment: Environment = ProcessInfo.processInfo.environment) -> String? {
        guard let bundle = value(.xcuiBundle, in: environment),
              !bundle.isEmpty, bundle.utf8.count <= 255 else { return nil }
        return bundle
    }

    static func simulatorMetrics(in environment: Environment = ProcessInfo.processInfo.environment) -> Bool {
        value(.simulatorMetrics, in: environment) == "1"
    }

    /// Routine accessibility queries are noisy even in Xcode's debugger.
    /// Enable their trace explicitly for a VoiceOver investigation.
    static func accessibilityTrace(in environment: Environment = ProcessInfo.processInfo.environment) -> Bool {
        value(.accessibilityTrace, in: environment) == "1"
    }

    struct MainStall: Equatable, Sendable {
        var milliseconds: Double
        var periodMilliseconds: Double
    }
    static func mainStall(
        in environment: Environment = ProcessInfo.processInfo.environment,
        enabled: Bool = DiagnosticsEnvironment.supportsStallInjection
    ) -> MainStall? {
        guard enabled, let raw = value(.mainStall, in: environment) else { return nil }
        let parts = raw.split(separator: "/")
        guard parts.count == 2, let stallMilliseconds = Double(parts[0]), let period = Double(parts[1]),
            stallMilliseconds.isFinite, period.isFinite, stallMilliseconds > 0, stallMilliseconds <= 1000,
            period > stallMilliseconds
        else { return nil }
        return MainStall(milliseconds: stallMilliseconds, periodMilliseconds: period)
    }

    /// What a full-screen window with one pane changes for direct
    /// presentation (#285). Unset, `DirectFullScreen.shipped`; `0` turns it
    /// off, in every build, for an A/B. In Debug / Benchmark, `1` or a
    /// comma-separated subset of `toolbar,mask,overlays,colorspace,present`
    /// picks the changes, so a Metal System Trace can re-check each one;
    /// unknown names are ignored.
    static func directFullScreen(
        in environment: Environment = ProcessInfo.processInfo.environment,
        experimental: Bool = DiagnosticsEnvironment.supportsStallInjection
    ) -> DirectFullScreen {
        guard let raw = value(.directFullScreen, in: environment) else { return .shipped }
        if raw == "0" { return [] }
        guard experimental else { return .shipped }
        if raw == "1" { return .all }
        return raw.split(separator: ",").reduce(into: DirectFullScreen()) { set, name in
            if let blocker = DirectFullScreen(name: name.trimmingCharacters(in: .whitespaces)) {
                set.insert(blocker)
            }
        }
    }

    /// How a pane paces and presents frames. `ondemand`, the default since
    /// #337, presents an echo on the next refresh; `displaylink`, the
    /// `CAMetalDisplayLink` driver it replaced, stays for an A/B
    /// (`PERFORMANCE.md` §5.7).
    enum FrameDriver: String, CaseIterable {
        case displaylink
        case ondemand
    }

    /// `CORTA_FRAME_DRIVER=displaylink|ondemand`. Unset or unknown, the
    /// default `ondemand`. All builds.
    static func frameDriver(in environment: Environment = ProcessInfo.processInfo.environment) -> FrameDriver {
        value(.frameDriver, in: environment).flatMap(FrameDriver.init(rawValue:)) ?? .ondemand
    }

    /// `CORTA_FRAME_LATENCY=<n>`, n ≥ 1: the display link's
    /// `preferredFrameLatency`. Unset, the link keeps its default of 2
    /// (`PERFORMANCE.md` §5.7). All builds.
    static func frameLatency(in environment: Environment = ProcessInfo.processInfo.environment)
        -> Float?
    {
        guard let raw = value(.frameLatency, in: environment), let latency = Float(raw),
            latency >= 1
        else { return nil }
        return latency
    }

    /// `CORTA_MAX_DRAWABLES=2|3`: the Metal layer's `maximumDrawableCount`,
    /// for a double-buffering A/B as two launches of one binary. Unset, the
    /// default 3. All builds.
    static func maxDrawables(in environment: Environment = ProcessInfo.processInfo.environment)
        -> Int?
    {
        guard let raw = value(.maxDrawables, in: environment), let count = Int(raw),
            (2...3).contains(count)
        else { return nil }
        return count
    }

    /// `CORTA_RENDER_METRICS`, any value: `RenderMetrics` records frame
    /// timings and logs percentile summaries. All builds — a Release
    /// figure is the one quoted.
    static func isRenderMetricsEnabled(
        in environment: Environment = ProcessInfo.processInfo.environment
    ) -> Bool {
        value(.renderMetrics, in: environment) != nil
    }

    /// `CORTA_RENDER_METRICS=<absolute path>`: also append each summary line
    /// to that file, for a runner that cannot read the unified log. A
    /// relative value only enables the metrics. All builds.
    static func renderMetricsFile(
        in environment: Environment = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let raw = value(.renderMetrics, in: environment), raw.hasPrefix("/") else {
            return nil
        }
        return URL(fileURLWithPath: raw)
    }

    static func renderMetricsFrames(
        in environment: Environment = ProcessInfo.processInfo.environment
    ) -> Int? {
        guard let raw = value(.renderMetricsFrames, in: environment), let count = Int(raw),
            (1...6000).contains(count)
        else { return nil }
        return count
    }

    /// `CORTA_RENDER_METRICS_KEYSTROKES=<n>`, n > 0: keystrokes per
    /// keypress-to-present summary; nil keeps `RenderMetrics`' default.
    /// All builds.
    static func renderMetricsKeystrokes(
        in environment: Environment = ProcessInfo.processInfo.environment
    ) -> Int? {
        guard let raw = value(.renderMetricsKeystrokes, in: environment), let count = Int(raw),
            count > 0
        else { return nil }
        return count
    }

    /// `CORTA_RESTORE_WINDOWS=0`: skip reopening last run's windows, so a UI
    /// test or measurement does not start inside the previous one's layout.
    /// Any other value, or none, leaves `restore-windows` in charge. All
    /// builds.
    static func isWindowRestoreSuppressed(
        in environment: Environment = ProcessInfo.processInfo.environment
    ) -> Bool {
        value(.restoreWindows, in: environment) == "0"
    }

    /// `CORTA_STAGE_DIR=<absolute path>`: the directory that holds the
    /// config, Application Support and rc files instead of the user's
    /// (`AppPaths`), for a staged Release check (`CONFORMANCE.md` §4.4). A
    /// relative value is ignored. All builds.
    static func stageDirectory(
        in environment: Environment = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let raw = value(.stageDirectory, in: environment), raw.hasPrefix("/") else {
            return nil
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    /// `CORTA_SFTP_SSH=<absolute path>`: the program an SFTP connection runs
    /// in place of `/usr/bin/ssh`, with the same argv — how
    /// `RemoteWorkflowUITests` drives the real flow against a local
    /// `sftp-server`. That program would hold the user's SSH session, so
    /// only a Debug build reads it (`SECURITY.md` §4.3), only an absolute
    /// path to an existing executable file is accepted (no `PATH` search),
    /// and its use is logged.
    static func sftpSSHExecutable(
        in environment: Environment = ProcessInfo.processInfo.environment,
        isDebugBuild: Bool = DiagnosticsEnvironment.isDebugBuild,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        guard isDebugBuild, let raw = value(.sftpSSH, in: environment) else { return nil }
        guard raw.hasPrefix("/"), isExecutable(raw) else {
            log.error(
                "CORTA_SFTP_SSH ignored: not an absolute path to an executable: \(raw, privacy: .public)"
            )
            return nil
        }
        log.notice("CORTA_SFTP_SSH: SFTP runs \(raw, privacy: .public) instead of ssh")
        return raw
    }

    static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static var supportsStallInjection: Bool {
        #if DEBUG || BENCHMARK
            true
        #else
            false
        #endif
    }

    private static let log = Logger(subsystem: "dev.noahqin.Corta", category: "diagnostics")
}
