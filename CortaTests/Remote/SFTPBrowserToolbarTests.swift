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

#if DEBUG
import AppKit
import CortaSFTP
import SwiftUI
import Testing

@testable import Corta

/// The SFTP browser window keeps one unified toolbar from the first
/// layout. Installing that toolbar only when the listing appears resized
/// the title bar mid-layout.
@MainActor
struct SFTPBrowserToolbarTests {
    @Test(
        "the unified title bar keeps its height when the listing appears",
        arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua]
    )
    func titleBarHeightStaysPut(_ appearance: NSAppearance.Name) async throws {
        let model = SFTPBrowserModel(host: "demo.invalid", startDirectory: "/home/demo") { _ in
            SFTPPreviewClient()
        }
        model.isDevelopmentPreview = true
        let window = Self.showBrowser(model: model, appearance: appearance)
        defer {
            window.close()
            model.disconnect()
        }

        let before = try await Self.chrome(of: window, waitingFor: "the connecting toolbar")
        #expect(window.toolbarStyle == .unified)

        model.connect()
        await waitUntil("preview connection") { model.connectionState == .connected }
        await waitUntil("the table") {
            window.contentView?.layoutSubtreeIfNeeded()
            return window.contentView.flatMap { Self.table(in: $0) } != nil
        }

        try Self.expectSameChrome(window, before)
    }

    @Test("a browser waiting for a host already has its unified toolbar")
    func hostEntryKeepsToolbar() async throws {
        let model = SFTPBrowserModel(host: nil, startDirectory: nil)
        let window = Self.showBrowser(model: model, appearance: .aqua)
        defer { window.close() }

        let chrome = try await Self.chrome(of: window, waitingFor: "the host-entry toolbar")
        #expect(window.toolbarStyle == .unified)
        #expect(model.connectionState == .needsHost)
        #expect(chrome.toolbar.isVisible)
    }

    @Test("a failed connection keeps the same title bar height")
    func failedConnectionKeepsTitleBar() async throws {
        let fake = FakeSFTPClient()
        fake.connectError = .transport(.hostUnreachable(diagnostics: "no route"))
        let model = SFTPBrowserModel(host: "files.example.invalid", startDirectory: "/home/demo") { _ in
            fake
        }
        let window = Self.showBrowser(model: model, appearance: .aqua)
        defer {
            window.close()
            model.disconnect()
        }

        let before = try await Self.chrome(of: window, waitingFor: "the connecting toolbar")
        model.connect()
        await waitUntil("the failed connection") {
            if case .failed = model.connectionState { return true }
            return false
        }
        try Self.expectSameChrome(window, before)
    }

    @Test("cancelling a connection keeps the same title bar height")
    func cancelledConnectionKeepsTitleBar() async throws {
        let fake = FakeSFTPClient()
        fake.connectHangs = true
        let model = SFTPBrowserModel(host: "files.example.invalid", startDirectory: "/home/demo") { _ in
            fake
        }
        let window = Self.showBrowser(model: model, appearance: .aqua)
        defer {
            window.close()
            model.disconnect()
        }

        let before = try await Self.chrome(of: window, waitingFor: "the connecting toolbar")
        model.connect()
        await waitUntil("the hanging connection") { model.connectionState == .connecting }
        model.cancelConnect()
        await waitUntil("the host field") { model.connectionState == .needsHost }
        try Self.expectSameChrome(window, before)
    }

    @Test("the development preview window keeps its unified toolbar")
    func previewControllerKeepsToolbar() async throws {
        // Other tests can have a visible browser with the same identifier.
        let window = try #require(SFTPBrowserController.showDevelopmentPreview())
        defer { window.close() }

        #expect(window.isVisible)
        #expect(window.identifier?.rawValue == "Corta.SFTPBrowser")
        await waitUntil("the preview listing") {
            window.layoutIfNeeded()
            return window.contentView.flatMap { Self.table(in: $0) } != nil
        }
        #expect(window.toolbarStyle == .unified)
        #expect(window.toolbar?.isVisible == true)
    }

    /// The production browser window, ordered on screen so AppKit lays
    /// out the unified title bar rather than an offscreen stand-in.
    private static func showBrowser(
        model: SFTPBrowserModel, appearance: NSAppearance.Name
    ) -> NSWindow {
        let window = SFTPBrowserController.makeWindow()
        window.appearance = NSAppearance(named: appearance)
        window.contentViewController = NSHostingController(rootView: SFTPBrowserView(model: model))
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private static func table(in view: NSView) -> NSOutlineView? {
        if let table = view as? NSOutlineView { return table }
        return view.subviews.lazy.compactMap { table(in: $0) }.first
    }

    private struct Chrome {
        let toolbar: NSToolbar
        let frameHeight: CGFloat
        let titleHeight: CGFloat
    }

    private static func chrome(of window: NSWindow, waitingFor description: String) async throws
        -> Chrome
    {
        await waitUntil(description) {
            window.layoutIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            return window.toolbar?.isVisible == true
        }
        let toolbar = try #require(window.toolbar)
        return Chrome(
            toolbar: toolbar,
            frameHeight: window.frame.height,
            titleHeight: window.frame.height - window.contentLayoutRect.height)
    }

    private static func expectSameChrome(_ window: NSWindow, _ before: Chrome) throws {
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.toolbar === before.toolbar)
        #expect(abs(window.frame.height - before.frameHeight) < 1)
        #expect(abs(window.frame.height - window.contentLayoutRect.height - before.titleHeight) < 1)
    }
}
#endif
