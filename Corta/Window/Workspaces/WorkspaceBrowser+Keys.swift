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

/// Consume repeated Return and the matching key-up even after focus moves
/// to a terminal. A fresh press is always a distinct user gesture.
enum WorkspaceKeys {
    private static var monitor: Any?
    private static var observers: [NSObjectProtocol] = []
    private static var expiry: DispatchWorkItem?

    // periphery:ignore - the workspace switcher reads this for IME-safe keys
    static func handles(_ code: UInt16) -> Bool {
        [36, 76, 53, 125, 126].contains(code)
    }

    static func cancel() {
        expiry?.cancel()
        expiry = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if !observers.isEmpty {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }
    }

    static func consumeUntilRelease(_ event: NSEvent) {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 else { return }
        let code = event.keyCode
        cancel()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { next in
            guard next.keyCode == code else { return next }
            if next.type == .keyDown && next.isARepeat { return nil }
            cancel()
            return next.type == .keyUp ? nil : next
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cancel() }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cancel() }
            },
        ]
        let item = DispatchWorkItem { cancel() }
        expiry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
    }
}
