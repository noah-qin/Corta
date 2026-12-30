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

import AVFoundation
import CortaIPC
import Darwin
import Foundation

extension SimulatorRecordings {
    nonisolated static func fileSize(_ file: URL) throws -> Int {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        return Int(info.st_size)
    }

    nonisolated static func validateSize(_ bytes: Int) throws {
        guard bytes > 0 else {
            throw CortaIPCError(code: "RECORD_EMPTY", message: "The recording file is empty (0 bytes).")
        }
        guard bytes <= 1_073_741_824 else { throw CocoaError(.fileReadTooLarge) }
    }

    @concurrent nonisolated static func validateAndPublish(
        _ url: URL, to destination: URL, androidElapsed: Duration? = nil
    ) async throws {
        try validateSize(fileSize(url))
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
        if let androidElapsed {
            let output = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            if try await AndroidRecording.finalize(asset, elapsed: androidElapsed, to: output) {
                try await validateAndPublish(output, to: destination)
                return
            }
        }
        guard try await asset.load(.duration).seconds > 0,
            try await !asset.loadTracks(withMediaType: .video).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try SimulatorTempStorage.publish(Data(contentsOf: url, options: .mappedIfSafe), to: destination)
    }
}
