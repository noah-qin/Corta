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
import Testing

@testable import Corta

struct AndroidWheelRoutingTests {
    @Test func shellRequiresTouchscreenAndPointerScrollSupport() {
        let help = "mouse\nscroll <x> <y> [axis_value]\n--axis VSCROLL,2 --axis HSCROLL,1"
        let touch = "  Sources: KEYBOARD | TOUCHSCREEN | STYLUS\n"
        #expect(AndroidEmulatorManager.useShellWheel(help: help, devices: touch))
        for source in ["MOUSE", "MOUSE_RELATIVE", "ROTARY_ENCODER"] {
            #expect(!AndroidEmulatorManager.useShellWheel(help: help, devices: touch + "  Sources: " + source))
        }
        #expect(!AndroidEmulatorManager.useShellWheel(help: help, devices: "Sources: KEYBOARD"))
        #expect(!AndroidEmulatorManager.useShellWheel(help: "scroll --axis VSCROLL,2", devices: touch))
        #expect(!AndroidEmulatorManager.useShellWheel(help: "", devices: touch))
    }

    @Test func pointerCoordinatesFollowCurrentLogicalWindow() {
        let wheel = AndroidWheel(
            serial: "test", panel: 1, point: CGPoint(x: 0.5, y: 0.5), dx: 0, dy: -240)
        #expect(wheel.arguments(size: CGSize(width: 1080, height: 2092))
            == ["mouse", "scroll", "540", "1046", "--axis", "VSCROLL,-2.0"])
        #expect(wheel.arguments(size: CGSize(width: 2208, height: 1840))
            == ["mouse", "scroll", "1104", "920", "--axis", "VSCROLL,-2.0"])
        let diagonal = AndroidWheel(
            serial: "test", panel: 1, point: CGPoint(x: 1, y: 0), dx: 60, dy: 30)
        #expect(diagonal.arguments(size: CGSize(width: 2092, height: 1080))
            == ["mouse", "scroll", "2091", "0", "--axis", "HSCROLL,-0.5", "--axis", "VSCROLL,0.25"])
    }

    @MainActor @Test func focusPanelDeviceAndZoomChangesRetirePendingWheel() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 240, height: 380),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = SimulatorViewport(frame: window.contentView!.bounds)
        let surface = AndroidPointerView.Surface(frame: scroll.bounds)
        scroll.documentView = surface
        window.contentView = scroll
        let wheel = AndroidWheel(serial: "test", panel: 1, point: .zero, dx: 0, dy: 60)
        surface.enqueueWheel(wheel)
        surface.enqueueWheel(wheel)
        #expect(surface.pendingWheel?.dy == 120)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(surface.pendingWheel == nil)
        surface.enqueueWheel(wheel)
        surface.display.rotation = 1
        #expect(surface.pendingWheel == nil)
        surface.enqueueWheel(wheel)
        surface.udid = "android:other"
        #expect(surface.pendingWheel == nil)
        surface.enqueueWheel(wheel)
        surface.zoomed = true
        #expect(surface.pendingWheel == nil)
        #expect(!window.isVisible)
    }
}
