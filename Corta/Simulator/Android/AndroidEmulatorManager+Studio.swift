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

import AppKit
import CoreGraphics
import CortaIPC
import Darwin
import Foundation
import ImageIO
import os
import Synchronization

nonisolated extension AndroidEmulatorManager {
    /// Paths whose changes mean Android Studio added, renamed, deleted, or
    /// reconfigured an AVD, or installed a new official skin.
    ///
    /// Watching only the AVD root misses edits inside `Name.avd/config.ini`,
    /// which is where Studio stores the display name and the device skin.
    static func studioSyncWatchURLs(
        avdRoot: URL?,
        skinRoots: [URL],
        fileManager: FileManager = .default
    ) -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        func add(_ url: URL) {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { return }
            urls.append(URL(fileURLWithPath: path))
        }
        func addExistingOrAncestor(_ url: URL) {
            if fileManager.fileExists(atPath: url.path) {
                add(url)
                return
            }
            var ancestor = url.deletingLastPathComponent()
            while ancestor.pathComponents.count > 1, !fileManager.fileExists(atPath: ancestor.path) {
                ancestor = ancestor.deletingLastPathComponent()
            }
            if fileManager.fileExists(atPath: ancestor.path) { add(ancestor) }
        }

        if let avdRoot {
            addExistingOrAncestor(avdRoot)
            if let entries = try? fileManager.contentsOfDirectory(
                at: avdRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            {
                for entry in entries {
                    if entry.pathExtension == "ini" {
                        add(entry)
                        if let text = try? String(contentsOf: entry, encoding: .utf8),
                            let explicit = parseIniProperties(text)["path"], !explicit.isEmpty
                        {
                            let avdDir = URL(fileURLWithPath: explicit, isDirectory: true)
                            addExistingOrAncestor(avdDir)
                            let config = avdDir.appendingPathComponent("config.ini")
                            if fileManager.fileExists(atPath: config.path) { add(config) }
                        }
                    } else if entry.lastPathComponent.hasSuffix(".avd") {
                        add(entry)
                        let config = entry.appendingPathComponent("config.ini")
                        if fileManager.fileExists(atPath: config.path) { add(config) }
                    }
                }
            }
        }
        for root in skinRoots {
            addExistingOrAncestor(root)
        }
        return urls
    }

    /// Watches Android Studio's AVD files and official skin folders. The
    /// returned watcher re-arms itself after each change, including atomic
    /// replacements of `config.ini`.
    static func startStudioSyncWatcher(
        onChange: @escaping @Sendable () -> Void
    ) -> AndroidStudioSyncWatcher {
        let watcher = AndroidStudioSyncWatcher(onChange: onChange)
        watcher.start()
        return watcher
    }
}
