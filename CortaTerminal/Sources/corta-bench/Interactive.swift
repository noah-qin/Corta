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
import Dispatch
import Foundation

/// A real ZLE editor and an unbuffered userspace echo. Every key is
/// attributed to its cell, not a wake (which may be a redraw or a bell).
/// No command is submitted. These are write-to-grid times, not display times.
func benchmarkInteractiveEcho() {
    let passive = CommandLine.arguments.contains("--passive-neighbours")
    let paced = CommandLine.arguments.contains("--paced")
    var failed = false
    let fields = "driver,panes,passive,samples,p50_us,p95_us,p99_us,max_us,errors,producer_rows_s,min_rows"
    print(fields + (paced ? ",min_interval_rows,stalled_intervals" : ""))
    for driver in ["zle", "raw"] {
        for panes in [1, 4, 8] {
            do {
                try InteractiveEcho.run(driver: driver, panes: panes, passive: passive, paced: paced)
            } catch {
                failed = true
                print("\(driver),\(panes),\(passive),0,,,,,1,," + (paced ? ",," : ""))
                FileHandle.standardError.write(Data("\(driver), \(panes) panes: \(error)\n".utf8))
            }
        }
    }
    if failed { exit(1) }
}

private enum InteractiveEcho {
    enum Failure: Error { case startup, rejected, incorrectEcho }

    static func run(driver: String, panes: Int, passive: Bool, paced: Bool) throws {
        var sessions = [TerminalSession]()
        defer { for session in sessions { session.stop() } }
        let command = driver == "zle"
            ? "typeset input=''; vared -p ready input"
            : "/bin/stty raw -echo && print -rn ready && exec /bin/cat"
        let typing = try TerminalSession(
            executable: "/bin/zsh", arguments: ["-dfc", command],
            environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LC_ALL": "C"],
            size: TerminalSize(rows: 4, columns: 1_024))
        sessions.append(typing)
        let wake = DispatchSemaphore(value: 0)
        typing.onOutput = { wake.signal() }
        typing.start()
        guard wait(typing, wake: wake, column: 4, byte: 121) else { throw Failure.startup }
        for _ in 1..<panes {
            let producer = try TerminalSession(
                executable: "/usr/bin/yes", arguments: ["0123456789abcdef0123456789abcdef0123456789abcdef"],
                size: TerminalSize(rows: 40, columns: 120), scrollbackLimit: 1_000)
            if passive { producer.setReaderPriority(.unfocused) }
            sessions.append(producer)
            producer.start()
        }
        usleep(200_000)
        // Track useful work alongside latency. A starved producer should
        // not make a focus policy appear faster by doing no parsing.
        let before = sessions.dropFirst().map(\.scrollbackTotalPushed)
        var previous = before
        var intervals: [Int] = []
        let start = DispatchTime.now().uptimeNanoseconds
        let times = try measure(typing, wake: wake, paced: paced) {
            let current = sessions.dropFirst().map(\.scrollbackTotalPushed)
            intervals += zip(current, previous).map { $0 - $1 }
            previous = current
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        let after = paced ? previous : sessions.dropFirst().map(\.scrollbackTotalPushed)
        let counts = zip(after, before).map { $0 - $1 }
        let rate = Int(Double(counts.reduce(0, +)) / elapsed)
        let samples = times.sorted()
        let stats = [samples[499], samples[949], samples[989], samples[999]]
            .map { String(format: "%.3f", Double($0) / 1_000) }.joined(separator: ",")
        let progress = paced ? ",\(intervals.min() ?? 0),\(intervals.filter { $0 == 0 }.count)" : ""
        print("\(driver),\(panes),\(passive),\(samples.count),\(stats),0,\(rate),\(counts.min() ?? 0)\(progress)")
    }

    /// Keep the inter-key pause and progress checks outside the echo timer.
    private static func measure(
        _ session: TerminalSession, wake: DispatchSemaphore, paced: Bool, observe: () -> Void
    ) throws -> [UInt64] {
        let input = (0..<1_000).map { (index: Int) -> UInt8 in
            let offset = (index * 17 + index / 26) % 26
            return UInt8(97 + offset)
        }
        var times = [UInt64]()
        for (index, byte) in input.enumerated() {
            if paced { usleep(1_000) }
            let start = DispatchTime.now().uptimeNanoseconds
            guard session.write([byte]) == .accepted else { throw Failure.rejected }
            guard wait(session, wake: wake, column: 5 + index, byte: byte) else { throw Failure.incorrectEcho }
            times.append(DispatchTime.now().uptimeNanoseconds - start)
            if paced, index % 250 == 249 { observe() }
        }
        let grid = session.snapshot()
        guard grid.cursor.row == 0, grid.cursor.column == 5 + input.count,
            input.indices.allSatisfy({ grid.line(0)[5 + $0].scalar == input[$0] })
        else { throw Failure.incorrectEcho }
        return times
    }

    private static func wait(
        _ session: TerminalSession, wake: DispatchSemaphore, column: Int, byte: UInt8
    ) -> Bool {
        let deadline = DispatchTime.now() + 2
        while wake.wait(timeout: deadline) == .success {
            if session.snapshot().line(0)[column].scalar == byte { return true }
        }
        return false
    }
}
