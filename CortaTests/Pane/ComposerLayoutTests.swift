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
import SwiftUI
import Testing

@testable import Corta

@MainActor
struct ComposerLayoutTests {
    @Test("a split composer makes room for the whole hint above the actions",
          arguments: [AppLanguage.simplifiedChinese, .german, .english])
    func hintWraps(language: AppLanguage) throws {
        let hint = L10n.Catalog(language: language).text("composer.hint")
        try #require(hint.contains("Esc"))
        let model = ComposerModel()
        model.isEmpty = false
        let scroll = NSScrollView()
        let view = ComposerView(model: model, scrollView: scroll, hint: hint)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 200),
                            styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = host
        func editorHeight(_ width: CGFloat) -> CGFloat {
            panel.setContentSize(NSSize(width: width, height: PaneComposer.preferredHeight))
            host.layoutSubtreeIfNeeded()
            return scroll.frame.height
        }

        let wide = editorHeight(PaneComposer.maximumWidth)
        for width: CGFloat in [360, 264] {
            let wrapped = NSHostingView(rootView: Text(hint)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: width - 24))
            let narrow = editorHeight(width)
            #expect(narrow >= 40)
            #expect(wide - narrow >= wrapped.fittingSize.height)
        }
        #expect(editorHeight(PaneComposer.maximumWidth) == wide)
    }
}
