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

/// NSAlert sizes its window to the entire informative text. Keep decisions
/// reachable on a small display, even when all 64 tab names are long.
enum WorkspaceAlert {
    static func inlineName(_ name: String) -> String {
        guard name.count > 44 else { return name }
        return name.prefix(18) + "…" + name.suffix(16)
    }

    static func list(_ text: String, label: String, height: CGFloat = 140) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 310, height: height)
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        if let names = scroll.documentView as? NSTextView {
            names.isEditable = false
            names.isSelectable = true
            names.isRichText = false
            names.isAutomaticLinkDetectionEnabled = false
            names.isHorizontallyResizable = false
            names.textContainer?.widthTracksTextView = true
            names.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            names.textContainerInset = NSSize(width: 5, height: 6)
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 5
            names.defaultParagraphStyle = style
            names.string = text
            names.setAccessibilityLabel(label)
        }
        return scroll
    }

    static func showFullNameIfNeeded(_ name: String, in alert: NSAlert) {
        guard inlineName(name) != name else { return }
        alert.accessoryView = list(name, label: L10n.text("workspace.name"), height: 84)
    }

    static func oversized(_ problems: [WorkspaceGeometry.Problem]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L10n.text("workspace.largeTitle")
        let sizes = problems.map { problem in
            let tab = L10n.format("workspace.tab", problem.tabIndex + 1)
            let name = problem.title == tab || problem.title.isEmpty ? tab : "\(tab) · \(problem.title)"
            return "\(name)   \(Int(problem.minimum.width)) × \(Int(problem.minimum.height))"
        }
        let detail = sizes.joined(separator: "\n")
        if sizes.count > 4 || detail.count > 180 {
            alert.informativeText = L10n.format("workspace.largeBody", "\n\n")
            alert.accessoryView = list(detail, label: alert.messageText)
        } else {
            alert.informativeText = L10n.format("workspace.largeBody", "\n\n" + detail + "\n\n")
        }
        alert.addButton(withTitle: L10n.text("workspace.retry"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        return alert
    }
}
