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
import CortaTerminal
import SwiftUI

/// The SwiftUI half of the remote-file browser;
/// `SFTPBrowserModel` owns every piece of state this renders, and
/// `SFTPBrowserController` hosts it in an `NSHostingController` (the
/// `CommandHistoryController` pattern).
///
/// Layout, the way Finder's is: Back and Forward, a breadcrumb path, and
/// the actions in the toolbar; the listing fills the window; transfers live
/// in a toolbar popover, as Safari's downloads do, so they take no room
/// while nothing is moving; a status line at the foot. Conflicts are a
/// sheet, the new-directory and rename prompts a small sheet with one
/// field, delete a confirmation sheet — each driven by a piece of model state, so
/// nothing here holds view-local truth the tests cannot reach.
struct SFTPBrowserView: View {
    @Bindable var model: SFTPBrowserModel
    @State private var showDetails = false
    @State private var showTransfers = false
    @State var editingPath = false
    @State var showingFilter = false
    @FocusState var filterFocused: Bool
    @State private var showFailureDetails = false

    var body: some View {
        VStack(spacing: 0) {
            switch model.connectionState {
            case .needsHost:
                hostEntry(error: nil)
            case .connecting:
                connecting
            case .failed(let message):
                if let failure = model.connectFailure {
                    failurePanel(failure)
                } else {
                    hostEntry(error: message)
                }
            case .connected:
                browser
            }
        }
        .frame(minWidth: 720, minHeight: 360)
        .toolbar { browserToolbar }
        // A new transfer opens the list, the way a new download opens
        // Safari's: the user sees it start without having to look for it.
        .onChange(of: model.transfers.count) { old, new in
            if new > old { showTransfers = true }
        }
        .sheet(item: conflictBinding) { prompt in
            ConflictSheet(prompt: prompt, model: model)
        }
        .sheet(item: textPromptBinding) { prompt in
            TextPromptSheet(prompt: prompt, model: model)
        }
        .sheet(item: deleteBinding) { prompt in
            VStack(alignment: .leading, spacing: CortaDesign.Spacing.row) {
                Text(verbatim: prompt.title).font(.headline)
                ScrollView {
                    Text(verbatim: prompt.message)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 240)
                HStack {
                    Spacer()
                    Button(L10n.text("common.cancel"), role: .cancel) {
                        model.cancelDelete(prompt.id)
                    }
                    .cortaPrimaryGlassButton()
                    .keyboardShortcut(.defaultAction)
                    Button(L10n.text("sftp.action.deleteConfirm"), role: .destructive) {
                        model.confirmDelete(prompt.id)
                    }
                    .cortaSecondaryGlassButton()
                }
            }
            .onExitCommand { model.cancelDelete(prompt.id) }
            .padding(CortaDesign.Spacing.compactSheet)
            .frame(width: 460)
        }
    }

    /// Dismissal skips only the presented conflict. A button may have
    /// already answered it and advanced the queue before the nil write.
    var conflictBinding: Binding<SFTPBrowserModel.ConflictPrompt?> {
        let presented = model.conflictPrompts.first?.id
        return Binding(
            get: { model.conflictPrompts.first },
            set: { if $0 == nil, let presented { model.resolveConflict(presented, choice: .skip) } })
    }

    /// A sheet can write nil after a different rename or folder prompt opened.
    var textPromptBinding: Binding<SFTPBrowserModel.TextPrompt?> {
        let presented = model.textPrompt?.id
        return Binding(
            get: { model.textPrompt },
            set: { if $0 == nil, let presented, model.textPrompt?.id == presented { model.textPrompt = nil } })
    }

    private var deleteBinding: Binding<SFTPBrowserModel.DeleteConfirmation?> {
        let presented = model.deleteConfirmation?.id
        return Binding(
            get: { model.deleteConfirmation },
            set: { if $0 == nil, let presented { model.cancelDelete(presented) } })
    }

    // MARK: - Host entry, connecting, failure

