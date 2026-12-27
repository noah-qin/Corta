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

/// A window made entirely of unresolved cards has no TerminalView on which
/// to show the usual toast. Keep this fallback equally passive.
private final class WorkspaceNoticeView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum WorkspaceNotice {
    static func show(_ message: String, in window: NSWindow) {
        guard let view = window.contentView else { return }
        view.subviews.compactMap { $0 as? WorkspaceNoticeView }.forEach { $0.removeFromSuperview() }
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.sizeToFit()
        let size = CGSize(width: min(view.bounds.width, label.bounds.width + 28), height: 32)
        let banner = WorkspaceNoticeView(frame: NSRect(
            x: (view.bounds.width - size.width) / 2, y: 24, width: size.width, height: size.height))
        banner.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        banner.material = .popover
        banner.blendingMode = .withinWindow
        banner.wantsLayer = true
        banner.layer?.cornerRadius = size.height / 2
        banner.layer?.masksToBounds = true
        label.frame.origin = NSPoint(x: 14, y: (size.height - label.bounds.height) / 2)
        banner.addSubview(label)
        view.addSubview(banner)
        NSAccessibility.post(
            element: window, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak banner] in banner?.removeFromSuperview() }
    }
}
