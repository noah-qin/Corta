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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Xcode supplies an intrinsic device size that may exceed the
    /// viewport. Keep the whole native view, including its input layer,
    /// centered inside the sidebar without resizing the guest display.
    nonisolated static func fit(_ native: CGSize, in available: CGSize) -> CGFloat {
        guard native.width > 0, native.height > 0 else { return 1 }
        let width = max(1, available.width - 16)
        let height = max(1, available.height - 16)
        return min(width / native.width, height / native.height, 1)
    }

    /// The native model swings past the flat screen's right edge mid-turn.
    /// Reserve a square only while moving, then use the full available width.
    /// DeviceKit's texture and hit testing stay together in the same view.
    nonisolated static func foldingScale(
        displays: [SimulatorDisplaySpec], landscape: Bool, available: CGSize, moving: Bool = false
    ) -> CGFloat {
        let extent = displays.reduce(CGSize.zero) { size, display in
            CGSize(width: max(size.width, display.logicalSize.width),
                   height: max(size.height, display.logicalSize.height))
        }
        if moving {
            let side = max(extent.width, extent.height)
            return fit(CGSize(width: side, height: side), in: available)
        }
        let size = landscape ? CGSize(width: extent.height, height: extent.width) : extent
        return fit(size, in: available)
    }

    var body: some View {
        Group {
            if let device {
                if model.isDualScreenIOS {
                    GeometryReader { space in
                        let scale = Self.foldingScale(
                            displays: model.chromeProfile.displays, landscape: model.orientation.isLandscape,
                            available: space.size, moving: model.isChangingHinge)
                        device
                            .scaleEffect(scale)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.isChangingHinge)
                            .position(x: space.size.width / 2, y: space.size.height / 2)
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
        .task(id: udid) {
            let view = await SimulatorDeviceKit.view(udid: udid)
            guard !Task.isCancelled, model.device?.udid == udid else { return }
            if let view {
                device = view
            } else {
                model.frameStyle = .screen
                model.onShowToast?(L10n.text("simulator.preview.nativeUnavailable"))
            }
        }
    }
}

@MainActor
enum SimulatorDeviceKit {
    // Private Swift API. Resolve both the type and the exact initializer
    // at runtime. No Xcode binaries or device resources ship with Corta.
    private static let initializer = "$s9DeviceKit0A4ViewV16deviceIdentifierAC10Foundation4UUIDV_tcfC"
    private static let checkedPath = Task.detached(priority: .userInitiated) { () -> String? in
        let developer = URL(fileURLWithPath: SimulatorHIDBridge.resolveDeveloperDirectory())
        let framework = developer.deletingLastPathComponent()
            .appendingPathComponent("SharedFrameworks/DeviceKit.framework").resolvingSymlinksInPath()
        let executable = framework.appendingPathComponent("DeviceKit").resolvingSymlinksInPath()
        guard executable.path.hasPrefix(framework.path + "/"),
            let bundle = Bundle(url: framework),
            let version = bundle.object(forInfoDictionaryKey: "DTXcode") as? String,
            version.hasPrefix("27"), isAppleDeviceKit(framework) else { return nil }
        return executable.path
    }

    nonisolated private static func isAppleDeviceKit(_ framework: URL) -> Bool {
        let flags = SecCSFlags()
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple and identifier \"com.apple.dt.DeviceKit\"" as CFString
        guard SecStaticCodeCreateWithPath(framework as CFURL, flags, &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(rule, flags, &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static var library: UnsafeMutableRawPointer?

    static func view(udid: String) async -> AnyView? {
        guard let id = UUID(uuidString: udid), let path = await checkedPath.value,
            !Task.isCancelled else { return nil }
        if library == nil { library = dlopen(path, RTLD_NOW | RTLD_LOCAL) }
        guard let library, let symbol = dlsym(library, initializer),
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
