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

/// Each entry has its own version. A future entry can change even the
/// shape of its layout without making the other windows disappear. Preserve
/// the original file whenever an entry could not be read in its entirety.
nonisolated struct RestoreArchive: Decodable {
    static let maximumStates = 512

    var states: [WindowState] = []
    var hasUnsupportedState = false

    private struct Version: Decodable { var version: Int? }

    init(from decoder: Decoder) throws {
        var entries = try decoder.unkeyedContainer()
        while !entries.isAtEnd {
            guard states.count < Self.maximumStates else {
                hasUnsupportedState = true
                break
            }
            let entry = try entries.superDecoder()
            do {
                let version = try Version(from: entry).version ?? 0
                guard (0...WindowState.currentVersion).contains(version) else {
                    hasUnsupportedState = true
                    continue
                }
                states.append(try WindowState(from: entry))
            } catch {
                hasUnsupportedState = true
            }
        }
    }
}
