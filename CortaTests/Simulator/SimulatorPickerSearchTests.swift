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
import Testing

@testable import Corta

struct SimulatorPickerSearchTests {
    @Test func shrinkingTheInventoryIgnoresTheHiddenFilterImmediately() {
        let seven = (1...7).map {
            CortaIPCDevice(udid: String($0), name: "Phone \($0)", runtime: "iOS 26", state: "Shutdown")
        }
        let filtered = SimulatorPickerSearch(devices: seven, text: "  PHONE 7 ")
        #expect(filtered.isVisible)
        #expect(filtered.results == [seven[6]])
        let six = Array(seven.prefix(6))
        let hidden = SimulatorPickerSearch(devices: six, text: filtered.text)
        #expect(!hidden.isVisible)
        #expect(!hidden.isSearching)
        #expect(hidden.results == six)
        let unmatched = SimulatorPickerSearch(devices: seven, text: "Pixel")
        #expect(unmatched.isSearching)
        #expect(unmatched.results.isEmpty)
        #expect(SimulatorPickerSearch(devices: seven, text: "").results == seven)
        #expect(SimulatorPickerSearch(devices: seven, text: "ios 26").results == seven)
    }
}
