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
import ImageIO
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

    /// Keep device labels in UI exports only. Limit bytes even for long CJK
    /// names and treat separators and formatting controls as word breaks.
    static func desktopCapture(deviceName: String?, android: Bool, video: Bool) -> URL {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        var label = ""
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_()"))
        for scalar in (deviceName ?? "").precomposedStringWithCanonicalMapping.unicodeScalars {
            if label.utf8.count + scalar.utf8.count > 96 { break }
            if allowed.contains(scalar) {
                label.unicodeScalars.append(scalar)
            } else if !label.isEmpty, !label.hasSuffix("-") {
                label.append("-")
            }
        }
        label = label.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        let platform = android ? "Android" : "Simulator"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let prefix = label.isEmpty ? platform : "\(platform)-\(label)"
        let name = "Corta-\(prefix)-\(stamp)-\(UUID().uuidString.prefix(8))"
        return desktop.appendingPathComponent(name).appendingPathExtension(video ? "mp4" : "png")
    }

    /// Returns a unique PNG destination URL inside this run's `0700` temp directory.
    func makeUniqueScreenshotURL() throws -> URL {
        let directory = try ensureDirectory()
        pruneCaptures(in: directory)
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

    func makeFrameURL() throws -> URL {
        URL(fileURLWithPath: try ensureDirectory(), isDirectory: true)
            .appendingPathComponent("frame-" + UUID().uuidString + ".png")
    }

    /// Only prune private captures. Explicit exports belong to the developer.
    private func pruneCaptures(in directory: String) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: directory), includingPropertiesForKeys: Array(keys))) ?? []
        var total = 0
        struct Capture {
            let url: URL
            let created: Date
            let size: Int
        }
        let captures = files.compactMap { file -> Capture? in
            guard file.lastPathComponent.hasPrefix("shot-"), file.pathExtension == "png",
                let values = try? file.resourceValues(forKeys: keys),
                let date = values.creationDate, let size = values.fileSize else { return nil }
            return Capture(url: file, created: date, size: size)
        }.sorted { $0.created > $1.created }
        for (index, item) in captures.enumerated() {
            total += item.size
            if index >= 63 || total > 224 * 1024 * 1024 || item.created.timeIntervalSinceNow < -86400 {
                try? FileManager.default.removeItem(at: item.url)
            }
        }
    }

    static func dimensions(_ png: Data) throws -> (width: Int, height: Int) {
        guard png.count <= 32 * 1024 * 1024, png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
            let source = CGImageSourceCreateWithData(png as CFData, nil),
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = info[kCGImagePropertyPixelWidth] as? Int,
            let height = info[kCGImagePropertyPixelHeight] as? Int,
            (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_777_216,
            CGImageSourceGetStatus(source) == .statusComplete
        else { throw CortaIPCError(code: "INVALID_IMAGE", message: "Missing, invalid or oversized PNG.") }
        return (width, height)
    }

    /// Pin the resolved parent directory and publish a completed private file atomically.
    /// RENAME_EXCL rejects any concurrent creator, including a symlink.
    static func publish(_ data: Data, to url: URL) throws {
        try Task.checkCancellation()
        func failure(_ code: Int32) -> CortaIPCError {
            CortaIPCError(code: "OUTPUT_FAILED",
                message: "Cannot create \(url.path) (\(String(cString: strerror(code)))).")
        }
        // Foundation may shorten /private/var and /private/tmp when standardizing.
        var parent = url.deletingLastPathComponent().path
        if ["/var", "/tmp"].contains(parent) || parent.hasPrefix("/var/") || parent.hasPrefix("/tmp/") {
            parent = "/private" + parent
        }
        let directory = open(parent, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { throw failure(errno) }
        defer { close(directory) }
        let name = ".corta-" + UUID().uuidString
        let fd = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure(errno) }
        defer { unlinkat(directory, name, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        try Task.checkCancellation()
        guard renameatx_np(directory, name, directory, url.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw failure(errno)
        }
    }

    struct Screenshot: Sendable {
        let path: String
        let width: Int
        let height: Int
    }

    static func saveScreenshot(_ data: Data, outputPath: String?) throws -> SimulatorTempStorage.Screenshot {
        let size = try dimensions(data)
        let url = try outputPath.map { try validateOutputPath($0) } ?? shared.makeUniqueScreenshotURL()
        try publish(data, to: url)
        return Screenshot(path: url.path, width: size.width, height: size.height)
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
        fileExtension: String = "png",
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        temporaryDirectory: String = NSTemporaryDirectory()
    ) throws -> URL {
        let expanded = try expandedPath(rawPath)

        let candidateURL = URL(fileURLWithPath: expanded).standardizedFileURL
        // Reject symlink at the target itself before resolving parent.
        var targetInfo = stat()
        guard candidateURL.pathExtension.lowercased() == fileExtension,
            !candidateURL.lastPathComponent.hasPrefix("."), lstat(candidateURL.path, &targetInfo) != 0, errno == ENOENT
        else {
            throw CortaIPCError(code: "INVALID_OUTPUT_PATH", message: "Choose a new .\(fileExtension) file.")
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

        if resolvedFile.pathComponents.contains(where: { $0.hasPrefix(".") }) {
            throw CortaIPCError(code: "INVALID_OUTPUT_PATH", message: "Hidden configuration paths are not allowed.")
        }
        return resolvedFile
    }

    private static func expandedPath(_ rawPath: String) throws -> String {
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
        return expanded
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
