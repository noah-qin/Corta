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

import Foundation

/// Pure argument parser for the bundled `corta` CLI executable.
public enum CortaCLICommand: Equatable, Sendable {
    case help
    case version
    case simHelp
    case simList(bootedOnly: Bool, platform: String?, json: Bool)
    case simRun(device: String?, udid: String?, platform: String?, app: String?, bundleId: String?, json: Bool)
    case simScreenshot(out: String?, udid: String?, json: Bool)
    case simTap(x: Double, y: Double, udid: String?, json: Bool)
    case simSwipe(fromX: Double, fromY: Double, toX: Double, toY: Double, duration: Double?, udid: String?, json: Bool)
    case operation(CortaIPCAction, CortaIPCParams, json: Bool)
    case simClose(shutdown: Bool, json: Bool)

    public struct ParseError: Error, Equatable, Sendable {
        public let message: String
        public let usage: String

        public init(message: String, usage: String) {
            self.message = message
            self.usage = usage
        }
    }

    public static let versionString = "corta 1"

    public static let rootHelp = """
        usage: corta sim <command> [options]

        Control Corta's built-in iOS Simulator & Android Emulator sidebar from inside a Corta terminal.

        Commands:
          sim list          List available iOS Simulator and Android Emulator devices
          sim run           Open the sidebar, boot a simulator/emulator, and optionally install/launch an app
          sim screenshot    Capture the simulator screen as a PNG file
          sim tap           Tap at normalized (0...1) or pixel coordinates
          sim swipe         Swipe between normalized (0...1) or pixel coordinates
          sim pinch         Two-finger zoom (supported iOS simulators)
          sim record        Start, stop, check or retry an MP4 recording
          sim status        Show target, screen, capabilities and recording state
          sim inspect       Inspect visible UI for find, wait and assert
          sim close         Close the simulator sidebar (optionally shut down the device)

        Run 'corta sim --help' for command options.
        """

    public static let simHelpText = """
        usage: corta sim <command> [options]

        Commands:
          list [--booted] [--platform ios|android|all] [--json]
              List available iOS Simulator and Android Emulator devices.

          run [--device <name>] [--udid <udid>] [--platform ios|android] [--app <path>] [--bundle-id <id>] [--json]
              Open Corta's simulator sidebar, boot the selected device, and
              optionally install and launch a .app bundle (iOS) or .apk (Android).

          screenshot [--out <path>] [--udid <udid>] [--json]
              Capture the current simulator screen to a PNG file. When --out is
              omitted, Corta writes to a unique file inside its private temporary
              directory (cleaned up when disabled or when Corta quits).

          tap --x <num> --y <num> [--udid <udid>] [--json]
              Send a tap gesture to the active simulator (0...1 normalized or pixels).

          swipe --from-x <num> --from-y <num> --to-x <num> --to-y <num> [--duration <sec>] [--udid <udid>] [--json]
              Send a swipe gesture to the active simulator (0...1 normalized or pixels).

          pinch in|out [--x <0.1...0.9> --y <0.1...0.9>] [--udid <udid>] [--json]
              Move two fingers together or apart around a normalized center (default 0.5, 0.5).
              Check capabilities for pinch support.

          status | capabilities | launch --bundle-id <id>
          text <string> | key enter|delete|tab|escape|left|right|up|down
          home | back (Android) | rotate left|right | fold | unfold
          hinge <0...180>  Intermediate iOS angles require the opt-in iOS 27.3+ CortaProbe runner.
          inspect | find --text <value> | assert --text <value>
          wait [--text <value>] [--bundle-id <Android package>] [--timeout 1...120]
              Use --id instead of --text for Android resource IDs or iOS accessibility IDs.
              iOS can fall back to OCR for text. Bounds are [left, top, right, bottom] in pixels.
          record start [--out <new.mp4>] | record stop | record status | record retry [--out <new.mp4>]
              Finalizes automatically after 170 seconds. Defaults to Desktop.
          Use status --json to get the current sidebar selection. Guard operations
          with --expect-udid <id> or --selection-epoch <number> from that response.
          All device commands accept --udid and --json. Use --units px|normalized
          on tap and swipe for explicit units. Swipe duration is 0.05...5 seconds.

          close [--udid <udid>] [--shutdown] [--json]
              Close the simulator sidebar. Pass --shutdown to also shut down the
              active simulator device.

        Environment:
          CORTA_SOCKET      Local Unix domain socket path (set automatically by Corta)
          CORTA_IPC_TOKEN   Per-pane authentication token (set automatically by Corta)
          CORTA_PANE_ID     Target terminal pane identifier (set automatically by Corta)
        """
}
