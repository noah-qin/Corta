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
import CortaSFTP
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Transfers

/// The toolbar's transfers button: a ring for the bytes still to move,
/// and the list in a popover.
struct SFTPTransfersButton: View {
    let model: SFTPBrowserModel
    @Binding var isPresented: Bool

    var body: some View {
        Button { isPresented.toggle() } label: {
            Label {
                Text(L10n.text("sftp.transfers.title"))
            } icon: {
                Image(systemName: "arrow.up.arrow.down")
                    .imageScale(.small)
                    .overlay {
                        if let progress = model.transferQueue.overallProgress {
                            // A faint full track, then the bytes moved so far.
                            ZStack {
                                Circle().stroke(.quaternary, lineWidth: 2)
                                Circle()
                                    .trim(from: 0, to: progress)
                                    .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 22, height: 22)
                        }
                    }
            }
        }
        .help(L10n.text("sftp.transfers.title"))
        .accessibilityValue(
            model.transferQueue.activeCount > 0
                ? L10n.format("sftp.transfers.active", model.transferQueue.activeCount) : "")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            SFTPTransfersList(model: model)
        }
    }
}

/// The popover: every transfer, newest last, and Clear for the finished.
struct SFTPTransfersList: View {
    let model: SFTPBrowserModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.text("sftp.transfers.title")).font(.headline)
                Spacer()
                Button(L10n.text("sftp.transfers.clear")) { model.clearFinishedTransfers() }
                    .cortaSecondaryGlassButton()
                    .disabled(!model.transfers.contains(where: \.isFinished))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.transfers) { transfer in
                        TransferRow(transfer: transfer, model: model)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 380)
    }
}

private struct DirectorySummary: View {
    let transfer: SFTPBrowserModel.Transfer
    let result: SFTPTransferQueue.DirectoryResult
    @Binding var expanded: Bool

    var body: some View {
        Toggle(isOn: $expanded) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(transfer.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(transfer.label)
                    if case .done(let bytes) = transfer.state {
                        Text(SFTPBrowserModel.formattedByteCount(bytes))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                    if result.skipped > 0 {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(result.status)
                            .font(.caption.weight(.medium))
                            .layoutPriority(1)
                    }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                }
                Text([
                    L10n.format("sftp.directory.transferred", result.transferred),
                    L10n.format("sftp.directory.present", result.present),
                    L10n.format("sftp.directory.skipped", result.skipped),
                ].joined(separator: " · "))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("sftp-transfer-details")
    }
}

private struct DirectoryDetails: View {
    let result: SFTPTransferQueue.DirectoryResult

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(result.details.indices, id: \.self) { index in
                let item = result.details[index]
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(item.relativePath)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(SFTPTransferQueue.DirectoryResult.reason(item.reason))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            if result.omitted > 0 {
                Text(L10n.format("sftp.directory.more", result.omitted))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: CortaDesign.Radius.control))
    }
}

