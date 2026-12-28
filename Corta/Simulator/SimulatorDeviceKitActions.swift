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
import SwiftUI

/// The mechanical angle selects an icon only. It never chooses a capture
/// display, changes orientation or drives the device model.
nonisolated enum SimulatorNativePose: Equatable {
    case closed, partial, open

    init?(angle: Double) {
        guard angle.isFinite, (0...180).contains(angle) else { return nil }
        switch angle {
        case ...12: self = .closed
        case 168...: self = .open
        default: self = .partial
        }
    }
}

/// DeviceKit owns the controls and the animation. Watch for a tap with
/// no subsequent mechanical feedback, including on a cold connection.
struct SimulatorDeviceKitActions<Fallback: View>: View {
    let udid: String
    let model: SimulatorSidebarModel
    @ViewBuilder var fallback: () -> Fallback
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var widgets: [AnyView]?

    private var displayInteraction: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in SimulatorRecordings.shared.nativeInteraction(udid) }
            .onEnded { value in
                let recovery = SimulatorPoseRecovery(model: model, start: value.startLocation, end: value.location)
                SimulatorRecordings.shared.nativeInteraction(udid, recovery: recovery)
            }
    }

    /// Keep the original provider as the only interaction surface, including
    /// keyboard focus, Option-click and accessibility. A noninteractive row
    /// of fixed symbols replaces just its rotating artwork. The v68 provider
    /// returns a 37×29 rotate control and three 32×22 poses with 2pt gaps.
    private func controls(_ widgets: [AnyView]) -> some View {
        HStack(spacing: 2) {
            icon("rotate.right")
            icon("iphone", pose: .closed)
            icon("book", pose: .partial)
            icon("ipad.landscape", pose: .open)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .overlay {
            HStack(spacing: 2) {
                widgets[0]
                    .scaleEffect(x: 1, y: 22.0 / 29)
                    .frame(width: 32, height: 22)
                    .help(L10n.text("simulator.sidebar.rotate"))
                widgets[1]
            }
            .labelStyle(.iconOnly)
            .fixedSize()
            .opacity(0.001)
        }
    }

    private var displayedPose: SimulatorNativePose? {
        if let angle = model.nativePose { return angle }
        // On first connection the active panel can arrive before the
        // optional motion stream. Never infer a half-open angle from it.
        switch model.activeIOSPanel?.hingeAction {
        case .unfold: return .closed
        case .fold: return .open
        case nil: return nil
        }
    }

    private func icon(_ name: String, pose: SimulatorNativePose? = nil) -> some View {
        let selected = pose != nil && displayedPose == pose
        let foreground: Color = opaque ? .primary : (PaneSurfaceView.isLightCanvas ? .black : .white)
        return Image(systemName: name)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(selected ? Color.accentColor : foreground)
            .frame(width: 32, height: 22)
            .background(
                selected ? Color.accentColor.opacity(0.18) : foreground.opacity(0.075),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    var body: some View {
        Group {
            if let widgets {
                if widgets.count == 2, model.nativePoseInput != false {
                    controls(widgets)
                    .simultaneousGesture(displayInteraction, including: .all)
                    .padding(.horizontal, 7)
                    .frame(height: 36)
                    .cortaCapsuleSurface()
                    // Mount both Apple controls immediately so their services
                    // connect while the native 3D model prepares its screens.
                    .disabled(!model.nativeControlsReady || model.isRecording || model.isChangingHinge
                        || SimulatorRecordings.shared.blocksPose(udid))
                    .opacity(model.nativeControlsReady ? 1 : 0)
                    .overlay {
                        if !model.nativeControlsReady {
                            ProgressView()
                                .controlSize(.small)
                                .task(id: model.nativeSession) {
                                    // A synchronous barrier can outlive its caller if the
                                    // service disconnects. Leave the verified fallback usable.
                                    let session = model.nativeSession
                                    try? await Task.sleep(for: .seconds(30))
                                    guard !Task.isCancelled, session == model.nativeSession,
                                        model.nativePoseInput == nil else { return }
                                    model.nativePoseInput = false
                                }
                        }
                    }
                } else if model.nativeCanvasReady {
                    fallback()
                } else {
                    ProgressView().controlSize(.small)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: udid) { [model] in
            guard let id = UUID(uuidString: udid) else {
                widgets = []
                return
            }
            SimulatorDeviceKit.isolateClipboard(for: id)
            guard let make = await SimulatorDeviceKit.actionProvider() else {
                widgets = []
                return
            }
            for _ in 0..<30 {
                guard !Task.isCancelled, model.device?.udid == udid else { return }
                let controls = make(id) { [weak target = model] error in
                    guard target?.device?.udid == udid else { return }
                    target?.hidError = error.localizedDescription
                }
                if controls.count == 2 {
                    widgets = controls
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            widgets = []
        }
    }
}

extension SimulatorDeviceKit {
    typealias ActionProvider = @convention(thin) @MainActor (
        UUID, @escaping @MainActor @Sendable (Error) -> Void
    ) -> [AnyView]

    private static var adapter: UnsafeMutableRawPointer?

    static func actionProvider() async -> ActionProvider? {
        guard await openDeviceKit(requiringPoses: true) != nil else { return nil }
        if adapter == nil { adapter = loadAdapter("CortaNativePoses.dylib") }
        guard let adapter, let address = dlsym(adapter, "CortaNativePoseControlsV1") else { return nil }
        return unsafeBitCast(address, to: ActionProvider.self)
    }
}

extension SimulatorDeviceKit {
    typealias CanvasProvider = @convention(thin) @MainActor (
        AnyView, UUID, @escaping @MainActor @Sendable (Bool) -> Void,
        @escaping @MainActor @Sendable (Double) -> CGFloat
    ) -> AnyView

    private static var canvasAdapter: UnsafeMutableRawPointer?
    private static let checkedCanvas = Task.detached(priority: .userInitiated) {
        let root = URL(fileURLWithPath: "/Library/Developer/PrivateFrameworks")
        let frameworks = [
            ("CoreDevice", "com.apple.CoreDevice"),
            ("CoreDeviceUtilities", "com.apple.dt.CoreDevice.Utilities"),
        ]
        return frameworks.allSatisfy { name, identifier in
            let path = root.appendingPathComponent(name + ".framework")
            guard Bundle(url: path) != nil else { return false }
            return isAppleFramework(path, identifier: identifier)
        }
    }

    static func canvasProvider() async -> CanvasProvider? {
        guard await openDeviceKit(requiringPoses: true) != nil,
            await checkedCanvas.value, !Task.isCancelled else { return nil }
        if canvasAdapter == nil { canvasAdapter = loadAdapter("CortaNativeCanvas.dylib") }
        guard let canvasAdapter, let symbol = dlsym(canvasAdapter, "CortaNativeDuoCanvasV3") else { return nil }
        return unsafeBitCast(symbol, to: CanvasProvider.self)
    }

    private static func loadAdapter(_ name: String) -> UnsafeMutableRawPointer? {
        guard let frameworks = Bundle.main.privateFrameworksURL?.resolvingSymlinksInPath(),
            frameworks.path.hasPrefix(Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/")
        else { return nil }
        let file = frameworks.appendingPathComponent(name)
        guard file.resolvingSymlinksInPath().path == file.path else { return nil }
        return dlopen(file.path, RTLD_NOW | RTLD_LOCAL)
    }
}

extension SimulatorDeviceKit {
    /// The embedded Apple view normally starts a bidirectional pasteboard
    /// session. Override just this device in the current process, before
    /// creating either the view or its controls. Do not modify Device Hub's
    /// stored preferences or inspect either clipboard.
    static func isolateClipboard(for id: UUID) {
        let defaults = UserDefaults.standard
        let domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let isolated = clipboardArguments(for: id, preserving: domain)
        if !NSDictionary(dictionary: domain).isEqual(to: isolated) {
            defaults.setVolatileDomain(isolated, forName: UserDefaults.argumentDomain)
        }
    }

    nonisolated static func clipboardArguments(for id: UUID, preserving arguments: [String: Any]) -> [String: Any] {
        var result = arguments
        var devices = result["DevicePreferences"] as? [String: Any] ?? [:]
        for key in [id.uuidString, id.uuidString.lowercased()] {
            var options = devices[key] as? [String: Any] ?? [:]
            options["pasteboardSyncEnabled"] = false
            devices[key] = options
        }
        result["DevicePreferences"] = devices
        return result
    }
}
