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

import CortaSFTP
import Foundation

extension SFTPBrowserModel {
    // MARK: - Pure helpers (the testable half)

    /// The row's kind from ATTRS's mode bits. No bits at all is displayed
    /// as a plain file — the common case for servers that omit ATTRS
    /// permissions — rather than as a spurious "other".
    nonisolated static func kind(ofPermissions permissions: UInt32?) -> Kind {
        guard let permissions else { return .file }
        switch permissions & 0o170000 {
        case 0o040000: return .directory
        case 0o120000: return .symlink
        case 0o100000: return .file
        default: return .other
        }
    }

    /// `drwxr-xr-x` — the `ls -l` rendering of a mode word, set-ID and
    /// sticky bits included.
    nonisolated static func permissionString(_ mode: UInt32) -> String {
        let type: Character =
            switch mode & 0o170000 {
            case 0o040000: "d"
            case 0o120000: "l"
            case 0o060000: "b"
            case 0o020000: "c"
            case 0o010000: "p"
            case 0o140000: "s"
            default: "-"
            }
        var result = String(type)
        // Read, write, execute, set-ID/sticky, and that bit's letter.
        struct Triple { var read, write, execute, special: UInt32; var letter: Character }
        let triples = [
            Triple(read: 0o400, write: 0o200, execute: 0o100, special: 0o4000, letter: "s"),  // owner, setuid
            Triple(read: 0o040, write: 0o020, execute: 0o010, special: 0o2000, letter: "s"),  // group, setgid
            Triple(read: 0o004, write: 0o002, execute: 0o001, special: 0o1000, letter: "t"),  // other, sticky
        ]
        for triple in triples {
            result.append(mode & triple.read != 0 ? "r" : "-")
            result.append(mode & triple.write != 0 ? "w" : "-")
            let execute = mode & triple.execute != 0
            if mode & triple.special != 0 {
                result.append(
                    execute ? triple.letter : Character(triple.letter.uppercased()))
            } else {
                result.append(execute ? "x" : "-")
            }
        }
        return result
    }

    /// Remote path joining — "/" is the only separator, and the root is
    /// the only directory that already ends in one.
    nonisolated static func joinPath(_ directory: String, _ name: String) -> String {
        directory == "/" ? "/\(name)" : "\(directory)/\(name)"
    }

    nonisolated static func parentPath(of path: String) -> String {
        let trimmed = normalized(path: path)
        guard let slash = trimmed.lastIndex(of: "/"), slash != trimmed.startIndex else {
            return "/"
        }
        return String(trimmed[trimmed.startIndex..<slash])
    }

    /// Strips a trailing slash, so `/usr/` and `/usr` are the same
    /// current-path display; the root survives.
    nonisolated static func normalized(path: String) -> String {
        var end = path.endIndex
        while end > path.startIndex {
            let previous = path.index(before: end)
            guard previous > path.startIndex, path[previous] == "/" else { break }
            end = previous
        }
        return String(path[..<end])
    }

    /// One keep-both candidate: `report.pdf` → `report 2.pdf` at attempt 1,
    /// `report 3.pdf` at 2; an extensionless name appends at the end.
    nonisolated static func keepBothCandidate(_ path: String, attempt: Int) -> String {
        let nsPath = path as NSString
        let directory = nsPath.deletingLastPathComponent
        let name = nsPath.lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        let `extension` = (name as NSString).pathExtension
        let base = `extension`.isEmpty ? name : stem
        let candidate = "\(base) \(attempt + 1)"
        let renamed = `extension`.isEmpty ? candidate : "\(candidate).\(`extension`)"
        return directory.isEmpty ? renamed : joinPath(directory, renamed)
    }

    /// "4.2 MB, modified 12 Sep 2026 …", or the unknown wording when the
    /// server did not say. MainActor, like the formatter it reads.
    static func describe(size: UInt64?, modified: Date?) -> String {
        let sizeText =
            size.map {
                formattedByteCount($0)
            } ?? L10n.text("sftp.size.unknown")
        guard let modified else { return sizeText }
        return L10n.format(
            "sftp.conflict.sizeAndTime", sizeText,
            Self.modificationFormatter.string(from: modified))
    }

