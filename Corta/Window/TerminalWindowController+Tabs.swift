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

import Cocoa
import CortaIPC

extension TerminalWindowController: TabStripDelegate {
    func tabStrip(_: TabStripView, select index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectTab(tabs[index])
    }

    func tabStrip(_: TabStripView, close index: Int) {
        guard tabs.indices.contains(index) else { return }
        performCloseTab(tabs[index])
    }

    func tabStrip(_: TabStripView, closeOthersThan index: Int) {
        guard tabs.indices.contains(index) else { return }
        closeOtherTabs(than: tabs[index])
    }

    func tabStrip(_: TabStripView, move from: Int, to: Int) {
        moveTab(from: from, to: to)
    }

    func tabStrip(_: TabStripView, rename id: String, to title: String?) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.customTitle = title
        tab.split.applyWindowTitle()
        refreshTabStrip()
        refreshWorkspaceCards()
    }

    func tabStripNewTab(_: TabStripView) {
        (NSApp.delegate as? AppDelegate)?.newTab(beside: window, sender: nil)
    }

    func tabStrip(_: TabStripView, drop index: Int, atScreenPoint point: NSPoint) {
        guard tabs.indices.contains(index) else { return }
        drop(tabs[index], atScreenPoint: point)
    }

    func tabStrip(_: TabStripView, moveToNewWindow index: Int) {
        guard tabs.indices.contains(index) else { return }
        moveToNewWindow(tabs[index])
    }
}

// MARK: - iOS Simulator Sidebar

extension TerminalWindowController {
    @objc func toggleSimulatorSidebar(_ sender: Any?) {
        if container.isSimulatorSidebarVisible {
            closeSimulatorSidebar(shutdown: false)
        } else {
            openSimulatorSidebarManually()
        }
    }

    func openSimulatorSidebarManually() {
        simulatorRequestID = UUID()
        let sidebar = container.simulatorSidebar ?? makeSimulatorSidebar()
        let wasVisible = container.isSimulatorSidebarVisible
        container.setSimulatorSidebar(sidebar, visible: true, animated: !wasVisible)
        sidebar.openManually()
    }

    func showSimulatorSidebar(device: CortaIPCDevice, bundleId: String?, initialImage: NSImage?, isBooting: Bool) {
        let sidebar = container.simulatorSidebar ?? makeSimulatorSidebar()
        let wasVisible = container.isSimulatorSidebarVisible
        container.setSimulatorSidebar(sidebar, visible: true, animated: !wasVisible)
        sidebar.show(device: device, bundleId: bundleId, initialImage: initialImage, isBooting: isBooting)
    }

    func updateSimulatorPreview(from screenshotPath: String) {
        container.simulatorSidebar?.updatePreview(from: screenshotPath)
    }

    func currentSimulatorUDID() -> String? {
        guard container.isSimulatorSidebarVisible else { return nil }
        return container.simulatorSidebar?.currentDeviceUDID()
    }

    func closeSimulatorSidebar(shutdown: Bool) {
        simulatorRequestID = UUID()
        guard let sidebar = container.simulatorSidebar else { return }
        let udid = sidebar.currentDeviceUDID()
        sidebar.stop()
        container.setSimulatorSidebar(sidebar, visible: false, animated: true)
        if shutdown, let udid {
            let tracker = SimulatorLifecycleTracker.shared
            let window = sidebar.model.windowID
            Task {
                do {
                    guard let boot = await tracker.verifiedBoot(udid), tracker.canClose(udid, releasing: window)
                    else { return }
                    try await SimulatorRecordings.shared.finalizeBeforeShutdown(udid)
                    guard await tracker.verifiedBoot(udid)?.id == boot.id,
                        tracker.canClose(udid, releasing: window), !SimulatorRecordings.shared.isBusy(udid)
                    else { return }
                    if AndroidEmulatorManager.isAndroidUDID(udid) {
                        try await AndroidEmulatorManager.shutdown(udid: udid, expecting: boot.android)
                    } else {
                        try await SimctlManager.shutdown(udid: udid)
                    }
                    if tracker.stillOwns(boot, udid: udid) { tracker.markShutdown(udid: udid) }
                } catch {
                    // Retain ownership for the next cleanup attempt.
                }
            }
        }
    }

    private func makeSimulatorSidebar() -> SimulatorSidebarViewController {
        let sidebar = SimulatorSidebarViewController()
        sidebar.onTargetChange = { [weak self] in self?.simulatorRequestID = UUID() }
        sidebar.onCloseRequested = { [weak self] shutdown in
            self?.closeSimulatorSidebar(shutdown: shutdown)
        }
        sidebar.onTabletChange = { [weak self] tablet in
            self?.container.setTabletSidebar(tablet)
        }
        sidebar.onOrientationChanged = { [weak self] isLandscape, animated in
            self?.container.setSimulatorSidebarLandscape(isLandscape, animated: animated)
        }
        return sidebar
    }
}
