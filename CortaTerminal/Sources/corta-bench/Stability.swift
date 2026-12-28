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

import CortaTerminal
import Darwin
import Foundation

/// A bounded, headless endurance check. One long-lived history, one new
/// real PTY per cycle. No user profile, commands from output or desktop UI.
func benchmarkStability() {
    let flags = CommandLine.arguments
    let long = flags.contains("--eight-hours")
    let cycles = long ? 480 : 100
    let start = ProcessInfo.processInfo.systemUptime
    var history = Terminal(rows: 24, columns: 120, scrollbackLimit: 10_000)
    print("cycle,elapsed_s,footprint_MiB,resident_MiB,descriptors,retained,errors")
    var errors = 0
    for cycle in 1...cycles {
        autoreleasepool {
            do {
                try Stability.exercise(cycle, history: &history)
            } catch {
                errors += 1
                FileHandle.standardError.write(Data("Cycle \(cycle) failed: \(error)\n".utf8))
            }
        }
        let due = start + Double(cycle) * (long ? 60 : 0.1)
        let delay = due - ProcessInfo.processInfo.systemUptime
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let descriptors = try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        print(cycle, elapsed, megabytes(currentFootprintBytes()), megabytes(currentResidentBytes()),
              descriptors ?? -1, history.grid.scrollback.count, errors, separator: ",")
        fflush(nil)
    }
    if errors != 0 { exit(1) }
}

private enum Stability {
    enum Failure: Error { case timedOut, input, history }

    static func exercise(_ cycle: Int, history: inout Terminal) throws {
        let session = try TerminalSession(
            executable: "/bin/cat", environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color"],
            size: TerminalSize(rows: 20, columns: 80))
        defer { session.stop() }
        let signal = DispatchSemaphore(value: 0)
        session.onOutput = { signal.signal() }
        session.start()
        let marker = "cycle-\(cycle)-verified"
        let line = "\u{1B}[32m\(cycle) /tmp/sample 终端 🧑‍💻 " + String(repeating: "abc", count: 25) + "\u{1B}[0m\r\n"
        history.feed(Array((String(repeating: line, count: 200) + marker + "\r\n").utf8))
        history.resize(rows: 24, columns: cycle.isMultiple(of: 2) ? 120 : 72)
        history.compressColdScrollback()
        guard Search.find(marker, in: history.grid, maxMatches: 2).count == 1 else { throw Failure.history }
        session.resize(to: TerminalSize(rows: 18, columns: 90))
        session.resize(to: TerminalSize(rows: 21, columns: 110))
        guard session.write(Array(marker.utf8)) == .accepted else { throw Failure.input }
        let deadline = DispatchTime.now() + 10
        while signal.wait(timeout: deadline) == .success {
            let grid = session.snapshot()
            if grid.columns == 110, grid.rows == 21, grid.dump().contains(marker) { return }
        }
        throw Failure.timedOut
    }
}
