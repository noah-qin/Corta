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

@MainActor
final class SimulatorDeviceRegistry {
    static let shared = SimulatorDeviceRegistry()
    private let observers = NSHashTable<SimulatorSidebarViewController>.weakObjects()
    private var token: UInt64?
    private var registering = false
    private var studio: AndroidStudioSyncWatcher?
    let inventoryStatus = SimulatorInventoryStatus()
    private var scan: Task<Inventory, Never>?
    private var events: [NSObjectProtocol] = []
    typealias Inventory = (Result<[CortaIPCDevice], Error>, [CortaIPCDevice])

    // Boot ownership belongs to the device. Selecting another row, replacing a
    // preview or closing one window only detaches a viewer.
    private var launches: [String: (device: CortaIPCDevice, task: Task<Void, Never>)] = [:]
    private(set) var launchRevision = 0
    private(set) var launchErrors: [String: String] = [:]

    func isStarting(_ id: String) -> Bool { launches[id.simulatorKey] != nil }

    @discardableResult
    func launch(_ target: CortaIPCDevice, operation: @escaping @Sendable () async throws -> Void) -> Task<Void, Never> {
        let key = target.udid.simulatorKey
        if let pending = launches[key] { return pending.task }
        launchErrors[key] = nil
        var device = target
        device.state = "Booting"
        let task = Task { [self] in
            do {
                try await operation()
            } catch {
                launchErrors[key] = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
            launches[key] = nil
            // ADB can report "device" before boot_completed, and a scan
            // started during a restart can still contain the old shutdown.
            launchRevision &+= 1
            scan = nil
            inventoryStatus.invalidate()
            var finished = target
            finished.state = launchErrors[key] == nil ? "Booted" : "Shutdown"
            for sidebar in observers.allObjects {
                sidebar.launchChanged(finished, error: launchErrors[key])
            }
        }
        launches[key] = (device, task)
        for sidebar in observers.allObjects { sidebar.launchChanged(device, error: nil) }
        return task
    }

    func cancelLaunchesOnQuit() {
        for entry in launches.values { entry.task.cancel() }
    }

    func includingLaunches(_ devices: [CortaIPCDevice]) -> [CortaIPCDevice] {
        guard !launches.isEmpty else { return devices }
        var pending = launches
        let result = devices.map { pending.removeValue(forKey: $0.udid.simulatorKey)?.device ?? $0 }
        return result + pending.values.map(\.device)
    }

    func inventory(previous: [CortaIPCDevice]) async -> SimulatorDeviceInventory? {
        await inventoryStatus.refresh(previous: previous) {
            async let android = AndroidEmulatorManager.deviceInventory()
            let ios: SimulatorDeviceInventory.Listing
            do { ios = .success(try await SimctlManager.listDevices()) } catch { ios = .failure(error) }
            return await (ios, android)
        }
    }

    func inventory() async -> Inventory {
        if let scan { return await scan.value }
        let task = Task<Inventory, Never> {
            async let android = AndroidEmulatorManager.listDevices()
            let ios: Result<[CortaIPCDevice], Error>
            do { ios = .success(try await SimctlManager.listDevices()) } catch { ios = .failure(error) }
            return await (ios, android)
        }
        scan = task
        defer { if scan == task { scan = nil } }
        return await task.value
    }

    func attach(_ sidebar: SimulatorSidebarViewController) {
        observers.add(sidebar)
        if events.isEmpty { observeVisibility() }
        if studio == nil {
            studio = AndroidEmulatorManager.startStudioSyncWatcher { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
        } else { studio?.rearm() }
        guard token == nil, !registering else { return }
        registering = true
        SimulatorHIDBridge.shared.registerDeviceSetObserver(onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }, completion: { [weak self] value in
            Task { @MainActor in
                self?.registering = false
                guard let self, !self.observers.allObjects.isEmpty else {
                    if let value { SimulatorHIDBridge.shared.unregisterDeviceSetObserver(value) }
                    return
                }
                self.token = value
            }
        })
    }

    private func refresh() {
        for sidebar in observers.allObjects { sidebar.scheduleExternalSyncRefresh() }
    }

    private func observeVisibility() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                     NSApplication.didBecomeActiveNotification] {
            let center = [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification].contains(name)
                ? workspace : NotificationCenter.default
            let hide = [NSWorkspace.willSleepNotification, NSWindow.didMiniaturizeNotification,
                        NSApplication.didHideNotification].contains(name)
            events.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] event in
                let id = (event.object as? NSWindow).map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for sidebar in self.observers.allObjects {
                        guard let window = sidebar.view.window, id == nil || id == ObjectIdentifier(window) else {
                            continue
                        }
                        if name == NSApplication.didBecomeActiveNotification {
                            if sidebar.canStream { sidebar.screenStream?.refreshPanel() }
                        } else {
                            sidebar.changeVisibility(visible: !hide && window.occlusionState.contains(.visible),
                                                     immediately: hide)
                        }
                    }
                }
            })
        }
    }

    func detach(_ sidebar: SimulatorSidebarViewController) {
        observers.remove(sidebar)
        guard observers.allObjects.isEmpty else { return }
        inventoryStatus.invalidate()
        if let token { SimulatorHIDBridge.shared.unregisterDeviceSetObserver(token) }
        token = nil
        studio?.cancel()
        studio = nil
        for event in events {
            NotificationCenter.default.removeObserver(event)
            NSWorkspace.shared.notificationCenter.removeObserver(event)
        }
        events.removeAll()
    }
}
