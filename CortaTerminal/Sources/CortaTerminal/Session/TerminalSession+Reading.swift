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

import CortaPOSIX
import Darwin
import Dispatch
import Foundation
import Synchronization

/// Reading: runs on `readerThread` only.
extension TerminalSession {
    func runReaderLoop() {
        let source = readerSource ?? liveReaderSource
        var batch = [UInt8](repeating: 0, count: Self.batchByteCap)
        var sizer = FeedSliceSizer(ceiling: Self.feedLockSliceSize)

        while !stopped.withLock({ $0 }) {
            applyReaderPriority()
            // Between batches too: a flood is mostly single-slice batches.
            yieldToStateWaiters()
            let (count, reachedEOF) = readBatch(into: &batch, from: source)
            applyReaderPriority()
            if count > 0 { apply(batch[..<count], sizer: &sizer) }
            if reachedEOF { break }
        }
        finishReading()
    }

    /// Reads directly into the preallocated batch storage until full, a read
    /// comes up short, or nothing more is ready. Returns the byte count and
    /// whether the stream ended.
    private func readBatch(
        into batch: inout [UInt8], from source: ReaderSource
    ) -> (count: Int, reachedEOF: Bool) {
        var count = 0
        while count < Self.batchByteCap {
            let chunkLength = min(Self.readChunkSize, Self.batchByteCap - count)
            let result: Int?
            do {
                result = try batch.withUnsafeMutableBytes { raw -> Int? in
                    let slice = UnsafeMutableRawBufferPointer(rebasing: raw[count..<(count + chunkLength)])
                    if count > 0, let nonBlocking = source.readNonBlocking {
                        return try nonBlocking(slice)
                    }
                    return try source.read(slice)
                }
            } catch {
                reportIOFailure(error, operation: .read)
                return (count, true)
            }
            guard let read = result else { return (count, false) }
            if read == 0 { return (count, true) }
            count += read
            if read < chunkLength { return (count, false) }
            // Without a non-blocking reader (tests), ask readiness rather than
            // block on an exact chunk-multiple burst.
            if source.readNonBlocking == nil, !source.isReadable() { return (count, false) }
        }
        return (count, false)
    }

    /// Feeds one batch to the terminal under the lock, in slices, so a
    /// snapshot or resize never waits behind a whole batch; then sends the
    /// replies, arms a `?2026` timeout for a new episode and signals output.
    ///
    /// A large Kitty image stops its slice where the transmission ends
    /// (`Terminal.feedDeferringImageDecode`): the decode runs here, with
    /// the lock released, and the next acquisition stores and places it
    /// before feeding on — the order the bytes arrived in, with no frame
    /// waiting ~100 ms behind a 4K image's base64 and zlib. A clear, resize
    /// or reset the user makes in the pause applies first, as if it had come
    /// a moment before the image's last chunk.
    /// What one parsed slice produced, read out under the state lock.
    private struct SliceOutcome {
        var responses: [UInt8]
        var episode: Int?
        var compress: Bool
        var consumed: Int
        var deferred: DeferredImageTransmission?
        var deferredScreenExit: Bool
        /// From taking the lock to the outcome, on `sliceClock`.
        var heldNanoseconds: UInt64 = 0
        /// The slice began a wait, to be stamped before the next slice.
        var stampWaits = false
        var commandDirectory: (recordID: Int, path: String)?
    }

    private func apply(_ batch: ArraySlice<UInt8>, sizer: inout FeedSliceSizer) {
        var responses: [UInt8] = []
        var episode: Int?
        var offset = 0
        var decoded: DecodedImageTransmission?
        let baseIndex = batch.startIndex
        let batchCount = batch.count
        while offset < batchCount || decoded != nil {
            var end = min(offset + sizer.limit, batchCount)
            // Never end a slice on an ESC: a deferred image's ST must stop
            // the parse in ground, or a RIS in the pause strands its `\`.
            if end < batchCount, batch[baseIndex + end - 1] == 0x1B { end += 1 }
            let slice = batch[(baseIndex + offset)..<(baseIndex + end)]
            let finished = decoded
            decoded = nil
            let outcome = applySlice(slice, completing: finished)
            guard var applied = outcome else {
                decoded = finished
                guard waitOutResize() else { return }
                continue
            }
            if responses.count + applied.responses.count <= Self.maxResponseBytesPerBatch {
                responses.append(contentsOf: applied.responses)
            }
            if let newEpisode = applied.episode { episode = newEpisode }
            offset += applied.consumed
            sizer.record(heldNanoseconds: applied.heldNanoseconds, bytes: applied.consumed)
            feedSliceLimit.store(sizer.limit, ordering: .relaxed)
            if applied.compress { scheduleCompression() }
            // After the last slice too: the next batch's first slice is
            // one `read(2)` away, sooner than a waiter's wake, so a flood
            // of one-slice batches would never leave a gap.
            yieldToStateWaiters()
            if applied.deferredScreenExit { finishAlternateScreenExit() }
            // Out of the outcome, so the decode can free the text as it goes.
            var deferred = applied.deferred
            applied.deferred = nil
            decoded = deferred?.decode()
        }
        // Fixed-format only (`SECURITY.md` §2.1); same queue as input.
        if !responses.isEmpty {
            enqueueWrite([responses])
        }
        if let episode {
            scheduleSynchronizedOutputTimeout(episode: episode)
        }
        callbacks.withLock { $0.onOutput }?()
    }

