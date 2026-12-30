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

import SwiftUI

nonisolated enum SimulatorFrameStyle: String, CaseIterable, Sendable {
    case compact, screen, device, native
}

@MainActor
enum SimulatorShellImages {
    static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 4
        return cache
    }()

    static func image(_ asset: SimulatorShellAsset) -> NSImage? {
        let size = asset.size
        let key = "\(asset.url.path):\(size.width)x\(size.height)" as NSString
        if let loaded = cache.object(forKey: key) { return loaded }
        let isComposite = asset.segments.isEmpty
        guard let image = isComposite ? NSImage(contentsOf: asset.url) : assembledImage(asset) else { return nil }
        cache.setObject(image, forKey: key, cost: Int(size.width * size.height) * (isComposite ? 4 : 16))
        return image
    }

    private static func assembledImage(_ asset: SimulatorShellAsset) -> NSImage? {
        let pages = asset.segments.compactMap { CGPDFDocument($0 as CFURL)?.page(at: 1) }
        guard pages.count == 8 else { return nil }
        let boxes = pages.map { $0.getBoxRect(.mediaBox).size }
        let size = asset.size
        // A row or column has a common thickness. Opposite edges need
        // not match each other (e.g. 92 pt at the top and 90 below).
        let left = boxes[0].width, right = boxes[2].width
        let bottom = boxes[0].height, top = boxes[5].height
        guard boxes.allSatisfy({ $0.width > 0 && $0.height > 0 }),
            left + right < size.width, bottom + top < size.height,
            // Placeholder bundles can repeat the same image for all
            // eight entries instead of providing stretchable edges.
            !boxes.allSatisfy({ $0 == boxes[0] }),
            boxes[5].width == left, boxes[7].width == right,
            boxes[2].height == bottom, boxes[7].height == top,
            let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: 2, y: 2)
        let columns = [0, left, size.width - right, size.width]
        let rows = [0, bottom, size.height - top, size.height]
        for (index, page) in pages.enumerated() {
            let cell = index < 4 ? index : index + 1
            let x = cell % 3, y = cell / 3
            let rect = CGRect(x: columns[x], y: rows[y],
                width: columns[x + 1] - columns[x], height: rows[y + 1] - rows[y])
            let box = page.getBoxRect(.mediaBox)
            guard box.width > 0, box.height > 0 else { return nil }
            context.saveGState()
            context.clip(to: rect)
            // The edge PDFs can be only two points wide. Stretch the
            // short axis explicitly, leaving both corner dimensions intact.
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / box.width, y: rect.height / box.height)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
            context.restoreGState()
        }
        return context.makeImage().map { NSImage(cgImage: $0, size: size) }
    }
}

