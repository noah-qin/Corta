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

extension GlassAccessibility {
    static func current(in appearance: NSAppearance) -> Self {
        let match = appearance.bestMatch(from: [
            .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua,
        ])
        return Self(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: SystemAccessibility.increaseContrast ||
                match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua)
    }

    var edgeWidth: CGFloat {
        if increaseContrast { return 1 }
        return reduceTransparency ? 0.5 : 0
    }

    func focusWidth(focused: Bool, active: Bool) -> CGFloat {
        guard focused && active else { return 0 }
        return increaseContrast ? 3 : 2
    }
}

/// Keep the field editor and native widgets mounted as display options change.
/// A focus ring can disappear independently of the material's edge.
private struct CortaCapsuleSurface: ViewModifier {
    let interactive: Bool
    let focused: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var activeState

    func body(content: Content) -> some View {
        let flags = GlassAccessibility(reduceTransparency: opaque, increaseContrast: contrast == .increased)
        let material: Glass = interactive ? .regular.interactive() : .regular
        let width = flags.focusWidth(focused: focused, active: activeState != .inactive)
        content
            .background {
                if opaque { Capsule().fill(Color(nsColor: .windowBackgroundColor)) }
            }
            .glassEffect(opaque ? .identity : material, in: .capsule)
            .overlay {
                if let color = flags.panelBorder {
                    Capsule().strokeBorder(Color(nsColor: color), lineWidth: flags.edgeWidth)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if width > 0 {
                    Capsule().strokeBorder(flags.increaseContrast ? Color.primary : Color.accentColor.opacity(0.7),
                                           lineWidth: width)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func cortaCapsuleSurface(interactive: Bool = false, focused: Bool = false) -> some View {
        modifier(CortaCapsuleSurface(interactive: interactive, focused: focused))
    }
}
