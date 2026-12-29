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
import CortaTerminal
import Foundation

extension SFTPBrowserModel {
    private func reportProjectFailure(_ destination: String, reason: String) {
        func shortFolder(_ path: String) -> String {
            let parts = path.split(separator: "/")
            guard parts.count > 2 else { return Self.peerText(path) }
            return Self.peerText("…/" + parts.suffix(2).joined(separator: "/"))
        }
        listingError = L10n.format(
            "project.listingFailure", Self.peerText(destination), Self.peerText(currentPath), reason)
        if shortFolder(destination) != shortFolder(currentPath) {
            projectListingSummary = L10n.format(
                "project.listingFailure", shortFolder(destination), shortFolder(currentPath), reason)
        }
    }

    // MARK: - Navigation

    /// The path field's commit. Absolute paths only — relative input is
    /// rejected with its own message rather than resolved against a base
    /// the user cannot see.
    func navigate(to path: String) {
        guard client != nil, connectionState == .connected else { return }
        guard path.hasPrefix("/") else {
            listingError = L10n.text("sftp.path.notAbsolute")
            return
        }
        load(path)
    }

    func navigateInto(_ entry: Entry) {
        guard entry.kind == .directory else { return }
        load(Self.joinPath(currentPath, entry.name))
    }

    func navigateUp() {
        guard currentPath != "/" else { return }
        load(Self.parentPath(of: currentPath))
    }

    func navigateBack() {
        guard connectionState == .connected, let previous = backStack.last else { return }
        load(previous, history: .back)
    }

    func navigateForward() {
        guard connectionState == .connected, let next = forwardStack.last else { return }
        load(next, history: .forward)
    }

    func refresh() {
        guard connectionState == .connected else { return }
        load(currentPath, history: .none)
    }

    /// The visible directory and an in-flight destination can each have
    /// a stale snapshot. Wait for navigation to settle before choosing one.
    func uploadFinished(in directory: String) {
        guard directory.utf8.elementsEqual(currentPath.utf8)
            || loadingPath?.utf8.elementsEqual(directory.utf8) == true else { return }
        dirtyDirectories.insert(Data(directory.utf8))
        if !isLoading { scheduleUploadRefresh() }
    }

    private func scheduleUploadRefresh() {
        let path = currentPath
        dirtyDirectories.formIntersection([Data(path.utf8)])
        guard !dirtyDirectories.isEmpty, uploadRefresh == nil else { return }
        let connection = connectionGeneration
        uploadRefresh = Task { [weak self, waitForUploadBurst] in
            do { try await waitForUploadBurst() } catch { return }
            guard !Task.isCancelled, let self, connectionGeneration == connection,
                currentPath.utf8.elementsEqual(path.utf8), !isLoading
            else { return }
            uploadRefresh = nil
            refresh()
        }
    }

    /// How a listing moves the history: a new visit clears Forward, Back
    /// and Forward trade one entry between the stacks, a refresh does
    /// neither. Applied only once the listing succeeds, so a directory
    /// that failed to open is never a step to go back to.
    private enum HistoryMove { case visit, back, forward, none }

    /// At most this many steps back; a long session's walk is not kept whole.
    private static let historyLimit = 50

    /// The listed folder becomes the current one, and Back and Forward
    /// follow how it was reached.
    private func moveTo(_ destination: String, history: HistoryMove, originalField: String) {
        if !destination.utf8.elementsEqual(currentPath.utf8) {
            receptionNotice = nil
            selection.removeAll()
            switch history {
            case .visit:
                backStack.append(currentPath)
                forwardStack.removeAll()
            case .back:
                backStack.removeLast()
                forwardStack.append(currentPath)
            case .forward:
                forwardStack.removeLast()
                backStack.append(currentPath)
            case .none:
                break
            }
            if backStack.count > Self.historyLimit {
                backStack.removeFirst(backStack.count - Self.historyLimit)
            }
        }
        currentPath = destination
        if projectDirectory != nil { projectDirectory = destination }
        if history != .none, pathField.utf8.elementsEqual(originalField.utf8) { pathField = currentPath }
    }