    /// One slice under the lock, or nil with a resize under way; then the
    /// stamp of any wait it began, before anything else is parsed.
    private func applySlice(
        _ slice: ArraySlice<UInt8>, completing finished: DecodedImageTransmission?
    ) -> SliceOutcome? {
        let outcome = state.withLock { current -> SliceOutcome? in
            // In the lock, so a resize's copy cannot miss a slice that had
            // already passed this check.
            guard !current.isResizing else { return nil }
            let taken = sliceClock()
            var outcome = feedSlice(slice, completing: finished, into: &current)
            outcome.heldNanoseconds = sliceClock() &- taken
            return outcome
        }
        if outcome?.stampWaits == true { stampWaits() }
        if let command = outcome?.commandDirectory,
            pty.confirmedWorkingDirectory(command.path) == command.path
        {
            state.withLock { $0.terminal.confirmCommandDirectory(command.path, for: command.recordID) }
        }
        return outcome
    }

    /// The slice's work, in `state`'s lock.
    private func feedSlice(
        _ slice: ArraySlice<UInt8>, completing finished: DecodedImageTransmission?, into current: inout State
    ) -> SliceOutcome {
        let episodeBefore = current.terminal.synchronizedOutputEpisode
        let waitsBefore = current.terminal.programBlockedEdges
        if let finished { current.terminal.completeDeferredImage(finished) }
        let consumed = current.terminal.feedDeferringImageDecode(slice)
        let commandDirectory = current.terminal.takePendingCommandDirectory()
        // A new wait: who holds the terminal now, read once the lock is let
        // go (`stampWaits`); until then nothing reads the program signals.
        let beganWait = current.terminal.programBlockedEdges != waitsBefore
        if beganWait { current.waitsAwaitingStamp = true }
        let deferred = current.terminal.takeDeferredImage()
        reportImageBytes(current.terminal)
        let sliceResponses = current.terminal.takeOutput()
        // Rising edges, so DECRST+BSU in one batch arms a fresh timeout.
        // A repeated BSU does not extend it, or a child that never sends
        // ESU could stall presentation forever.
        let episodeAfter = current.terminal.synchronizedOutputEpisode
        // An integer compare: a pass is queued only once a batch seals.
        let compress = current.terminal.hasCompressionWork
        guard episodeAfter != episodeBefore else {
            return SliceOutcome(
                responses: sliceResponses, episode: nil, compress: compress, consumed: consumed,
                deferred: deferred, deferredScreenExit: current.terminal.hasDeferredAlternateScreenExit,
                stampWaits: beganWait, commandDirectory: commandDirectory)
        }
        current.synchronizedOutputEpisode = episodeAfter
        return SliceOutcome(
            responses: sliceResponses, episode: episodeAfter, compress: compress, consumed: consumed,
            deferred: deferred, deferredScreenExit: current.terminal.hasDeferredAlternateScreenExit,
            stampWaits: beganWait, commandDirectory: commandDirectory)
    }

    /// Stamps the waits the last slice began with the foreground group
    /// (`SECURITY.md` §2.9), read outside the lock: with sixteen members a
    /// reading took 74 µs from the cache and 260 µs past it, every frame's
    /// snapshot waiting behind it. Runs before the next slice is parsed, so
    /// no later output can replace a wait first; the group is read after the
    /// slice that began the wait, as it was under the lock.
    private func stampWaits() {
        let program = pty.foregroundProgram
        state.withLock { current in
            current.terminal.stampProgramWaits(program)
            current.waitsAwaitingStamp = false
        }
    }

    /// Rebuild the parked main screen off-lock before applying any byte
    /// after DECRST. A resize or reset during preparation invalidates it.
    private func finishAlternateScreenExit() {
        while !isStopped, waitOutResize() {
            let work = state.withLock { current in
                (current.terminal.hasDeferredAlternateScreenExit, current.terminal.grid,
                 current.terminal.gridGeneration)
            }
            guard work.0 else { return }
            var grid = work.1
            grid.exitAlternateScreen()
            let prepared = grid
            let committed = registerStateWaiter {
                state.withLock { current in
                    guard !current.isResizing, current.terminal.gridGeneration == work.2 else { return false }
                    current.terminal.completeDeferredAlternateScreenExit(prepared)
                    reportImageBytes(current.terminal)
                    return true
                }
            }
            if committed {
                scheduleCompression()
                return
            }
        }
    }

