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
import SwiftUI
import Testing

@testable import Corta

@MainActor
struct SimulatorAppEmptyStateTests {
    @Test func longEmptyMessageFitsBetweenFilterAndFooter() {
        // Host just the body so the popover's inventory task cannot contact a device.
        let text = String(repeating: "Keine passenden Apps gefunden. ", count: 30)
        let host = NSHostingController(rootView: SimulatorAppsPopover.emptyState(message: text))
        for height: CGFloat in [224, 80] {
            let available = NSSize(width: 332 - 2 * 14, height: height)
            let needed = host.sizeThatFits(in: available)
            #expect(needed.width > 0 && needed.width <= available.width)
            #expect(needed.height > 0 && needed.height <= available.height)
        }
    }
}
