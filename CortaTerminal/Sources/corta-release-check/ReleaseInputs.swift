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
import ReleaseCheck

@MainActor func absolute(_ path: String) -> String {
    URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: fileManager.currentDirectoryPath + "/"))
        .standardizedFileURL.path
}

/// A file of what this app was built from, as text ("" if it cannot be read).
@MainActor func sourceText(_ path: String) -> String {
    String(decoding: ReleaseCheck.sourceFile(path, root: root, ref: sourceRef) ?? Data(), as: UTF8.self)
}

@MainActor func projectSetting(_ name: String) -> String {
    let values = ReleaseCheck.projectSetting(name, in: pbxproj)
    if values.count != 1 {
        fail("\(name) has \(values.count) values in project.pbxproj: \(values.joined(separator: " "))")
    }
    return values.first ?? ""
}

@MainActor func pass(_ message: String) { print("ok    \(message)") }
@MainActor func finish() -> Never {
    if let diskImageMount, !diskImageMount.close() {
        fail("could not detach disk image at \(diskImageMount.root.path)")
    }
    exit(Int32(min(failures, 125)))
}
