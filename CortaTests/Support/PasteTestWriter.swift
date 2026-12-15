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

import Dispatch
import Synchronization
import Testing

@testable import CortaTerminal

/// Keep admission deterministic without depending on when a PTY reader runs.
@MainActor
final class PasteTestWriter {
    private let writes = Mutex<[[UInt8]]>([])
    var chunks: [[UInt8]] { writes.withLock { $0 } }

    var seams: TerminalSession.Seams {
        var seams = TerminalSession.Seams()
        seams.writerSink = { [self] bytes in writes.withLock { $0.append(bytes) } }
        return seams
    }

    func paused(_ session: TerminalSession, full: Bool, perform: () throws -> Void) throws {
        session.writerQueue.suspend()
        defer {
            session.writerQueue.resume()
            session.waitForQueuedWrites()
        }
        if full {
            let filler = [UInt8](repeating: 65, count: TerminalSession.maxPendingWriteBytes)
            try #require(session.write(filler) == .accepted)
            try #require(session.write([66]) == .backpressured)
        }
        try perform()
    }
}
