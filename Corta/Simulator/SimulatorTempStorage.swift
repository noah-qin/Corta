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

import CortaIPC
import Darwin
import Foundation
import Security
import Synchronization

/// Manages Corta's per-run private temporary directory (`0700`) for simulator
/// screenshots, plus safe path validation when `--out` is supplied.
///
/// The directory is created lazily on the first screenshot, deleted whenever
/// `simulator-cli` is turned off or the app quits, and orphaned directories
/// from dead PIDs are pruned on launch.
nonisolated final class SimulatorTempStorage: @unchecked Sendable {
    static let shared = SimulatorTempStorage()
    static let directoryPrefix = "c-sim."

    private let baseDirectory: String
    private let currentDirectory = Mutex<String?>(nil)

    init(baseDirectory: String = NSTemporaryDirectory()) {
        self.baseDirectory = baseDirectory
    }

    deinit {
        cleanUpCurrentRun()
    }

    /// Returns a unique PNG destination URL inside this run's `0700` temp directory.
    func makeUniqueScreenshotURL() throws -> URL {
        let directory = try ensureDirectory()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())
        var bytes = [UInt8](repeating: 0, count: 3)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let suffix: String
        if status == errSecSuccess {
            suffix = bytes.map { String(format: "%02x", $0) }.joined()
        } else {
            suffix = String(UUID().uuidString.prefix(6)).lowercased()
        }
        return URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent("shot-\(timestamp)-\(suffix).png")
    }

    /// Returns a single reused PNG path inside this run's `0700` temp directory
    /// for live sidebar preview polling (cleaned up on disable or quit).
    func makePreviewImageURL() throws -> URL {
        let directory = try ensureDirectory()
        return URL(fileURLWithPath: directory, isDirectory: true)
            .appendingPathComponent("preview.png")
    }

    /// Removes the current run's temporary screenshot directory, if created.
    func cleanUpCurrentRun() {
        let path = currentDirectory.withLock { path -> String? in
            defer { path = nil }
            return path
        }
        guard let path else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Removes orphaned `c-sim.<pid>.<6chars>` directories whose owning process
    /// no longer exists. Leaves live processes (such as a concurrent dev build) untouched.
    static func pruneAbandoned(in baseDirectory: String = NSTemporaryDirectory()) {
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: baseDirectory)) ?? []
        where name.hasPrefix(directoryPrefix) {
            let parts = name.dropFirst(directoryPrefix.count).split(separator: ".", maxSplits: 1)
            guard parts.count == 2, parts[1].count == 6,
                let pid = Int32(parts[0]), pid > 0, kill(pid, 0) == -1, errno == ESRCH
            else { continue }
            let path = (baseDirectory as NSString).appendingPathComponent(name)
            var info = stat()
            guard lstat(path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR
            else { continue }
            try? manager.removeItem(atPath: path)
        }
    }

    /// Validates a user- or agent-supplied screenshot output path.
    /// Rejects control chars, symlinks, directories, sensitive dotfiles/dirs,
    /// missing or unwritable parents, and locations outside allowed roots.
    static func validateOutputPath(
        _ rawPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        temporaryDirectory: String = NSTemporaryDirectory()
    ) throws -> URL {
        guard !rawPath.isEmpty else {
            throw CortaIPCError(code: "INVALID_OUTPUT_PATH", message: "Output path must not be empty.")
        }
        for scalar in rawPath.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            throw CortaIPCError(
                code: "INVALID_OUTPUT_PATH",
                message: "Output path must not contain control characters.")
        }
        let expanded = (rawPath as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw CortaIPCError(
                code: "INVALID_OUTPUT_PATH",
                message: "Output path must be an absolute path.")
        }

        let candidateURL = URL(fileURLWithPath: expanded).standardizedFileURL
        // Reject symlink at the target itself before resolving parent.
        var targetInfo = stat()
        if lstat(candidateURL.path, &targetInfo) == 0 {
            let kind = targetInfo.st_mode & S_IFMT
            if kind == S_IFLNK {
                throw CortaIPCError(
                    code: "INVALID_OUTPUT_PATH",
                    message: "Refusing to write screenshot through a symbolic link.")
            }
            if kind == S_IFDIR {
                throw CortaIPCError(
                    code: "INVALID_OUTPUT_PATH",
                    message: "Output path is a directory, expected a file path.")
            }
        }

        let parentURL = candidateURL.deletingLastPathComponent()
        var parentInfo = stat()
        guard stat(parentURL.path, &parentInfo) == 0, parentInfo.st_mode & S_IFMT == S_IFDIR else {
            throw CortaIPCError(
                code: "INVALID_OUTPUT_PATH",
                message: "Parent directory does not exist: \(parentURL.path)")
        }
        guard access(parentURL.path, W_OK | X_OK) == 0 else {
            throw CortaIPCError(
                code: "INVALID_OUTPUT_PATH",
                message: "Parent directory is not writable: \(parentURL.path)")
        }

        let resolvedParent = parentURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedFile = resolvedParent.appendingPathComponent(candidateURL.lastPathComponent)

        let allowedRoots = [
            homeDirectory.resolvingSymlinksInPath().standardizedFileURL.path,
            URL(fileURLWithPath: temporaryDirectory, isDirectory: true)
                .resolvingSymlinksInPath().standardizedFileURL.path,
            URL(fileURLWithPath: "/private/tmp", isDirectory: true).path,
            URL(fileURLWithPath: "/tmp", isDirectory: true).path,
        ]
        let filePath = resolvedFile.path
        let isInsideAllowedRoot = allowedRoots.contains { root in
            let normalized = root.hasSuffix("/") ? String(root.dropLast()) : root
            return filePath.hasPrefix(normalized + "/")
        }
        guard isInsideAllowedRoot else {
            throw CortaIPCError(
                code: "INVALID_OUTPUT_PATH",
                message: "Screenshot output path must be inside your home directory or temporary folder.")
        }

        let fileName = resolvedFile.lastPathComponent.lowercased()
        let deniedNames: Set<String> = [
            ".zshrc", ".zshenv", ".zprofile", ".zlogin",
            ".bashrc", ".bash_profile", ".bash_login", ".profile",
            ".gitconfig", ".netrc", ".env",
        ]
        if deniedNames.contains(fileName) {
            throw CortaIPCError(
                code: "INVALID_OUTPUT_PATH",
                message: "Refusing to overwrite sensitive file '\(resolvedFile.lastPathComponent)'.")
        }
        let deniedFragments = ["/.ssh/", "/.config/corta/", "/.aws/", "/.gnupg/"]
        if deniedFragments.contains(where: { filePath.contains($0) }) {
            throw CortaIPCError(
                code: "INVALID_OUTPUT_PATH",
                message: "Refusing to write screenshot inside a sensitive configuration directory.")
        }

        return resolvedFile
    }

    private func ensureDirectory() throws -> String {
        try currentDirectory.withLock { existing in
            if let existing, FileManager.default.fileExists(atPath: existing) {
                return existing
            }
            let template = (baseDirectory as NSString)
                .appendingPathComponent("\(Self.directoryPrefix)\(getpid()).XXXXXX")
            var buffer = Array(template.utf8CString)
            guard let made = mkdtemp(&buffer) else {
                throw CortaIPCError(
                    code: "TEMP_DIR_FAILED",
                    message: "Failed to create temporary screenshot directory.")
            }
            let directory = String(cString: made)
            chmod(directory, 0o700)
            existing = directory
            return directory
        }
    }
}