    private func load(_ path: String, history: HistoryMove = .visit) {
        guard let client else { return }
        let destination = Self.normalized(path: path)
        let originalField = pathField
        uploadRefresh?.cancel()
        uploadRefresh = nil
        // This request covers earlier writes to its destination. Retain
        // writes to the current path in case the navigation fails.
        let changingDirectory = !destination.utf8.elementsEqual(currentPath.utf8)
        dirtyDirectories.formIntersection([Data(currentPath.utf8)])
        dirtyDirectories.remove(Data(destination.utf8))
        loadingPath = destination
        isLoading = true
        listingError = nil
        directoryGeneration += 1
        let generation = directoryGeneration
        // The answer it waits for no longer matters; on a slow or hung server
        // the request would otherwise hold a place in the window until it came.
        loadTask?.cancel()
        loadTask = Task {
            let deadline = directoryDeadline(client: client, directory: generation)
            defer { deadline.cancel() }
            do {
                let listing = try await client.listDirectory(path: path)
                deadline.cancel()
                guard generation == directoryGeneration else { return }
                await applyEntries(listing, changingDirectory: changingDirectory) {
                    moveTo(destination, history: history, originalField: originalField)
                }
                guard generation == directoryGeneration else { return }
                updateTitle()
                await refreshVolume()
            } catch {
                guard generation == directoryGeneration else { return }
                let failure = Self.sftpError(error)
                switch failure {
                case .transport, .protocolViolation:
                    lostConnection(failure, client: client)
                    return
                default:
                    let reason = Self.errorMessage(failure, host: host ?? "")
                    if let projectDirectory, projectDirectory.utf8.elementsEqual(destination.utf8) {
                        reportProjectFailure(destination, reason: reason)
                    } else {
                        listingError = reason
                    }
                }
                discardFailedStep(history, destination: destination)
            }
            guard generation == directoryGeneration else { return }
            loadingPath = nil
            isLoading = false
            scheduleUploadRefresh()
        }
    }

    /// Drop a failed step so Back and Forward can reach the folders beyond it.
    private func discardFailedStep(_ history: HistoryMove, destination: String) {
        if history == .back, backStack.last?.utf8.elementsEqual(destination.utf8) == true {
            backStack.removeLast()
        }
        if history == .forward, forwardStack.last?.utf8.elementsEqual(destination.utf8) == true {
            forwardStack.removeLast()
        }
    }

    func refreshVolume() async {
        guard let client else { return }
        let connection = connectionGeneration
        let directory = directoryGeneration
        let deadline = directoryDeadline(client: client, directory: directory)
        defer { deadline.cancel() }
        do {
            let info = try await client.volumeInfo(path: currentPath)
            guard connection == connectionGeneration, directory == directoryGeneration else { return }
            if let info {
                volumeStatus = Self.volumeStatus(for: info)
            } else {
                volumeStatus = .unsupported
            }
        } catch {
            guard connection == connectionGeneration, directory == directoryGeneration else { return }
            let failure = Self.sftpError(error)
            if failure.isRetryableTransportFailure {
                lostConnection(failure, client: client)
                return
            }
            // Capacity is a nicety, not the listing: a failed statvfs
            // leaves the status line silent rather than replacing the
            // directory with an error.
            volumeStatus = .unknown
        }
    }