/// Pure, 1:1 Retina layout math for the unified procedural simulator bezel.
/// Never applies a post-layout `scaleEffect`, so the embedded `CAMetalLayer`
/// always allocates drawables at the exact on-screen physical pixel size.
nonisolated struct SimulatorDeviceStageLayout: Sendable, Equatable {
    func pixelSize(scale: CGFloat) -> CGSize {
        CGSize(width: (screenSize.width * scale).rounded(), height: (screenSize.height * scale).rounded())
    }

    /// Keep the emulator stream and Metal drawable in the same pixel space.
    /// Beyond the panel's native long edge more pixels would only upscale.
    func previewZoom(_ zoom: CGFloat, backingScale: CGFloat, panel: CGSize) -> CGFloat {
        let base = max(screenSize.width, screenSize.height) * backingScale
        let native = max(panel.width, panel.height)
        guard base > 0, native > 0, zoom > 1 else { return 1 }
        return max(1, min(zoom, 2, native / base))
    }

    let screenSize: CGSize
    let center: CGPoint
    let bezel: CGFloat
    let outerSize: CGSize
    let screenCornerRadii: SimulatorCornerRadii
    let outerCornerRadii: SimulatorCornerRadii
    let hasHardwareButtons: Bool
    let edgePadding: CGFloat

    init(
        panelAspectSize: CGSize,
        availableSize: CGSize,
        isTurned: Bool,
        isAndroid: Bool,
        isTablet: Bool,
        display: SimulatorDisplaySpec,
        androidCornerRadiiPixels: SimulatorCornerRadii? = nil,
        androidPanelSize: CGSize = .zero,
        style: SimulatorFrameStyle = .compact,
        backingScale: CGFloat = 0
    ) {
        let hasButtons = style != .screen && !isAndroid && !display.buttons.isEmpty
        let padding: CGFloat = hasButtons ? 10 : 6
        let availW = max(80, availableSize.width - padding * 2)
        let availH = max(80, availableSize.height - padding * 2)
        let targetBox = isTurned
            ? CGSize(width: availH, height: availW)
            : CGSize(width: availW, height: availH)

        let aspect = Self.normalizedAspectSize(panelAspectSize, fallback: display.logicalSize)
        let regular: CGFloat = isAndroid ? (isTablet ? 0.024 : 0.028) : display.bezelRatio
        // The slim preset trades ornamental margins for usable screen area.
        // Leave real device assets and DeviceKit geometry at their own scale.
        let slim = style == .compact ? min(regular, isTablet ? 0.014 : 0.018) : regular
        let ratio = style == .device ? display.shell?.marginRatio ?? regular : slim

        let (fit, bezelWidth) = Self.fitScreen(aspect, in: targetBox, ratio: ratio, style: style)
        let (fittedScreen, position) = Self.placement(
            fit, in: availableSize, isTurned: isTurned, scale: backingScale)
        center = position

        let screenShort = min(fittedScreen.width, fittedScreen.height)
        let screenRadii: SimulatorCornerRadii
        if isAndroid {
            if let pixelRadii = androidCornerRadiiPixels {
                let sourcePanel = androidPanelSize.width > 0 && androidPanelSize.height > 0
                    ? androidPanelSize
                    : aspect
                let panelShort = max(1, min(sourcePanel.width, sourcePanel.height))
                // Android's DisplayShape squircle (type=2) matches SwiftUI's
                // continuous rounded rect at ~1.12x the reported corner radius.
                let pxScale = (screenShort / panelShort) * 1.12
                screenRadii = pixelRadii.scaled(by: pxScale, maxRadius: screenShort * 0.25)
            } else {
                let modernRadius = isTablet
                    ? min(18, screenShort * 0.036)
                    : min(21, screenShort * 0.065)
                screenRadii = .uniform(modernRadius)
            }
        } else {
            let logicalShort = max(1, min(display.logicalSize.width, display.logicalSize.height))
            let ptScale = screenShort / logicalShort
            screenRadii = display.cornerRadii.scaled(by: ptScale, maxRadius: screenShort * 0.25)
        }

        self.screenSize = fittedScreen
        self.bezel = bezelWidth
        self.outerSize = CGSize(
            width: fittedScreen.width + bezelWidth * 2,
            height: fittedScreen.height + bezelWidth * 2)
        self.screenCornerRadii = style == .screen ? .uniform(0) : screenRadii
        self.outerCornerRadii = screenRadii.inset(by: bezelWidth)
        self.hasHardwareButtons = hasButtons
        self.edgePadding = padding
    }

    // AppKit rounds the two edges of an embedded view independently.
    // Snap both the extent and the displayed origin, or an odd height
    // can stretch a 1173-row drawable to 1174 rows after compositing.
    private static func placement(
        _ fit: CGSize, in viewport: CGSize, isTurned: Bool, scale: CGFloat
    ) -> (CGSize, CGPoint) {
        guard scale > 0 else { return (fit, CGPoint(x: viewport.width / 2, y: viewport.height / 2)) }
        var width = (fit.width * scale).rounded()
        var height = (fit.height * scale).rounded()
        // AppKit snaps the unturned view first. A quarter turn about its
        // center then shifts both axes half a pixel if the edges have opposite
        // parity. Trim one pixel on the axis that best preserves the aspect.
        if isTurned, width > 1, height > 1, (width - height).truncatingRemainder(dividingBy: 2) != 0 {
            let trimWidth = abs((width - 1) * fit.height - height * fit.width)
            let trimHeight = abs(width * fit.height - (height - 1) * fit.width)
            if trimWidth < trimHeight { width -= 1 } else { height -= 1 }
        }
        let size = CGSize(width: width / scale, height: height / scale)
        func centered(_ length: CGFloat, in available: CGFloat) -> CGFloat {
            let start = ((available - length) * scale / 2).rounded() / scale
            return start + length / 2
        }
        let center = CGPoint(
            x: centered(isTurned ? size.height : size.width, in: viewport.width),
            y: centered(isTurned ? size.width : size.height, in: viewport.height))
        return (size, center)
    }

    private static func fitScreen(
        _ aspect: CGSize, in targetBox: CGSize, ratio: CGFloat, style: SimulatorFrameStyle
    ) -> (screen: CGSize, bezel: CGFloat) {
        let prelim = Self.fitted(aspect, in: targetBox)
        var bezelWidth = style == .screen ? 0 : max(5, min(prelim.width, prelim.height) * ratio).rounded()
        var fittedScreen = Self.fitted(
            aspect,
            in: CGSize(
                width: max(40, targetBox.width - bezelWidth * 2),
                height: max(40, targetBox.height - bezelWidth * 2)))

        bezelWidth = style == .screen ? 0 : max(5, min(fittedScreen.width, fittedScreen.height) * ratio).rounded()
        if fittedScreen.width + bezelWidth * 2 > targetBox.width
            || fittedScreen.height + bezelWidth * 2 > targetBox.height
        {
            fittedScreen = Self.fitted(
                aspect,
                in: CGSize(
                    width: max(40, targetBox.width - bezelWidth * 2),
                    height: max(40, targetBox.height - bezelWidth * 2)))
        }
        return (fittedScreen, bezelWidth)
    }

    func buttonPosition(
        for spec: SimulatorHardwareButtonSpec,
        length: CGFloat,
        ptScale: CGFloat,
        shell: SimulatorShellAsset? = nil
    ) -> CGPoint {
        let isHorizontal = spec.edge == .top || spec.edge == .bottom
        let span = isHorizontal ? outerSize.width : outerSize.height
        let rawCenter: CGFloat = switch spec.alignment {
        case .leading:
            spec.offsetPoints * ptScale + length * 0.5
        case .trailing:
            span + spec.offsetPoints * ptScale - length * 0.5
        case .center:
            span * 0.5 + spec.offsetPoints * ptScale
        }

        let (leadingRadius, trailingRadius): (CGFloat, CGFloat) = switch spec.edge {
        case .left: (outerCornerRadii.topLeading, outerCornerRadii.bottomLeading)
        case .right: (outerCornerRadii.topTrailing, outerCornerRadii.bottomTrailing)
        case .top: (outerCornerRadii.topLeading, outerCornerRadii.topTrailing)
        case .bottom: (outerCornerRadii.bottomLeading, outerCornerRadii.bottomTrailing)
        }
        let minPos = leadingRadius + length * 0.5 + 2
        let maxPos = span - trailingRadius - length * 0.5 - 2
        let clamped = minPos <= maxPos ? min(max(rawCenter, minPos), maxPos) : span * 0.5

        // The layout reserves the largest bezel on all sides. Physical
        // shells can have a narrower top rail or a wider hinge on one edge.
        let distance = 5 + edgeAdjustment(spec.edge, shell: shell)
        return switch spec.edge {
        case .left: CGPoint(x: -distance, y: clamped)
        case .right: CGPoint(x: outerSize.width + distance, y: clamped)
        case .top: CGPoint(x: clamped, y: -distance)
        case .bottom: CGPoint(x: clamped, y: outerSize.height + distance)
        }
    }

    private func edgeAdjustment(_ edge: SimulatorHardwareButtonSpec.Edge, shell: SimulatorShellAsset?) -> CGFloat {
        guard let shell, shell.screen.width > 0 else { return 0 }
        let bounds = shell.bodyBounds ?? CGRect(origin: .zero, size: shell.size)
        let margin = switch edge {
        case .left: shell.screen.minX - bounds.minX
        case .right: bounds.maxX - shell.screen.maxX
        case .top: shell.screen.minY - bounds.minY
        case .bottom: bounds.maxY - shell.screen.maxY
        }
        return margin * screenSize.width / shell.screen.width - bezel - 0.4
    }

    private static func normalizedAspectSize(_ candidate: CGSize, fallback: CGSize) -> CGSize {
        if candidate.width > 0, candidate.height > 0 {
            return candidate
        }
        if fallback.width > 0, fallback.height > 0 {
            return fallback
        }
        return CGSize(width: 402, height: 874)
    }

    private static func fitted(_ content: CGSize, in container: CGSize) -> CGSize {
        guard content.width > 0, content.height > 0,
            container.width > 0, container.height > 0
        else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        return CGSize(width: content.width * scale, height: content.height * scale)
    }
}

