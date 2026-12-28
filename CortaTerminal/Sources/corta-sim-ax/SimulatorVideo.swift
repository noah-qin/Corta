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

import Darwin
import Dispatch
import Foundation

/// simctl does not have a duration flag. Keep ownership of that one child
/// even if the app crashes. No caller-supplied command, path or PID.
enum SimulatorVideo {
    static func run(_ arguments: [String]) throws -> Never {
        let parent = getppid()
        guard parent > 1, arguments.count == 4 || arguments.count == 5,
            let device = UUID(uuidString: arguments[2]),
            let folder = UUID(uuidString: arguments[3]) else { exit(2) }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-video-" + folder.uuidString)
            .appendingPathComponent("capture.mp4")
        var command = ["simctl", "io", device.uuidString, "recordVideo", "--codec=h264", "--mask=black"]
        if arguments.count == 5 {
            let display = arguments[4]
            guard display.hasPrefix("--display="), let id = UInt32(display.dropFirst(10)) else { exit(2) }
            command.append("--display=\(id)")
        }
        let recorder = Process()
        recorder.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        recorder.arguments = command + [target.path]
        let queue = DispatchQueue(label: "dev.noahqin.Corta.simulator-video")
        let owner = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: queue)
        let limit = DispatchSource.makeTimerSource(queue: queue)
        limit.schedule(deadline: .now() + 180)
        let sources: [any DispatchSourceProtocol] = [owner, limit] + [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            return DispatchSource.makeSignalSource(signal: number, queue: queue)
        }
        for source in sources {
            source.setEventHandler {
                if recorder.isRunning { recorder.interrupt() }
            }
        }
        try recorder.run()
        for source in sources { source.resume() }
        if getppid() != parent, recorder.isRunning { recorder.interrupt() }
        recorder.waitUntilExit()
        for source in sources { source.cancel() }
        exit(recorder.terminationStatus)
    }
}
