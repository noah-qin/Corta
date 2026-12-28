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
import Synchronization

/// Per-session startup wrappers source the user's files, then the bundled hooks.
/// No edits to ~/.zshrc. ZDOTDIR is restored before the user's .zshrc runs.
nonisolated enum ZshBootstrap {
    private static let folders = Mutex<Set<URL>>([])
    static func removeGeneratedFiles() {
        let generated = folders.withLock { folders in
            let generated = folders
            folders.removeAll()
            return generated
        }
        for folder in generated { try? FileManager.default.removeItem(at: folder) }
    }

    /// One session's folder, once its shell no longer needs it: a spawn
    /// that failed, or a session that ended. Every tab, fallback rung and
    /// reconnect makes one, and a long-running app kept them all until quit.
    static func remove(_ folder: URL) {
        guard folders.withLock({ $0.remove(folder) }) != nil else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Folders a run that never reached `removeGeneratedFiles` — a crash, a
    /// force quit — left behind. Only day-old ones: the development and
    /// release builds share the temporary directory, and the other may be
    /// starting a shell from a fresh folder right now.
    nonisolated static func removeStaleFolders(
        in directory: URL = FileManager.default.temporaryDirectory, now: Date = Date()
    ) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(folderPrefix) {
            let url = directory.appendingPathComponent(name)
            guard let modified = (try? fileManager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                now.timeIntervalSince(modified) > staleAge
            else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    nonisolated static let folderPrefix = "corta-zsh-"
    nonisolated static let staleAge: TimeInterval = 24 * 3600
    static func environment(_ original: [String: String], executable: String, arguments: [String]) -> [String: String] {
        prepare(original, executable: executable, arguments: arguments).environment
    }

    /// The child's environment; the wrapper folder it points zsh at, for
    /// `remove(_:)` once the session no longer needs it; and the token the
    /// shell-suggestion widgets put before their reports, for the
    /// session's `Terminal`. Both nil when the shell is not a login zsh or
    /// the folder could not be written.
    struct Prepared {
        var environment: [String: String]
        var folder: URL?
        var token: String?
    }

    static func prepare(
        _ original: [String: String], executable: String, arguments: [String],
        directoryCompletion: Bool = true, historySuggestions: Bool = true,
        extraPathDirectory: String? = nil, privateSession: Bool = false
    ) -> Prepared {
        guard (executable as NSString).lastPathComponent == "zsh",
            arguments == ["-l"] || arguments.isEmpty else { return Prepared(environment: original) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(folderPrefix + UUID().uuidString)
        // A shell variable, never exported: no command the shell runs, and
        // nothing a remote host prints, can learn it.
        let token = UUID().uuidString
        // Write on a probe thread and wait at most `writeTimeout`. During
        // restore the spawn worker waits while the main thread shows the layout.
        // A folder that comes too late is removed, and the shell starts
        // without the integration rather than the pane waiting.
        let removeLate: @Sendable (Bool) -> Void = { late in
            if late { try? FileManager.default.removeItem(at: folder) }
        }
        let written = PathProbe.answer(timeout: writeTimeout, abandoned: removeLate) {
            writeFolder(
                folder, token: token, directoryCompletion: directoryCompletion,
                historySuggestions: historySuggestions, extraPathDirectory: extraPathDirectory,
                privateSession: privateSession)
        }
        guard written == true else { return Prepared(environment: original) }
        folders.withLock { _ = $0.insert(folder) }
        let userDirectory = original["ZDOTDIR"] ?? original["HOME"] ?? NSHomeDirectory()
        var env = original
        env["CORTA_USER_ZDOTDIR"] = userDirectory
        env["CORTA_USER_ZDOTDIR_SET"] = original["ZDOTDIR"] == nil ? "0" : "1"
        env["ZDOTDIR"] = folder.path
        return Prepared(environment: env, folder: folder, token: token)
    }

    /// How long a spawn waits for its wrapper files.
    nonisolated static let writeTimeout: DispatchTimeInterval = .seconds(1)

    /// The folder and its files, owner-only; false, with nothing left
    /// behind, when any of it could not be written.
    nonisolated private static func writeFolder(
        _ folder: URL, token: String, directoryCompletion: Bool, historySuggestions: Bool,
        extraPathDirectory: String? = nil, privateSession: Bool = false
    ) -> Bool {
        let fileManager = FileManager.default
        // Quotes are generated by the application, not by a terminal report.
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        do {
            try fileManager.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let hook = folder.appendingPathComponent("corta.zsh")
            try PrivateFile.write(Data(ShellIntegrationScript.script(for: .zsh).utf8), to: hook)
            let restore =
                "if [[ $CORTA_USER_ZDOTDIR_SET == 1 ]]; then ZDOTDIR=\"$CORTA_USER_ZDOTDIR\"; else unset ZDOTDIR; fi\n"
            let capture =
                "export CORTA_USER_ZDOTDIR=\"${ZDOTDIR:-$HOME}\"\nexport CORTA_USER_ZDOTDIR_SET=\"${+ZDOTDIR}\"\n"
            for file in [".zshenv", ".zprofile"] {
                let script =
                    restore + "[[ -r \"${ZDOTDIR:-$HOME}/\(file)\" ]] && source \"${ZDOTDIR:-$HOME}/\(file)\"\n"
                    + capture
                    + "ZDOTDIR=\(quote(folder.path))\n"
                try PrivateFile.write(Data(script.utf8), to: folder.appendingPathComponent(file))
            }
            // macOS's /etc/zshrc runs between the wrappers, while ZDOTDIR
            // still names this folder, and sets HISTFILE from it: history
            // went here and was deleted with the folder. Pointed back at the
            // user's directory unless their own files chose another.
            let disableHistory = privateSession ? "HISTFILE=/dev/null\nSAVEHIST=0\n" : ""
            let history = privateSession ? disableHistory :
                "[[ $HISTFILE == \(quote(folder.appendingPathComponent(".zsh_history").path)) ]]"
                + " && HISTFILE=\"${ZDOTDIR:-$HOME}/.zsh_history\"\n"
            let secret =
                "typeset -g __corta_cd_token=\(token) __corta_cd_enabled=\(directoryCompletion ? 1 : 0)"
                + " __corta_history_enabled=\(historySuggestions ? 1 : 0)\n"
            var extraPathLine = ""
            if let extraPathDirectory, !extraPathDirectory.isEmpty {
                let quotedPath = quote(extraPathDirectory)
                extraPathLine = "case \":$PATH:\" in *:\(quotedPath):*) ;; *) "
                    + "export PATH=\"$PATH:\(quotedPath)\" ;; esac\n"
            }
            var zshrcScript =
                restore + history + secret
                + "unset CORTA_USER_ZDOTDIR CORTA_USER_ZDOTDIR_SET\n"
                + "[[ -r \"${ZDOTDIR:-$HOME}/.zshrc\" ]] && source \"${ZDOTDIR:-$HOME}/.zshrc\"\n"
                + disableHistory + extraPathLine
                + "source \(quote(hook.path))\n"
            if privateSession {
                // Login zsh runs .zlogin after .zshrc. Let it see the user's
                // own ZDOTDIR, then reapply the history policy before input.
                let login = restore + "unset CORTA_USER_ZDOTDIR CORTA_USER_ZDOTDIR_SET\n"
                    + "[[ -r \"${ZDOTDIR:-$HOME}/.zlogin\" ]] && source \"${ZDOTDIR:-$HOME}/.zlogin\"\n"
                    + disableHistory
                try PrivateFile.write(Data(login.utf8), to: folder.appendingPathComponent(".zlogin"))
                zshrcScript += "if [[ -o login && -o rcs ]]; then\n" + capture + "ZDOTDIR=\(quote(folder.path))\nfi\n"
            }
            try PrivateFile.write(Data(zshrcScript.utf8), to: folder.appendingPathComponent(".zshrc"))
            return true
        } catch {
            try? fileManager.removeItem(at: folder)
            return false
        }
    }
}
