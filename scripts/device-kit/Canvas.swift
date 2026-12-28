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

import CoreDevice
import CoreDeviceUtilities
import DeviceKit
import Foundation
import SwiftUI

@_silgen_name("CortaNativeDuoCanvasV3")
@MainActor public func makeNativeDuoCanvas(
    _ view: AnyView, _ identifier: UUID,
    _ inputPrepared: @escaping @MainActor @Sendable (Bool) -> Void,
    _ magnification: @escaping @MainActor @Sendable (Double) -> CGFloat
) -> AnyView {
    AnyView(DuoCanvas(content: view, identifier: identifier, inputPrepared: inputPrepared,
                      magnification: magnification))
}

private struct DuoCanvas: View {
    let content: AnyView
    let identifier: UUID
    let inputPrepared: @MainActor @Sendable (Bool) -> Void
    let magnification: @MainActor @Sendable (Double) -> CGFloat
    @State private var zoom: CGFloat = 1

    var body: some View {
        content
            .environment(\.deviceCanvasZoom, zoom)
            .environment(\.isInDeviceCanvas, true)
            .task(id: identifier) {
                // Discovery and the motion service can arrive in either order.
                // Keep Apple's model mounted through a late connection or a
                // channel restart. A disconnect must not reset its zoom.
                var failures = 0
                while !Task.isCancelled, failures < 5 {
                    if let device = await resolveDevice() {
                        let observed = await follow(device)
                        if observed { failures = 0 }
                    }
                    guard !Task.isCancelled else { return }
                    failures += 1
                    try? await Task.sleep(for: .milliseconds(min(2000, failures * 250)))
                }
                if !Task.isCancelled { inputPrepared(false) }
            }
    }

    private func follow(_ device: RemoteDevice) async -> Bool {
        // This barrier sends no orientation, angle or touch.
        let preparation = Task.detached(priority: .userInitiated) { [inputPrepared] in
            let ready = await Self.prepareChannel(device)
            guard !Task.isCancelled else { return }
            await inputPrepared(ready)
        }
        defer { preparation.cancel() }
        var observed = false
        for await angle in Self.angles(device) {
            guard !Task.isCancelled else { break }
            observed = true
            let factor = magnification(angle)
            if zoom != factor { zoom = factor }
        }
        return observed
    }

    private func resolveDevice() async -> RemoteDevice? {
        for _ in 0..<30 {
            guard !Task.isCancelled else { return nil }
            if let match = ObservedDeviceManager.shared.devices.first(where: { $0.deviceIdentifier == identifier }) {
                return match.device
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    nonisolated private static func prepareChannel(_ device: RemoteDevice) async -> Bool {
        guard !Task.isCancelled,
            let channel = try? await device.getImplementation(
                for: CapabilityStaticMember<HIDDeviceCapability>.vendorDefined),
            !Task.isCancelled else { return false }
        let trace = ProcessInfo.processInfo.environment["CORTA_SIMULATOR_METRICS"] == "1"
        if trace { print("sim-pose-barrier start", ProcessInfo.processInfo.systemUptime) }
        channel.sendBarrier()
        if trace { print("sim-pose-barrier end", ProcessInfo.processInfo.systemUptime) }
        return true
    }

    /// Only presentation consumes the live mechanical angle. Keep at most
    /// one pending sample if the main actor stalls during a quick reversal.
    nonisolated private static func angles(_ device: RemoteDevice) -> AsyncStream<Double> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { output in
            let task = Task {
                defer { output.finish() }
                do {
                    let service = try await device.getImplementation(
                        for: CapabilityStaticMember<MonitorMotionCapability>.monitorMotion)
                    let manager = try await service.motionManager()
                    let config = HingeAngleStreamConfig(
                        changeThreshold: .init(value: 3, unit: .degrees), updateInterval: .milliseconds(16))
                    let observations = try await manager.monitorHingeAngle(config: config)
                    for try await batch in observations {
                        guard !Task.isCancelled else { return }
                        if let last = batch.last, last.isAngleValid {
                            output.yield(last.angle.converted(to: .degrees).value)
                        }
                    }
                } catch {
                    // The owning view retries with a freshly resolved device.
                    return
                }
            }
            output.onTermination = { _ in task.cancel() }
        }
    }
}
