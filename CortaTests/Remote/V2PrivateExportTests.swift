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
import CortaTerminal
import Testing
@testable import Corta

@MainActor
struct V2PrivateExportTests {
    @Test("A private pane refuses a remote file reference even if it has already been resolved")
    func privatePaneRefusesManagedOpen() {
        let pane = TerminalPaneViewController(isPrivate: true)
        defer { pane.remote.cancelPendingOpens() }
        let reference = PaneRemote.ResolvedReference(
            host: "build-box", remotePath: "/srv/app/sample.txt", line: 1, column: nil,
            range: SelectionRange(start: SelectionPoint(row: 0, column: 0), end: SelectionPoint(row: 0, column: 9)))
        #expect(!pane.pointer.open(.remote(reference)))
    }

    private func browser(isPrivate: Bool, bytes: Data) async -> SFTPBrowserModel {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("sample.txt", size: UInt64(bytes.count))]
        fake.onTransfer = { call, _ in
            try bytes.write(to: URL(fileURLWithPath: call.localPath))
        }
        let model = await connectedModel(fake: fake)
        model.isPrivate = isPrivate
        return model
    }

    private func share(
        from model: SFTPBrowserModel, preview: SFTPQuickLook, service: NSSharingService
    ) async throws -> URL {
        model.preview = preview
        let item = model.dragItem(for: try #require(model.entries.first))
        let file = try await item.export()
        let picker = preview.prepareShare(file, item: item, model: model)
        picker.delegate?.sharingServicePicker?(picker, didChoose: service)
        service.delegate = picker.delegate?.sharingServicePicker?(picker, delegateFor: service)
        try #require(service.delegate != nil)
        return file
    }

    @Test("One service finishes same-name shares from regular and closed private browsers in reverse order")
    func independentSharesAcrossWindows() async throws {
        let service = NSSharingService(title: "Test", image: NSImage(size: NSSize(width: 1, height: 1)),
                                       alternateImage: nil) {
            Issue.record("Unexpected invocation of the share handler")
        }
        let privateBytes = Data("private sample".utf8)
        let regularBytes = Data("regular sample".utf8)
        let privateModel = await browser(isPrivate: true, bytes: privateBytes)
        defer { privateModel.disconnect(); privateModel.removeDragStaging() }
        let regular = await browser(isPrivate: false, bytes: regularBytes)
        defer { regular.disconnect(); regular.removeDragStaging() }
        let privatePreview = SFTPQuickLook()
        let preview = SFTPQuickLook()
        let first = try await share(from: privateModel, preview: privatePreview, service: service)
        let second = try await share(from: regular, preview: preview, service: service)
        let item = regular.dragItem(for: try #require(regular.entries.first))
        let visible = try await item.export()
        preview.preparePreview(visible, item: item)
        privateModel.disconnect()
        privateModel.removeDragStaging()

        #expect(first.lastPathComponent == second.lastPathComponent)
        #expect(try Data(contentsOf: second) == regularBytes)
        service.delegate?.sharingService?(service, didShareItems: [second as NSURL])
        await waitUntil("regular share released") { !FileManager.default.fileExists(atPath: second.path) }
        #expect(try Data(contentsOf: first) == privateBytes)
        #expect(try Data(contentsOf: visible) == regularBytes)

        service.delegate?.sharingService?(service, didFailToShareItems: [first], error: CancellationError())
        await waitUntil("private share released") { !FileManager.default.fileExists(atPath: first.path) }
        #expect(try Data(contentsOf: visible) == regularBytes)
        withExtendedLifetime(preview) { regular.disconnect() }
        await waitUntil("preview released") { regular.dragStagingDirectories.isEmpty }
        #expect(!FileManager.default.fileExists(atPath: visible.path))
    }
}