    /// Peer counters may use all 64 bits; invalid aggregates are unknown.
    /// `struct statvfs` counts blocks in units of `f_frsize`, not `f_bsize`.
    /// They differ on APFS — a 1 MiB block, a 4 KiB fragment — and reading
    /// the counts in blocks put a 650 GB Mac's free space at 168 TB. A
    /// server that reports no fragment size gets the block size.
    static func volumeStatus(for info: SFTPVolumeInfo) -> VolumeStatus {
        let unit = info.fragmentSize > 0 ? info.fragmentSize : info.blockSize
        let total = info.blocks.multipliedReportingOverflow(by: unit)
        let free = info.blocksAvailable.multipliedReportingOverflow(by: unit)
        guard !total.overflow, !free.overflow, free.partialValue <= total.partialValue else {
            return .unknown
        }
        return .available(free: free.partialValue, total: total.partialValue)
    }

    /// A remote name as the browser shows it. The server chose it, and a
    /// right-to-left override makes `invoice\u{202E}fdp.sh` read as
    /// `invoicehs.pdf`: controls and the scalars the grid also replaces
    /// (`ConcealingScalars`) show as U+FFFD. The name sent back is unchanged.
    nonisolated static func displayName(_ name: String) -> String {
        replacingConcealedScalars(in: name, with: "\u{FFFD}")
    }

    /// What a dialog or an error line shows of the far end's words — a STATUS
    /// message, a file name, a path: `displayName`'s rule, and bounded, in
    /// scalars, since a frame can carry a megabyte of them and combining marks
    /// make one character as long as anyone likes. Never for a name that will
    /// be sent back.
    nonisolated static let peerTextLimit = 2048

    nonisolated static func peerText(_ text: String, limit: Int = peerTextLimit) -> String {
        let cleaned = replacingConcealedScalars(in: text, with: "\u{FFFD}")
        guard cleaned.unicodeScalars.count > limit else { return cleaned }
        return String(String.UnicodeScalarView(cleaned.unicodeScalars.prefix(limit))) + "…"
    }

    /// A remote name as a local file is called: the same scalars become `_`,
    /// so Finder never shows a reordered or hidden extension either.
    nonisolated static func localFileName(_ name: String) -> String {
        replacingConcealedScalars(in: name, with: "_")
    }

