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
import Foundation

enum CLITableFormatter {
    private static let maxDeviceWidth = 40

    static func formatDevices(_ devices: [CortaIPCDevice], bootedOnly: Bool, color: Bool) -> String {
        let displayWidth = CortaCLITableLayout.displayWidth
        let filtered = bootedOnly ? devices.filter { $0.state == "Booted" } : devices
        guard !filtered.isEmpty else {
            return bootedOnly
                ? "No booted simulator or emulator devices."
                : "No available simulator or emulator devices found."
        }

        let displayNames = filtered.map { CortaCLITableLayout.truncate($0.name, maxWidth: maxDeviceWidth) }
        let platformLabels = filtered.map { $0.platform == "android" ? "Android" : "iOS" }
        let platformWidth = max(displayWidth("PLATFORM"), platformLabels.map(displayWidth).max() ?? 0)
        let nameWidth = max(displayWidth("DEVICE"), displayNames.map(displayWidth).max() ?? 0)
        let runtimeWidth = max(displayWidth("RUNTIME"), filtered.map { displayWidth($0.runtime) }.max() ?? 0)
        let stateLabels = filtered.map { device -> String in
            guard color else { return device.state }
            return device.state == "Booted" ? "● Booted" : "○ \(device.state)"
        }
        let stateWidth = max(displayWidth("STATE"), stateLabels.map(displayWidth).max() ?? 0)

        let dim = color ? "\u{1B}[2m" : ""
        let bold = color ? "\u{1B}[1m" : ""
        let reset = color ? "\u{1B}[0m" : ""

        var lines: [String] = []
        let header = [
            CortaCLITableLayout.pad("PLATFORM", to: platformWidth),
            CortaCLITableLayout.pad("DEVICE", to: nameWidth),
            CortaCLITableLayout.pad("RUNTIME", to: runtimeWidth),
            CortaCLITableLayout.pad("STATE", to: stateWidth),
            "UDID",
        ].joined(separator: "  ")
        lines.append("\(dim)\(bold)\(header)\(reset)")

        for index in filtered.indices {
            let device = filtered[index]
            let platformCell = CortaCLITableLayout.pad(platformLabels[index], to: platformWidth)
            let nameCell = CortaCLITableLayout.pad(displayNames[index], to: nameWidth)
            let runtimeCell = CortaCLITableLayout.pad(device.runtime, to: runtimeWidth)
            let plainState = CortaCLITableLayout.pad(stateLabels[index], to: stateWidth)
            let styledState = styled(plainState, booted: device.state == "Booted", color: color)
            let udidCell = color ? "\(dim)\(device.udid)\(reset)" : device.udid
            lines.append("\(platformCell)  \(nameCell)  \(runtimeCell)  \(styledState)  \(udidCell)")
        }

        if color {
            let bootedCount = devices.filter { $0.state == "Booted" }.count
            let summary = bootedOnly
                ? "\(filtered.count) booted"
                : "\(filtered.count) devices (\(bootedCount) booted)"
            lines.append("")
            lines.append("\(dim)\(summary)\(reset)")
        }
        return lines.joined(separator: "\n")
    }

    private static func styled(_ text: String, booted: Bool, color: Bool) -> String {
        guard color else { return text }
        let style = booted ? "\u{1B}[32m" : "\u{1B}[2m"
        return "\(style)\(text)\u{1B}[0m"
    }
}
