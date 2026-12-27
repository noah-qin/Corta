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

import Darwin
import Foundation

/// Explicit, idempotent removal of retired Corta-owned files and empty
/// directories left behind by older versions. Never creates a marker or
/// version file, never follows symlinks, never removes unknown files or
/// user backups, and only removes directories via `rmdir` so non-empty data
/// is left untouched.
nonisolated enum LegacyStorageCleanup {
    enum Entry: Equatable {
        case file(String)
        case emptyDirectory(String)
    }

    /// Retired items under `AppPaths.applicationSupportDirectory`.
    /// `space.json` is intentionally omitted: it never shipped in v0.1.0–v1.9.2
    /// and has no migration or recovery source, so it must not be treated as cache.
    static let retiredApplicationSupportEntries: [Entry] = []

    /// Retired items under `AppPaths.stageDirectory` (development builds only).
    static let retiredDevelopmentStageEntries: [Entry] = [
        .emptyDirectory("agent"),
    ]

    static func removeRetiredItems(
        applicationSupport: URL = AppPaths.applicationSupportDirectory,
        developmentStage: URL? = AppPaths.isDevelopmentBuild ? AppPaths.stageDirectory : nil,
        expectedUID: uid_t = getuid()
    ) {
        removeEntries(retiredApplicationSupportEntries, in: applicationSupport, expectedUID: expectedUID)
        if let developmentStage {
            removeEntries(retiredDevelopmentStageEntries, in: developmentStage, expectedUID: expectedUID)
        }
    }

    static func removeEntries(_ entries: [Entry], in root: URL, expectedUID: uid_t = getuid()) {
        for entry in entries {
            switch entry {
            case .file(let name):
                removeOwnedRegularFile(root.appendingPathComponent(name), expectedUID: expectedUID)
            case .emptyDirectory(let name):
                removeOwnedEmptyDirectory(root.appendingPathComponent(name), expectedUID: expectedUID)
            }
        }
    }

    static func removeOwnedRegularFile(_ url: URL, expectedUID: uid_t = getuid()) {
        var info = stat()
        guard lstat(url.path, &info) == 0,
            info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == expectedUID
        else { return }
        _ = unlink(url.path)
    }

    static func removeOwnedEmptyDirectory(_ url: URL, expectedUID: uid_t = getuid()) {
        var info = stat()
        guard lstat(url.path, &info) == 0,
            info.st_mode & S_IFMT == S_IFDIR,
            info.st_uid == expectedUID
        else { return }
        _ = rmdir(url.path)
    }
}
