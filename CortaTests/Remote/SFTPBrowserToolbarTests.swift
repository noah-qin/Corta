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

        await waitUntil("the connecting toolbar") {
            window.layoutIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            return window.toolbar?.isVisible == true
        }
        let toolbar = try #require(window.toolbar)
        #expect(window.toolbarStyle == .unified)
        let frameHeight = window.frame.height
        let titleHeight = window.frame.height - window.contentLayoutRect.height

        model.connect()
        await waitUntil("preview connection") { model.connectionState == .connected }
        await waitUntil("the table") {
            window.contentView?.layoutSubtreeIfNeeded()
            return window.contentView.flatMap { Self.table(in: $0) } != nil
        }

        #expect(window.toolbar === toolbar)
        #expect(abs(window.frame.height - frameHeight) < 1)
        #expect(abs(window.frame.height - window.contentLayoutRect.height - titleHeight) < 1)
    }

    @Test("a browser waiting for a host already has its unified toolbar")
    func hostEntryKeepsToolbar() async throws {
        let model = SFTPBrowserModel(host: nil, startDirectory: nil)
        let window = Self.showBrowser(model: model, appearance: .aqua)
        defer { window.close() }

        await waitUntil("the host-entry toolbar") {
            window.layoutIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            return window.toolbar?.isVisible == true
        }
        #expect(window.toolbarStyle == .unified)
        #expect(window.toolbar?.isVisible == true)
        #expect(model.connectionState == .needsHost)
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
}
#endif