    /// Preserve values outside the signed formatter's range without a trap
    /// or a misleading wrapped/clamped size.
    /// A running transfer's line: files for a folder, bytes of the total,
    /// speed, and time left — each part only once it is known, so a fresh
    /// transfer never shows a made-up rate.
    static func progressDetail(
        completed: UInt64, total: UInt64?, bytesPerSecond: Double?, remainingSeconds: Double?,
        files: (completed: Int, total: Int)? = nil
    ) -> String {
        var parts: [String] = []
        if let files {
            parts.append(L10n.format("sftp.transfer.files", files.completed, files.total))
        }
        if let total, total > 0 {
            parts.append(
                L10n.format(
                    "sftp.transfer.progressOf", formattedByteCount(min(completed, total)),
                    formattedByteCount(total)))
        } else {
            parts.append(formattedByteCount(completed))
        }
        if let bytesPerSecond, bytesPerSecond.isFinite, bytesPerSecond >= 1 {
            parts.append(
                L10n.format("sftp.transfer.rate", formattedByteCount(UInt64(bytesPerSecond))))
        }
        if let remainingSeconds, remainingSeconds.isFinite, remainingSeconds >= 0,
            let text = remainingFormatter.string(from: max(1, remainingSeconds.rounded(.up)))
        {
            parts.append(L10n.format("sftp.transfer.remaining", text))
        }
        return parts.joined(separator: " · ")
    }