    /// The host step — a `.remoteUnknown` launch, a reported host waiting
    /// for consent, or a failure to correct and retry — in the same form the
    /// connect sheet uses. A reported host says where its name came from.
    private func hostEntry(error: String?) -> some View {
        ScrollView {
            RemoteConnectForm(
                mode: .sftp, fields: $model.fields,
                notice: model.suggestedHost.map {
                    L10n.format("sftp.host.suggestedMessage", RemoteContext.displayText($0))
                },
                error: error,
                onConnect: { model.isFailed ? model.retry() : model.connect() })
                .frame(maxWidth: 500)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// ssh's own words, behind a Details disclosure, selectable.
    @ViewBuilder
    private func failureDetails(_ details: String) -> some View {
        Button {
            showFailureDetails.toggle()
        } label: {
            Label(L10n.text("panel.details"),
                  systemImage: showFailureDetails ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sftp-failure-details")
        if showFailureDetails {
            Text(details)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: CortaDesign.Radius.control))
        }
    }

    /// A connection that failed, said the way a pane says it stopped
    /// (`PaneStatusPanel`): the kind of failure in a sentence, ssh's own
    /// words behind Details, and the two ways on — the fields again, or the
    /// same connection again.
    private func failurePanel(_ failure: SFTPBrowserModel.ConnectFailure) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 6) {
                    Image(systemName: failure.symbol)
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.bottom, 4)
                        .accessibilityHidden(true)
                    Text(failure.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text(failure.body)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    failureDetails(failure.details)
                    HStack(spacing: 10) {
                        let edit = model.projectSelection == nil ? "sftp.failure.edit" : "project.editDestination"
                        Button(L10n.text(edit)) {
                            model.editConnection()
                        }
                        .cortaSecondaryGlassButton()
                        Button(L10n.text("failure.button.retry")) { model.retry() }
                            .cortaPrimaryGlassButton()
                            .keyboardShortcut(.defaultAction)
                    }
                    .controlSize(.large)
                    .padding(.top, 10)
                }
                .frame(width: 340)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                // `PaneStatusPanel`'s card: the same edge and shadow.
                .background(.background, in: .rect(cornerRadius: CortaDesign.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: CortaDesign.Radius.card)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 1))
                .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
                .accessibilityElement(children: .contain)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(.windowBackground)
        .onChange(of: failure) { showFailureDetails = false }
    }

    /// Progress with a way out: a host that never answers is cancelled
    /// back to the host field, not a window that can only be closed.
    private var connecting: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(L10n.format("sftp.connecting", model.displayHost ?? ""))
                .foregroundStyle(.secondary)
            Button(L10n.text("common.cancel")) { model.cancelConnect() }
                .cortaSecondaryGlassButton()
                .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

// MARK: - The browser

extension SFTPBrowserView {