private struct TransferRow: View {
    let transfer: SFTPBrowserModel.Transfer
    let model: SFTPBrowserModel
    @State private var expanded = false
    @State private var showError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: transfer.isUpload ? "arrow.up.doc" : "arrow.down.doc")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                if let result = transfer.directoryReceipt, !result.details.isEmpty {
                    DirectorySummary(transfer: transfer, result: result, expanded: $expanded)
                } else {
                    progress
                }
                action
            }
            if expanded, let result = transfer.directoryReceipt {
                DirectoryDetails(result: result).padding(.leading, 34)
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(transfer.name)
                .help(transfer.label)
                .lineLimit(1)
                .truncationMode(.middle)
            if case .active(let completed, let total) = transfer.state {
                Group {
                    if let progress = model.transferQueue.progressByID[transfer.id], progress.totalUnitCount > 0 {
                        ProgressView(progress)
                    } else if let total, total > 0 {
                        ProgressView(value: Double(min(completed, total)), total: Double(total))
                    } else {
                        ProgressView()
                    }
                }
                .progressViewStyle(.linear)
                .controlSize(.small)
            }
            detail
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var detail: some View {
        switch transfer.state {
        case .queued:
            Text(L10n.text("sftp.transfer.queued")).font(.caption).foregroundStyle(.secondary)
        case .active(let completed, let total):
            Text(
                SFTPBrowserModel.progressDetail(
                    completed: completed, total: total, bytesPerSecond: transfer.bytesPerSecond,
                    remainingSeconds: transfer.remainingSeconds,
                    files: transfer.isDirectory && transfer.filesTotal > 0
                        ? (transfer.filesCompleted, transfer.filesTotal) : nil)
            )
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        case .cancelling:
            Text(L10n.text("sftp.transfer.cancelling")).font(.caption).foregroundStyle(.secondary)
        case .done(let bytes):
            let size = SFTPBrowserModel.formattedByteCount(bytes)
            Text(transfer.isDirectory
                ? L10n.format("sftp.transfer.doneDirectory", transfer.filesTotal, size)
                : L10n.format("sftp.transfer.doneBytes", size))
                .font(.caption).foregroundStyle(.secondary)
        case .cancelled(let partialKept):
            Text(
                partialKept
                    ? L10n.text("sftp.transfer.cancelledPartial") : L10n.text("sftp.transfer.cancelled")
            )
            .font(.caption).foregroundStyle(.secondary)
        case .skipped:
            Text(L10n.text("sftp.transfer.skipped")).font(.caption).foregroundStyle(.secondary)
        case .failed(let message, _):
            // A symbol and the words, never the colour alone.
            DisclosureGroup(isExpanded: $showError) {
                Text(verbatim: message).font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } label: {
                Label(showError ? L10n.text("panel.details") : message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(CortaDesign.Colors.statusError)
                    .lineLimit(3)
                    .help(message)
            }
        }
    }

    /// One action per state, as an icon button with its name for VoiceOver:
    /// stop a running one, retry what can be, show a finished download in
    /// Finder. No file check for that: this is a view's body, on the main
    /// thread, and the file may be on a volume that does not answer.
    @ViewBuilder
    private var action: some View {
        switch transfer.state {
        case .queued, .active:
            iconButton("xmark.circle.fill", L10n.text("common.cancel")) {
                if let progress = model.transferQueue.progressByID[transfer.id] {
                    progress.cancel()
                } else {
                    model.cancelTransfer(transfer.id)
                }
            }
        case _ where transfer.canRetry:
            iconButton("arrow.clockwise.circle.fill", L10n.text("sftp.retry")) {
                model.retryTransfer(transfer.id)
            }
        case .done where !transfer.isUpload && transfer.revealsInFinder:
            iconButton("magnifyingglass.circle.fill", L10n.text("sftp.transfer.showInFinder")) {
                NSWorkspace.shared.activateFileViewerSelecting([transfer.localURL])
            }
        default:
            EmptyView()
        }
    }

    private func iconButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17)).cortaIconTarget()
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(title)
        .accessibilityLabel(title + " · " + transfer.label)
    }
}

// MARK: - Drag to Finder

/// One remote file as a drag, published as an explicit item provider and not
/// through `Transferable`. A `FileRepresentation` also advertises
/// `public.file-url`, answered by exporting: Finder reads file URLs on a timer
/// while the pointer is over it, so a hover started the download and held
/// Finder's main thread until it was done, or longer. This provider advertises
/// only the file promise, its handler returns at once, and only a drop asks
/// for the file, which then downloads under the transfer queue with its
/// progress, cancellation and errors.
nonisolated struct SFTPDragItem: Sendable {
    struct Download: Sendable {
        let url: URL
        let copy: SFTPBrowserModel.DragCopy
    }

    let name: String
    let download: @Sendable () async throws -> Download
    /// The file has been handed over: the provider's completion has returned,
    /// and it is the system's copy from here on.
    var delivered: @Sendable (URL) async -> Void = { _ in }

    /// A preview stays under the browser's ownership. A chosen sharing
    /// service takes its own reference when the picker hands it the file.
    func export() async throws -> URL {
        try await download().url
    }

    /// A provider may still be reading after the browser closes. Pin only
    /// this download through the synchronous copy and its completion callback.
    func deliver(to receiver: (URL) -> Void) async throws {
        let file = try await download()
        withExtendedLifetime(file.copy) { receiver(file.url) }
        await delivered(file.url)
    }

    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.data.identifier, fileOptions: [], visibility: .all
        ) { completion in
            Task.detached {
                do {
                    try await self.deliver { completion($0, false, nil) }
                } catch {
                    completion(nil, false, error)
                }
            }
            return nil
        }
        return provider
    }
}
