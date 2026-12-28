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
import Testing

@testable import Corta

@MainActor
struct AdaptiveSurfaceTests {
    @Test func changingDisplayOptionsPreservesTheEditorAndSeparatesTheFocusRing() throws {
        let field = NSSearchField()
        field.stringValue = "fixture"
        let container = WorkspaceFieldContainer(field)
        let glass = try #require(container.subviews.first { $0 is NSGlassEffectView })
        let layer = try #require(container.layer)
        for opaque in [false, true, false] {
            for increased in [true, false] {
                let flags = GlassAccessibility(reduceTransparency: opaque, increaseContrast: increased)
                container.applySurface(flags, focused: true, active: true)
                #expect(layer.borderWidth == (increased ? 3 : 2))
                #expect(glass.isHidden == opaque)
                #expect((layer.backgroundColor != nil) == opaque)

                container.applySurface(flags, focused: true, active: false)
                let edge: CGFloat = increased ? 1 : (opaque ? 0.5 : 0)
                #expect(layer.borderWidth == edge)
                container.applySurface(flags, focused: false, active: true)
                #expect(layer.borderWidth == edge)
                #expect(field.superview === container && field.stringValue == "fixture")
            }
        }
    }

    @Test func panelRevertsToGlassWithoutRebuildingItsActions() throws {
        let panel = PaneStatusPanel(.init(symbol: "info.circle", tint: .labelColor,
            title: "Fixture", body: "Message"), actions: [.init(title: "OK", handler: {})])
        let glass = try #require(panel.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        let surface = try #require(glass.contentView?.layer)
        let button = try #require(panel.buttons.first)
        let normal = GlassAccessibility(reduceTransparency: false, increaseContrast: false)
        panel.applySurface(normal)
        let edge = try #require(panel.layer?.borderColor)
        panel.applySurface(.init(reduceTransparency: true, increaseContrast: true))
        #expect(surface.backgroundColor?.alpha == 1)
        #expect(panel.layer?.borderWidth == 1)
        #expect(panel.layer?.borderColor != edge)
        panel.applySurface(normal)
        #expect(surface.backgroundColor == nil)
        #expect(panel.layer?.borderColor == edge)
        #expect(panel.buttons.first === button)
    }
}