    private static let remainingFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.maximumUnitCount = 2
        return formatter
    }()

    static func formattedByteCount(_ bytes: UInt64) -> String {
        guard let signed = Int64(exactly: bytes) else { return "\(bytes) B" }
        return ByteCountFormatter.string(fromByteCount: signed, countStyle: .file)
    }

    private static let modificationFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private nonisolated static var managedCopyLimitMessage: String {
        let limit = "\(RemoteEditCoordinator.maximumCopyBytes / (1024 * 1024)) MiB"
        let edit = L10n.text("sftp.action.edit")
        let download = L10n.text("sftp.action.download")
        return "\(edit) ≤ \(limit)  ·  > \(limit) → \(download)"
    }

    /// The typed error categories, each in its own words — an auth failure
    /// is not "the host is unreachable", and neither is a generic "error".
    nonisolated static func errorMessage(_ error: SFTPError, host key: String) -> String {
        let host = SSHTarget.displayName(forKey: key)
        switch error {
        case .server(let status):
            if status.code == .permissionDenied {
                return L10n.format("sftp.error.permissionDenied", host, peerText(status.messageString))
            }
            return L10n.format(
                "sftp.error.server", host, Int(status.code.rawValue), peerText(status.messageString))
        case .transport(let transport):
            switch transport {
            case .authenticationFailed(let diagnostics):
                return L10n.format(
                    "sftp.error.authentication", host, trimmedDiagnostics(diagnostics))
            case .hostUnreachable(let diagnostics):
                return L10n.format(
                    "sftp.error.unreachable", host, trimmedDiagnostics(diagnostics))
            case .hostKeyUnverified(let diagnostics):
                return L10n.format("sftp.error.hostKey", host, trimmedDiagnostics(diagnostics))
            case .subprocessFailed(let code, let diagnostics):
                return L10n.format(
                    "sftp.error.subprocess", host, code, trimmedDiagnostics(diagnostics))
            case .spawnFailed(let code):
                return L10n.format("sftp.error.spawn", code)
            case .executablePathNotAbsolute:
                return L10n.text("sftp.error.spawnPath")
            case .ioFailed(let code):
                return L10n.format("sftp.error.channel", host, code)
            case .closed, .connectionLost:
                return L10n.format("sftp.error.connectionLost", host)
            case .operationTimedOut:
                return L10n.format("sftp.error.operationTimedOut", host)
            }
        case .protocolViolation(let detail):
            return L10n.format("sftp.error.protocol", host, peerText(detail))
        case .cancelled:
            return L10n.text("sftp.transfer.cancelled")
        case .destinationConflict(let path):
            return L10n.format("sftp.error.conflict", peerText(path))
        case .localIOFailed("download size limit", EFBIG):
            return managedCopyLimitMessage
        case .localIOFailed(let operation, let code):
            return L10n.format("sftp.error.localIO", operation, code)
        case .sourceStagingConflict(let relativePath):
            return L10n.format("sftp.error.sourceStagingConflict", peerText(relativePath))
        case .sourceChanged(let path):
            return L10n.format("sftp.error.sourceChanged", peerText(path))
        case .replaceIncomplete(let destination, let previousCopy, let newCopy):
            return L10n.format(
                "sftp.error.replaceIncomplete", peerText(destination), peerText(previousCopy), peerText(newCopy))
        }
    }

    /// The ssh stderr tail, trimmed of its trailing newlines for display.
    /// A failed connection as the browser's failure panel says it.
    nonisolated struct ConnectFailure: Equatable {
        var symbol: String
        var title: String
        var body: String
        /// The whole message, ssh's diagnostics included.
        var details: String
    }

    /// The kind of failure in a sentence; what ssh said goes to Details.
    nonisolated static func connectFailure(_ error: SFTPError, host key: String) -> ConnectFailure {
        let host = SSHTarget.displayName(forKey: key)
        let details = errorMessage(error, host: key)
        let unopened = L10n.format("sftp.failure.unopened.title", host)
        switch error {
        case .transport(.authenticationFailed):
            return .init(symbol: "lock.slash", title: L10n.format("sftp.failure.auth.title", host),
                         body: L10n.text("sftp.failure.auth.body"), details: details)
        case .transport(.hostUnreachable):
            return .init(symbol: "wifi.exclamationmark", title: L10n.format("sftp.failure.unreachable.title", host),
                         body: L10n.text("sftp.failure.unreachable.body"), details: details)
        case .transport(.hostKeyUnverified):
            return .init(symbol: "exclamationmark.shield", title: L10n.format("sftp.failure.hostKey.title", host),
                         body: L10n.text("sftp.failure.hostKey.body"), details: details)
        case .transport(.subprocessFailed(let code, _)):
            return .init(symbol: "exclamationmark.triangle", title: unopened,
                         body: L10n.format("sftp.failure.subprocess.body", Int(code)), details: details)
        case .transport(.closed), .transport(.connectionLost):
            return .init(symbol: "network.slash", title: L10n.format("failure.title.connectionLost.host", host),
                         body: L10n.text("sftp.failure.lost.body"), details: details)
        case .transport(.operationTimedOut):
            return .init(symbol: "clock", title: details,
                         body: L10n.text("sftp.failure.lost.body"), details: details)
        case .transport(.spawnFailed), .transport(.executablePathNotAbsolute):
            return .init(symbol: "exclamationmark.triangle", title: L10n.text("sftp.failure.spawn.title"),
                         body: L10n.text("sftp.failure.spawn.body"), details: details)
        default:
            return .init(symbol: "exclamationmark.triangle", title: unopened,
                         body: L10n.text("sftp.failure.server.body"), details: details)
        }
    }

    /// A server's pre-authentication banner reaches ssh's stderr, so this is
    /// the far end's text too: cleaned line by line, and its end kept, since
    /// ssh says what went wrong last.
    nonisolated static func trimmedDiagnostics(_ diagnostics: String) -> String {
        let cleaned = replacingConcealedScalars(in: diagnostics, with: "\u{FFFD}", keepingNewlines: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.unicodeScalars.count > peerTextLimit else { return cleaned }
        return "…" + String(String.UnicodeScalarView(cleaned.unicodeScalars.suffix(peerTextLimit)))
    }

    /// Narrowing for plain `catch` clauses: this toolchain binds a
    /// catch-all's `error` as `any Error` even when the do-block only
    /// throws `SFTPError` (and warns on the always-true typed catch
    /// instead). Anything that is not an `SFTPError` here is a bug in the
    /// client, reported as a violation rather than dropped — except a bare
    /// `CancellationError`, which means exactly one thing.
    nonisolated static func sftpError(_ error: any Error) -> SFTPError {
        if error is CancellationError { return .cancelled }
        return (error as? SFTPError) ?? .protocolViolation("\(error)")
    }
}
