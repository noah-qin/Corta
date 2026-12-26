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

/// Clip only the leading border of the first header cell. The table
/// supplies its own header, so no SwiftUI view traversal is needed.
final class SFTPTableHeader: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if let tableView, tableView.numberOfColumns > 0 {
            let leading = tableView.rect(ofColumn: 0).minX
            NSRect(x: leading, y: bounds.minY, width: max(0, bounds.maxX - leading), height: bounds.height).clip()
        }
        super.draw(dirtyRect)
    }
}