    /// Server text with controls and concealing scalars replaced — names
    /// here, sign-in prompts in `SSHAskpass.displayPrompt`, dialogs and error
    /// lines in `peerText`, one rule for all. `keepingNewlines` leaves line
    /// feeds for text shown as lines.
    nonisolated static func replacingConcealedScalars(
        in name: String, with replacement: Unicode.Scalar, keepingNewlines: Bool = false
    ) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            let value = scalar.value
            if keepingNewlines, scalar == "\n" {
                scalars.append(scalar)
                continue
            }
            let concealing =
                value < 0x20 || (0x7F...0x9F).contains(value) || ConcealingScalars.contains(value)
            scalars.append(concealing ? replacement : scalar)
        }
        return String(scalars)
    }

    /// Whether a name the server listed is one plain path component — the
    /// only thing a `READDIR` entry is allowed to be. A hostile server can
    /// send `../../.zshrc`, and a multi-file download would have appended
    /// that to the chosen local folder and written outside it; such an
    /// entry is dropped from the listing rather than shown, since nothing
    /// honest is on the other end of it.
    nonisolated static func isPlainEntryName(_ name: String) -> Bool {
        SFTPEntry.isPlainFilename(name)
    }

    /// Conversion and natural sorting can take hundreds of milliseconds for a
    /// valid large listing. Only publication belongs on the main actor.
    func applyEntries(_ listing: [SFTPEntry], changingDirectory: Bool = false, commit: () -> Void) async {
        let connection = connectionGeneration
        let directory = directoryGeneration
        guard let converted = try? await Self.convertEntries(listing) else { return }
        while !Task.isCancelled {
            let filter = changingDirectory ? "" : filterText
            let hidden = showsHiddenFiles
            let column = sortColumn
            let ascending = sortAscending
            guard
                let result = try? await Self.prepareVisibleEntries(
                    converted.entries, filter: filter, hidden: hidden, column: column, ascending: ascending),
                connection == connectionGeneration, directory == directoryGeneration,
                !Task.isCancelled
            else { return }
            // Sort controls can change during the background pass. Recompute
            // with the newest controls before atomically publishing path + rows.
            guard changingDirectory || filter == filterText,
                hidden == showsHiddenFiles, column == sortColumn, ascending == sortAscending
            else { continue }
            entryPreparation?.cancel()
            entryPreparation = nil
            entryGeneration &+= 1
            // Transferring the old buffers keeps the last release of thousands
            // of filenames off the main actor when returning to a small folder.
            let previous = (allEntries, entries)
            allEntries = converted.entries
            hiddenEntries = converted.hiddenCount
            commit()
            publishListing(result)
            if previous.0.count > Self.listingPageSize {
                DispatchQueue.global(qos: .utility).async { withExtendedLifetime(previous) {} }
            }
            return
        }
    }

    @concurrent
    private static func convertEntries(_ listing: [SFTPEntry]) async throws
        -> (entries: [Entry], hiddenCount: Int)
    {
        var entries: [Entry] = []
        var hiddenCount = 0
        for entry in listing {
            try Task.checkCancellation()
            guard let name = entry.filenameIfUTF8, Self.isPlainEntryName(name) else { continue }
            let attributes = entry.attributes
            entries.append(
                Entry(
                    name: name, kind: Self.kind(ofPermissions: attributes.permissions),
                    size: attributes.size,
                    modified: attributes.modificationTime.map {
                        Date(timeIntervalSince1970: TimeInterval($0))
                    },
                    permissions: attributes.permissions.map(Self.permissionString)))
            if name.hasPrefix(".") { hiddenCount += 1 }
        }
        return (entries, hiddenCount)
    }

    /// Superseded sorts stop in the comparator; late results cannot replace
    /// a newer directory, connection, hidden-file choice or sort order.
    func applyVisibleEntries() {
        entryPreparation?.cancel()
        entryGeneration &+= 1
        let generation = entryGeneration
        let source = allEntries
        let filter = filterText
        let hidden = showsHiddenFiles
        let column = sortColumn
        let ascending = sortAscending
        entryPreparation = Task { [weak self] in
            guard
                let result = try? await Self.prepareVisibleEntries(
                    source, filter: filter, hidden: hidden, column: column, ascending: ascending),
                !Task.isCancelled, let self, generation == self.entryGeneration
            else { return }
            self.publishListing(result)
            self.entryPreparation = nil
        }
    }

    @concurrent
    private static func prepareVisibleEntries(
        _ entries: [Entry], filter: String, hidden: Bool, column: SortColumn, ascending: Bool
    ) async throws -> [Entry] {
        try Task.checkCancellation()
        let visible = try hidden && filter.isEmpty ? entries : entries.filter { entry in
            try Task.checkCancellation()
            return (hidden || !entry.isHidden)
                && (filter.isEmpty || entry.name.localizedCaseInsensitiveContains(filter))
        }
        return try Self.sorted(visible, by: column, ascending: ascending, checkCancellation: true)
    }

    /// Folders first, then the column; ties fall back to the name, so the
    /// order is total and the same listing always lands the same way.
    nonisolated private static func sorted(
        _ entries: [Entry], by column: SortColumn, ascending: Bool, checkCancellation: Bool
    ) throws -> [Entry] {
        try entries.sorted { lhs, rhs in
            if checkCancellation { try Task.checkCancellation() }
            if (lhs.kind == .directory) != (rhs.kind == .directory) {
                return lhs.kind == .directory
            }
            let order: ComparisonResult
            switch column {
            case .name: order = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                order =
                    lhs.sortSize == rhs.sortSize
                    ? .orderedSame : (lhs.sortSize < rhs.sortSize ? .orderedAscending : .orderedDescending)
            case .modified: order = lhs.sortModified.compare(rhs.sortModified)
            }
            if order == .orderedSame {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }
}
