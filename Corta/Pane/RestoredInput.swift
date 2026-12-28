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

/// Keystrokes for one deferred shell start. If any chunk is lost, even a
/// later Return that fits could submit a different command. Discard the
/// whole batch and ignore late callbacks for this attempt.
@MainActor
final class RestoredInput {
    private var bytes: [UInt8]? = []

    func append(_ chunk: [UInt8]) -> Bool {
        guard let count = bytes?.count else { return false }
        guard chunk.count <= 4_096 - count else {
            cancel()
            return false
        }
        bytes?.append(contentsOf: chunk)
        return true
    }

    func cancel() {
        bytes = nil
    }

    func replay(to write: ([UInt8]) -> Void) {
        guard let bytes else { return }
        cancel()
        if !bytes.isEmpty { write(bytes) }
    }
}
