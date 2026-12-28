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

extension ReleaseCheck {
    package static let decoderRelativePath = "Contents/Helpers/CortaImageDecoder.app/Contents/MacOS/corta-image-decoder"

    /// Check the project's own executables at their embed destinations, including
    /// files a walk of the bundle's Mach-O components would miss if absent.
    /// The architecture probe returns the trimmed output of lipo, or "" on failure.
    package static func executableChecks(
        in app: String, bundleExecutable: String, architectures: (String) -> String
    ) -> [(relativePath: String, problem: String?)] {
        let paths = [
            "Contents/MacOS/\(bundleExecutable)",
            "Contents/MacOS/corta-exec",
            decoderRelativePath,
            "Contents/Resources/bin/corta",
            "Contents/MacOS/corta-sim-ax",
        ]
        let files = FileManager.default
        return paths.map { relative in
            let path = "\(app)/\(relative)"
            guard let attributes = try? files.attributesOfItem(atPath: path) else {
                return (relative, "no executable at \(relative)")
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular, files.isExecutableFile(atPath: path) else {
                return (relative, "\(relative) is not a regular executable file")
            }
            let archs = architectures(path)
            guard !archs.isEmpty else { return (relative, "unreadable architecture at \(relative)") }
            guard archs == "arm64" else {
                return (relative, "\(relative) is built for '\(archs)', not arm64 only (D21)")
            }
            return (relative, nil)
        }
    }
}
