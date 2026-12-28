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
struct SettingsLayoutTests {
    @Test func aSingleGapLeavesRoomForBothColumnsInTheNarrowDetailPane() {
        let row = LabeledContent {
            Color.clear.frame(width: 240, height: 24)
        } label: {
            Color.clear.frame(width: 160, height: 24)
        }
        .labeledContentStyle(SettingsLabelStyle())
        // 480 pt detail minus the split-view gutters and the card's row insets.
        let inset = SettingsPage { EmptyView() }.horizontalInset + CortaDesign.Spacing.row
        let available = 480 - 2 * inset
        let host = NSHostingController(rootView: row)
        let minimum = host.sizeThatFits(in: CGSize(width: 1, height: 24))
        #expect(minimum.width == 400 + CortaDesign.Spacing.row)
        #expect(minimum.width <= available)
    }

    @Test func shortRowsKeepTheirMinimumAndTallerRowsGrow() {
        for height: CGFloat in [12, 24, 60] {
            let section = SettingsSection {
                Color.clear.frame(height: height)
            }
            let host = NSHostingView(rootView: section.frame(width: 436).fixedSize())
            #expect(host.fittingSize.height == max(42, height + 18))
        }
    }

    @Test func aLongLabelWrapsBesideTheSetupGuide() {
        let guide = Button("Guide de configuration…") {}
            .buttonStyle(.borderless)
            .controlSize(.small)
            .fixedSize()
        let idealWidth = NSHostingView(rootView: guide).fittingSize.width
        func measure(_ label: String) -> CGFloat {
            let marker = NSView()
            let section = SettingsSection {
                LabeledContent {
                    HStack(spacing: CortaDesign.Spacing.item) {
                        Text(verbatim: "Intégrée à l’app (PATH à l’exécution)").font(.system(size: 12))
                        guide.background(GuideBounds(view: marker))
                    }
                } label: {
                    Text(verbatim: label)
                }
            }
            .labeledContentStyle(SettingsLabelStyle())
            let host = NSHostingView(rootView: section.frame(width: 436).fixedSize())
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let frame = marker.convert(marker.bounds, to: host)
            #expect(marker.isDescendant(of: host))
            #expect(idealWidth > 0 && abs(frame.width - idealWidth) <= 1)
            #expect(host.bounds.contains(frame))
            return host.bounds.height
        }
        let short = measure("CLI")
        let long = measure(String(repeating: "Exposition CLI intégrée à l’application ", count: 5))
        #expect(long > short)
    }

    private struct GuideBounds: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions()
        }
    }
}
