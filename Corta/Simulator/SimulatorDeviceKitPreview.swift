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
import Security
import SwiftUI

/// Host Xcode's DeviceView directly. Its simulator plugin owns the live
/// textures, RealityKit model, hinge animation, orientation and hit testing.
/// Never put the Corta gesture overlay or a rotation transform over this view.
struct SimulatorDeviceKitPreview: View {
    let udid: String
    @Bindable var model: SimulatorSidebarModel
    @State private var device: AnyView?

    private struct PreviewIdentity: Equatable {
        let udid: String
        let dual: Bool
    }

    /// Xcode supplies an intrinsic device size that may exceed the
    /// viewport. Keep the whole native view, including its input layer,
    /// centered inside the sidebar without resizing the guest display.
    nonisolated static func fit(_ native: CGSize, in available: CGSize) -> CGFloat {
        guard native.width > 0, native.height > 0 else { return 1 }
        let width = max(1, available.width - 16)
        let height = max(1, available.height - 16)
        return min(width / native.width, height / native.height, 1)
    }

    /// Reserve space for the widest diagonal even when the service cannot
    /// publish an angle. Both screens share this unrotated coordinate space.
    nonisolated static func foldingScale(displays: [SimulatorDisplaySpec], available: CGSize) -> CGFloat {
        let side = displays.reduce(CGFloat.zero) { max($0, $1.logicalSize.width, $1.logicalSize.height) }
        // Reserve a small constant inset for the shell at diagonal angles.
        let extent = side * 1.035
        return fit(CGSize(width: extent, height: extent), in: available)
    }

    /// The folded shell has a smaller diagonal. Supply the extra space to
    /// Apple's camera only while the hinge actually moves. A toolbar press,
    /// a panel callback and an orientation change cannot change this value.
    nonisolated static func canvasZoom(degrees: Double) -> CGFloat {
        guard degrees.isFinite, (0...180).contains(degrees) else { return 1 }
        // Ignore small changes near the stop. Return to the full diagonal
        // before the 130° preset where both sides of the device are visible.
        let progress = min(1, max(0, (degrees - 12) / 95))
        return 1 + 0.24 * (1 - progress * progress * (3 - 2 * progress))
    }

    var body: some View {
        Group {
            if let device {
                if model.isDualScreenIOS {
                    GeometryReader { space in
                        let scale = Self.foldingScale(
                            displays: model.chromeProfile.displays, available: space.size)
                        device
                            .scaleEffect(scale)
                            .position(x: space.size.width / 2, y: space.size.height / 2)
                            .background {
                                if !model.nativeCanvasReady {
                                    SimulatorDuoPreparation(model: model, udid: udid)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                } else {
                    GeometryReader { space in
                        let available = space.size
                        device
                            .fixedSize()
                            .visualEffect { content, bounds in
                                content.scaleEffect(Self.fit(bounds.size, in: available))
                            }
                            .position(x: available.width / 2, y: available.height / 2)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: PreviewIdentity(udid: udid, dual: model.isDualScreenIOS)) { [model] in
            let requestedSession = model.nativeSession
            let view = await SimulatorDeviceKit.view(udid: udid)
            guard !Task.isCancelled, model.device?.udid == udid else { return }
            if let view {
                if model.isDualScreenIOS, let id = UUID(uuidString: udid),
                    let canvas = await SimulatorDeviceKit.canvasProvider() {
                    guard !Task.isCancelled, model.device?.udid == udid else { return }
                    let session = model.nativeSession
                    // A screen can be visible seconds before dtuhidd starts
                    // accepting the native provider's pose messages.
                    device = canvas(view, id, { [weak target = model] ready in
                        guard let model = target, model.nativeSession == session,
                            model.nativeDisplayID == udid else { return }
                        model.nativePoseInput = ready
                    }, { [weak target = model, udid] degrees in
                        if let model = target, model.nativeSession == session, model.nativeDisplayID == udid,
                            let pose = SimulatorNativePose(angle: degrees), pose != model.nativePose {
                            let hadPose = model.nativePose != nil
                            model.nativePose = pose
                            if hadPose && pose != .partial { model.onNativePoseSettled?() }
                        }
                        return Self.canvasZoom(degrees: degrees)
                    })
                } else if !Task.isCancelled, model.device?.udid == udid {
                    if model.isDualScreenIOS { model.nativePoseInput = false }
                    device = view
                }
            } else {
                model.nativePreviewDidFail(udid: udid, session: requestedSession)
            }
        }
    }
}

@MainActor
enum SimulatorDeviceKit {
    // Private Swift API. Resolve both the type and the exact initializer
    // at runtime. No Xcode binaries or device resources ship with Corta.
    private static let initializer = "$s9DeviceKit0A4ViewV16deviceIdentifierAC10Foundation4UUIDV_tcfC"
    private static let checkedPath = Task.detached(priority: .userInitiated) { () -> (path: String, poses: Bool)? in
        let developer = URL(fileURLWithPath: SimulatorHIDBridge.resolveDeveloperDirectory())
        let framework = developer.deletingLastPathComponent()
            .appendingPathComponent("SharedFrameworks/DeviceKit.framework").resolvingSymlinksInPath()
        let executable = framework.appendingPathComponent("DeviceKit").resolvingSymlinksInPath()
        guard executable.path.hasPrefix(framework.path + "/"),
            let bundle = Bundle(url: framework),
            let version = bundle.object(forInfoDictionaryKey: "DTXcode") as? String,
            version.hasPrefix("27"), isAppleFramework(framework, identifier: "com.apple.dt.DeviceKit")
        else { return nil }
        // Each optional adapter uses resilient declarations. RTLD_NOW
        // resolves every referenced symbol before exposing its entry point.
        return (executable.path, version.hasPrefix("27"))
    }

    nonisolated static func isAppleFramework(_ framework: URL, identifier: String) -> Bool {
        let flags = SecCSFlags()
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple and identifier \"\(identifier)\"" as CFString
        guard SecStaticCodeCreateWithPath(framework as CFURL, flags, &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(rule, flags, &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static var library: UnsafeMutableRawPointer?

    static func openDeviceKit(requiringPoses: Bool) async -> UnsafeMutableRawPointer? {
        guard let framework = await checkedPath.value, !Task.isCancelled,
            !requiringPoses || framework.poses else { return nil }
        if library == nil { library = dlopen(framework.path, RTLD_NOW | RTLD_LOCAL) }
        guard let library, dlsym(library, initializer) != nil else { return nil }
        if requiringPoses, _typeByName("9DeviceKit0A4ViewV") as? any View.Type == nil { return nil }
        return library
    }

    static func view(udid: String) async -> AnyView? {
        guard let id = UUID(uuidString: udid) else { return nil }
        isolateClipboard(for: id)
        guard let library = await openDeviceKit(requiringPoses: false) else { return nil }
        guard let symbol = dlsym(library, initializer),
            let type = _typeByName("9DeviceKit0A4ViewV") as? any View.Type else { return nil }
        return instantiate(type, symbol: symbol, id: id)
    }

    private static func instantiate<V: View>(_ type: V.Type, symbol: UnsafeMutableRawPointer, id: UUID) -> AnyView? {
        // Open the actual Swift metatype so the runtime, not a local copy
        // of its layout, allocates and destroys the resilient return value.
        guard MemoryLayout<V>.size > 16, MemoryLayout<V>.size < 4096 else { return nil }
        let make = unsafeBitCast(symbol, to: (@convention(thin) (UUID) -> V).self)
        return AnyView(make(id))
    }
}