/// Immutable visual snapshot of a simulator chassis/screen used for
/// pure-SwiftUI Gaussian blur dissolves when switching devices.
struct SimulatorStageTransitionSnapshot: Identifiable {
    let id = UUID()
    let image: NSImage
    let surfaceSize: CGSize
    let chromeProfile: SimulatorDeviceChromeProfile
    let orientation: SimctlManager.PhysicalOrientation
    let rotationDegrees: Double
    let isAndroid: Bool
}

struct SimulatorStageTransitionState: Identifiable {
    let id = UUID()
    var outgoing: SimulatorStageTransitionSnapshot?
    var incoming: SimulatorStageTransitionSnapshot?
}

/// Pure-SwiftUI transition view rendering either the departing or arriving
/// snapshot so the live `CAMetalLayer` is never mounted until the blur
/// dissolve completes (preventing `NSView` bleed-through and ghosting).
struct SimulatorSwitchOverlayView: View {
    let state: SimulatorStageTransitionState

    var body: some View {
        ZStack {
            if let outgoing = state.outgoing {
                SimulatorTransitionStageView(snapshot: outgoing, direction: .outgoing)
                    .id(outgoing.id)
            }
            if let incoming = state.incoming {
                SimulatorTransitionStageView(snapshot: incoming, direction: .incoming)
                    .id(incoming.id)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Pure-SwiftUI representation of a departing or arriving device that smoothly
/// blurs and dissolves without ever touching the live `CAMetalLayer`.
struct SimulatorTransitionStageView: View {
    enum Direction {
        case outgoing
        case incoming
    }

    let snapshot: SimulatorStageTransitionSnapshot
    let direction: Direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animated = false

    var opacity: Double {
        switch direction {
        case .outgoing: animated ? 0 : 1
        case .incoming: animated ? 1 : 0
        }
    }

    var scale: CGFloat {
        switch direction {
        case .outgoing: animated ? 0.96 : 1.0
        case .incoming: animated ? 1.0 : 0.97
        }
    }

    private var blurRadius: CGFloat {
        switch direction {
        case .outgoing: animated ? 12 : 0
        case .incoming: animated ? 0 : 12
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let profile = snapshot.chromeProfile
            let surfaceSize = snapshot.surfaceSize
            let display = profile.display(matching: surfaceSize)
            let isTurned = snapshot.orientation.isLandscape
            let panelAspect = snapshot.isAndroid
                ? surfaceSize
                : CGSize(
                    width: min(surfaceSize.width, surfaceSize.height),
                    height: max(surfaceSize.width, surfaceSize.height))
            let layout = SimulatorDeviceStageLayout(
                panelAspectSize: panelAspect,
                availableSize: proxy.size,
                isTurned: isTurned,
                isAndroid: snapshot.isAndroid,
                isTablet: profile.isTablet,
                display: display,
                androidCornerRadiiPixels: profile.androidCornerRadiiPixels,
                androidPanelSize: profile.androidPanelSize)
            let screenShape = UnevenRoundedRectangle(
                topLeadingRadius: layout.screenCornerRadii.topLeading,
                bottomLeadingRadius: layout.screenCornerRadii.bottomLeading,
                bottomTrailingRadius: layout.screenCornerRadii.bottomTrailing,
                topTrailingRadius: layout.screenCornerRadii.topTrailing,
                style: .continuous)
            let outerShape = UnevenRoundedRectangle(
                topLeadingRadius: layout.outerCornerRadii.topLeading,
                bottomLeadingRadius: layout.outerCornerRadii.bottomLeading,
                bottomTrailingRadius: layout.outerCornerRadii.bottomTrailing,
                topTrailingRadius: layout.outerCornerRadii.topTrailing,
                style: .continuous)

            Image(nsImage: snapshot.image)
                .resizable()
                .interpolation(.high)
                .frame(width: layout.screenSize.width, height: layout.screenSize.height)
                .background(Color.black)
                .clipShape(screenShape)
                .padding(layout.bezel)
                .background(
                    LinearGradient(
                        colors: [Color(white: 0.115), Color(white: 0.075)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing),
                    in: outerShape)
                .overlay {
                    outerShape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing),
                            lineWidth: 1)
                }
                .rotationEffect(.degrees(snapshot.rotationDegrees))
                .scaleEffect(reduceMotion ? 1 : scale)
                .blur(radius: reduceMotion ? 0 : blurRadius)
                .opacity(opacity)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .allowsHitTesting(false)
        .onAppear {
            let animation: Animation = direction == .outgoing
                ? .easeIn(duration: 0.10)
                : .easeOut(duration: 0.14)
            DispatchQueue.main.async {
                withAnimation(animation) {
                    animated = true
                }
            }
        }
    }
}
