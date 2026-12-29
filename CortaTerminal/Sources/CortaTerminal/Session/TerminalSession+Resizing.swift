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
import Synchronization

/// Resizing: the grid first, then the child's signal. Any thread.
extension TerminalSession {
    /// Sleep only while the reflow is outstanding. Test the predicates
    /// under the condition to cover a commit or stop just before wait().
    /// Publishers release both state locks before taking the condition.
    /// Tests signal arrival under the condition, just before each wait.
    func waitOutResize(willWait: () -> Void = {}) -> Bool {
        resizeCompletion.lock()
        defer { resizeCompletion.unlock() }
        while !isStopped {
            if !state.withLock({ $0.isResizing }) { return true }
            willWait()
            resizeCompletion.wait()
        }
        return false
    }

    func wakeResizeWaiters() {
        resizeCompletion.lock()
        resizeCompletion.broadcast()
        resizeCompletion.unlock()
    }

    /// The child must never see (`TIOCGWINSZ`/`SIGWINCH`) a size the grid has
    /// not adopted, or its redraw is parsed into old-size cells — lasting, on the
    /// alternate screen, which is never reflowed. So on `resizeQueue`, in order:
    /// the rebuilt grid commits under the reader's lock, then `TIOCSWINSZ`
    /// signals.
    ///
    /// That delays `SIGWINCH` by one reflow (50–90 ms at 100k lines,
    /// `PERFORMANCE.md` §5.18), so queued requests coalesce to the latest; the
    /// work stays off the caller's thread. Frames meanwhile draw the old size.
    /// Bytes written before the signal may land at the new width — bounded by
    /// one batch, and repainted by the child. `onOutput` then wakes a redraw.
    /// Wait for already-enqueued resize work to finish (for deterministic tests).
    func waitForPendingResizes() {
        resizeQueue.sync {}
    }

    public func resize(to size: TerminalSize) {
        let serial = requestedResize.withLock { requested -> UInt64 in
            let next = (requested?.serial ?? 0) + 1
            requested = (serial: next, size: size)
            return next
        }
        resizeQueue.async { [self] in
            resizeWorkGate?()
            guard !isStopped, requestedResize.withLock({ $0?.serial == serial }) else { return }
            guard rebuildGrid(for: size, serial: serial), !isStopped else { return }
            scheduleCompression()
            guard !isStopped else { return }
            callbacks.withLock { $0.onOutput }?()
        }
    }

    /// The reflow outside the lock, which every frame's snapshot needs: with
    /// the reader parked (`State.isResizing`) nothing should touch the grid,
    /// so a copy is rebuilt and swapped in. Apply `TIOCSWINSZ` before
    /// committing while the reader stays parked: if the ioctl fails, the grid
    /// is never moved out of sync with the child, and if it succeeds, the
    /// reader still waits for the commit before parsing any `SIGWINCH` redraw.
    private func rebuildGrid(for size: TerminalSize, serial: UInt64) -> Bool {
        let rows = Int(size.rows), columns = Int(size.columns)
        let (original, generation) = registerStateWaiter {
            state.withLock { current in
                current.isResizing = true
                return (current.terminal.grid, current.terminal.gridGeneration)
            }
        }
        var rebuilt = original
        rebuilt.resize(rows: rows, columns: columns)
        resizeCommitGate?()
        let finished = rebuilt
        let current = !isStopped && requestedResize.withLock { $0?.serial == serial }
        var ptyUpdated = false
        if current {
            do {
                if let resizeSink {
                    try resizeSink(size) { next throws(PTYError) in
                        try pty.resize(to: next)
                    }
                } else {
                    try pty.resize(to: size)
                }
                ptyUpdated = true
            } catch {
                // Leave grid and child consistent at the old size; no busy-retry.
                ptyUpdated = false
            }
        }
        let shouldCommit = ptyUpdated && !isStopped
        registerStateWaiter {
            state.withLock { locked in
                defer { locked.isResizing = false }
                guard shouldCommit else { return }
                if locked.terminal.gridGeneration == generation {
                    locked.terminal.grid = finished
                } else {
                    locked.terminal.resize(rows: rows, columns: columns)
                }
                locked.terminal.grid.cellPixelHeight = size.cellPixelHeight
                locked.terminal.grid.cellPixelWidth = size.cellPixelWidth
            }
        }
        wakeResizeWaiters()
        withExtendedLifetime(original) {}
        return shouldCommit
    }
}