    /// After the last read: ends a `?2026` episode the dead child never
    /// will, then reports how the child ended — or why it cannot be known.
    private func finishReading() {
        let clearedSync = state.withLock { current -> Bool in
            guard current.terminal.isSynchronizedOutputEnabled else { return false }
            current.terminal.endSynchronizedOutput()
            return true
        }
        if clearedSync {
            callbacks.withLock { $0.onOutput }?()
        }

        // An I/O fault is not child exit. Report it immediately rather than
        // park here for ten seconds and silently lose the only reader.
        guard ioFailure == nil else { return }
        var exit = pty.waitForExit(timeout: hangupGracePeriod)
        if exit == nil, !stopped.withLock({ $0 }) {
            // End of file, and the child lives on: it gave up its terminal
            // (`TIOCNOTTY`) and closed it. Nothing it does reaches this pane
            // again, and no exit is coming to say so — offer recovery.
            reportIOFailure(PTYError.ioFailed(code: ENXIO), operation: .read)
            return
        }
        if exit == nil, stopped.withLock({ $0 }) {
            // Closed, and the group ignored `SIGHUP` (`trap '' HUP`, a daemon
            // that kept the terminal): closing a pane stops what was in it
            // (`SECURITY.md` §4.4). Left alone it ran on with no terminal,
            // and nothing was left to reap it once it did exit. Only this
            // group: a job the shell put in its own is not this pane's to end.
            pty.signalProcessGroup(SIGKILL)
            exit = pty.waitForExit(timeout: .seconds(2))
        }
        if let exit {
            let callback = callbacks.withLock { state -> (@Sendable (ProcessExit) -> Void)? in
                state.childExit = exit
                return state.onChildExit
            }
            callback?(exit)
        }
    }

    private var liveReaderSource: ReaderSource {
        ReaderSource(
            read: { [pty] buffer in
                // The nonblocking read waits on the close pipe only on
                // EAGAIN. Ready output needs no separate readiness syscall.
                try pty.read(into: buffer)
            },
            isReadable: { [pty] in
                // Any revents count; the read observes end of file.
                (try? pty.waitUntilReadable(timeoutMilliseconds: 0)) ?? true
            },
            readNonBlocking: { [pty] buffer in
                try pty.readNonBlocking(into: buffer)
            }
        )
    }

    /// Ends a `?2026` episode the child never closes, unless a later episode
    /// has begun.
    private func scheduleSynchronizedOutputTimeout(episode: Int) {
        let expire: @Sendable () -> Void = { [self] in
            let ended = state.withLock { current -> Bool in
                guard current.synchronizedOutputEpisode == episode,
                      current.terminal.isSynchronizedOutputEnabled
                else { return false }
                current.terminal.endSynchronizedOutput()
                return true
            }
            if ended {
                callbacks.withLock { $0.onOutput }?()
            }
        }
        if let scheduleTimeout {
            scheduleTimeout(synchronizedOutputTimeout, expire)
        } else {
            syncTimeoutQueue.asyncAfter(
                deadline: DispatchTime.now() + synchronizedOutputTimeout.dispatchInterval, execute: expire)
        }
    }

    /// Under `state`'s lock. Not after `stop()`: a last slice racing it would
    /// charge the shared budget again for a pane that is gone.
    func reportImageBytes(_ terminal: Terminal) {
        guard let imageBudget else { return }
        // Most slices hold no image: skip the shared lock unless the figure moved.
        let bytes = terminal.retainedImageBytes
        guard bytes != reportedImageBytes.withLock({ $0 }), !stopped.withLock({ $0 }) else { return }
        reportedImageBytes.withLock { $0 = bytes }
        imageBudget.report(bytes, for: ObjectIdentifier(self))
    }
}

/// What the reader loop drains: a blocking read plus a readiness check.
/// Tests inject a scripted source so exact chunk boundaries are
/// deterministic; production reads the PTY and asks a zero-timeout `poll`
/// whether more bytes are immediately available.
struct ReaderSource {
    /// Blocking read of up to `buffer.count` bytes; 0 at end of file.
    var read: (UnsafeMutableRawBufferPointer) throws -> Int
    /// Whether a read issued right now would return without blocking.
    var isReadable: () -> Bool
    /// Optional non-blocking read returning nil on `EAGAIN`, avoiding a
    /// separate `poll(2)` between consecutive reads in a batch.
    var readNonBlocking: ((UnsafeMutableRawBufferPointer) throws -> Int?)?
}