    private var browser: some View {
        VStack(spacing: 0) {
            if showingFilter {
                directoryFilter
                Divider()
            }
            listing
            if let notice = model.receptionNotice {
                Divider()
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !model.deleteFailures.isEmpty {
                Divider()
                ScrollView {
                    Text(verbatim: model.deleteFailures.joined(separator: "\n"))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
                .font(.callout)
                .foregroundStyle(CortaDesign.Colors.statusError)
                .padding(8)
            }
            if let listingError = model.listingError {
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    if let summary = model.projectListingSummary, model.receptionError == nil,
                       summary != listingError {
                        DisclosureGroup {
                            Text(verbatim: listingError).textSelection(.enabled)
                        } label: {
                            Text(verbatim: summary)
                        }
                        .id(listingError)
                    } else {
                        Text(verbatim: listingError).textSelection(.enabled)
                    }
                }
                .font(.callout).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            statusBar
        }
        .background { keyboardShortcuts }
        .onChange(of: model.currentPath) { showingFilter = false }
    }

    @ToolbarContentBuilder private var browserToolbar: some ToolbarContent {
        // Keep the same items from the first layout. Installing the toolbar
        // only when the listing appears makes AppKit resize the title bar
        // mid-layout. File actions stay disabled until the connection is ready.
        ToolbarItemGroup(placement: .navigation) {
            Button { model.navigateBack() } label: {
                Label(L10n.text("sftp.action.back"), systemImage: "chevron.left")
            }
            .help(L10n.text("sftp.action.back"))
            .disabled(!connectionReady || !model.canGoBack || model.isNavigating)
            Button { model.navigateForward() } label: {
                Label(L10n.text("sftp.action.forward"), systemImage: "chevron.right")
            }
            .help(L10n.text("sftp.action.forward"))
            .disabled(!connectionReady || !model.canGoForward || model.isNavigating)
        }
        ToolbarItem(placement: .principal) {
            SFTPPathBar(model: model, editing: $editingPath)
                .disabled(!connectionReady)
        }
        // Icons only, the way a toolbar's items are; the labels stay for
        // VoiceOver and the tooltips. Upload and download are arrows into
        // and out of the server — the box-and-arrow glyph means Share.
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.requestUpload() } label: {
                Label(L10n.text("sftp.action.upload"), systemImage: "arrow.up.circle")
            }
            .help(L10n.text("sftp.action.upload"))
            .disabled(!connectionReady)
            Button { model.requestDownload() } label: {
                Label(L10n.text("sftp.action.download"), systemImage: "arrow.down.circle")
            }
            .help(L10n.text("sftp.action.download"))
            .disabled(!connectionReady || !model.canDownloadSelection)
        }
        if connectionReady && !model.transfers.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                SFTPTransfersButton(model: model, isPresented: $showTransfers)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            moreMenu
                .disabled(!connectionReady)
        }
    }

    private var connectionReady: Bool { model.connectionState == .connected }

    private var moreMenu: some View {
        Menu {
            Button(L10n.text("sftp.action.newDirectory")) { model.requestNewDirectory() }
            Button(L10n.text("sftp.action.rename")) {
                if let entry = model.selectedEntries.first { model.requestRename(entry) }
            }.disabled(model.selectedEntries.count != 1)
            Button(L10n.text("sftp.action.edit")) { model.requestEdit() }.disabled(!model.canEditSelection)
            Button(L10n.text("sftp.action.delete"), role: .destructive) { model.requestDelete(model.selectedEntries) }
                .disabled(!model.canDeleteSelection)
            Divider()
            Button(L10n.text("sftp.action.up")) { model.navigateUp() }
                .disabled(model.currentPath == "/")
            Button(L10n.text("sftp.action.refresh")) { model.refresh() }
            Button(L10n.text("sftp.filter.title")) { openFilter() }
            Button(L10n.text("sftp.action.goToFolder")) { editingPath = true }
            Divider()
            Toggle(L10n.text("sftp.action.showHidden"), isOn: $model.showsHiddenFiles)
            Toggle(L10n.text("ui.sftp.details"), isOn: $showDetails)
        } label: {
            Label(L10n.text("ui.common.more"), systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help(L10n.text("ui.common.more"))
    }

    /// Finder's keys for the same actions, live while the listing is shown.
    /// A menu inside the toolbar does not register its items' shortcuts, so
    /// they are held by invisible buttons here.
    private var keyboardShortcuts: some View {
        Group {
            Button("") { model.navigateBack() }.keyboardShortcut("[", modifiers: .command)
            Button("") { model.navigateForward() }.keyboardShortcut("]", modifiers: .command)
            Button("") { model.navigateUp() }.keyboardShortcut(.upArrow, modifiers: .command)
            Button("") { openFilter() }.keyboardShortcut("f", modifiers: .command)
            Button("") { model.refresh() }.keyboardShortcut("r", modifiers: .command)
            Button("") { editingPath = true }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("") { model.requestNewDirectory() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("") { model.showsHiddenFiles.toggle() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    // MARK: - Listing

    private var listing: some View {
        SFTPListingTable(model: model, rows: Array(model.listedEntries), details: showDetails,
                         path: model.currentPath, page: model.listingPage, filter: model.appliedFilter,
                         selection: model.selection, enabled: model.appliedFilter == model.filterText)
            .overlay {
                if !model.appliedFilter.isEmpty && model.entries.isEmpty {
                    ContentUnavailableView(L10n.text("sftp.filter.empty"), systemImage: "magnifyingglass")
                        .allowsHitTesting(false)
                }
            }
    }
}
