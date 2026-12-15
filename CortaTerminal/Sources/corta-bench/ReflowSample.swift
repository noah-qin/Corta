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
import Foundation
import Synchronization

/// One CSV record per Release process. Run with --reflow-sample and one of
/// --default-history, --grow, --short, --mixed, --repeat, --panes (default 100k).
/// Fields: history rows per pane, final width, panes, core ms, peak RSS MiB,
/// footprint MiB before/after, cell capacity MiB, footprint MiB after background
/// compression and five seconds later, compressed capacity MiB, first pane's
/// retained rows, cumulative pushes, cursor row and column.
func benchmarkReflowSample() {
    let flags = Set(CommandLine.arguments)
    let panes = flags.contains("--panes") ? 4 : 1
    let small = !flags.isDisjoint(with: ["--default-history", "--short", "--repeat", "--panes"])
    let limit = small ? 10_000 : 100_000
    let count = flags.contains("--short") ? 200 : limit
    let widths = flags.contains("--repeat") ? [80, 140, 60, 120, 80] : [flags.contains("--grow") ? 140 : 80]
    var grids = (0..<panes).map { _ in
        reflowGrid(limit: limit, count: count, mixed: flags.contains("--mixed"))
    }
    let before = currentFootprintBytes()
    let start = DispatchTime.now().uptimeNanoseconds
    for width in widths {
        for index in grids.indices {
            let snapshot = grids[index]
            grids[index].resize(rows: 50, columns: width)
            withExtendedLifetime(snapshot) {}
        }
    }
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    let after = currentFootprintBytes()
    let peak = peakResidentBytes()
    let capacity = cellCapacity(grids)
    let storage = Mutex(grids)
    grids = []
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .utility).async {
        storage.withLock { values in
            for index in values.indices { values[index].scrollback.compressColdBatches() }
        }
        done.signal()
    }
    done.wait()
    let compressed = currentFootprintBytes()
    Thread.sleep(forTimeInterval: 5)
    let settled = currentFootprintBytes()
    storage.withLock { values in
        let grid = values[0]
        print(count, grid.columns, panes, elapsed, megabytes(peak), megabytes(before), megabytes(after),
              capacity, megabytes(compressed), megabytes(settled), cellCapacity(values),
              grid.scrollback.count, grid.scrollback.totalPushed, grid.cursor.row, grid.cursor.column, separator: ",")
    }
}

private func cellCapacity(_ grids: [Grid]) -> Double {
    megabytes(UInt64(grids.reduce(0) { $0 + $1.scrollback.retainedCellCapacityBytes }))
}

private func reflowGrid(limit: Int, count: Int, mixed: Bool) -> Grid {
    var terminal = Terminal(rows: 50, columns: 120, scrollbackLimit: limit)
    for row in 0..<(count + 50) {
        let pattern = mixed && row.isMultiple(of: 2) ? "\u{1B}[31m界e\u{301}🙂\u{1B}[0m0123456789" : "abcdef0123456789"
        let line = "log \(row) " + String(repeating: pattern, count: 6) + " needle\r\n"
        terminal.feed(Array(line.utf8))
        if row.isMultiple(of: 256) { terminal.compressColdScrollback() }
    }
    terminal.compressColdScrollback()
    return terminal.grid
}
