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
import CoreGraphics
import Foundation

/// Apple DeviceKit chrome loaded at runtime from the installed Xcode /
/// CoreSimulator files. Nothing in this type is checked into the repository.
nonisolated struct SimulatorOfficialAppleChrome: Sendable, Equatable {
    struct Slice: Sendable, Equatable {
        let topLeft: String
        let top: String
        let topRight: String
        let left: String
        let right: String
        let bottomLeft: String
        let bottom: String
        let bottomRight: String
    }

    /// Portrait chrome canvas in DeviceKit points, including shadow padding.
    let canvasSize: CGSize
    /// Screen rectangle inside `canvasSize`, top-left origin, in points.
    let screenRect: CGRect
    let compositePDFPath: String?
    let slice: Slice?
    let framebufferMaskPath: String?
    let screenCornerRadiusPoints: CGFloat
}

/// Rasterizes official DeviceKit PDFs and punches the display hole so the
/// live simulator framebuffer can sit flush with Apple's bezel art.
nonisolated enum SimulatorAppleChromeRasterizer {
    static func pdfSize(at path: String) -> CGSize? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let text = String(data: data, encoding: .isoLatin1),
            let range = text.range(
                of: #"/MediaBox\s*\[\s*[0-9.-]+\s+[0-9.-]+\s+[0-9.-]+\s+[0-9.-]+\s*\]"#,
                options: .regularExpression)
        else { return nil }
        let numbers = String(text[range])
            .split(whereSeparator: { !($0.isNumber || $0 == "." || $0 == "-") })
            .compactMap { Double($0) }
        guard numbers.count == 4 else { return nil }
        let width = abs(numbers[2] - numbers[0])
        let height = abs(numbers[3] - numbers[1])
        guard width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    static func chassisImage(
        chrome: SimulatorOfficialAppleChrome,
        scale: CGFloat
    ) -> NSImage? {
        let scale = max(1, scale)
        let pixelWidth = max(1, Int((chrome.canvasSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((chrome.canvasSize.height * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        if let composite = chrome.compositePDFPath {
            drawPDF(composite, in: CGRect(origin: .zero, size: chrome.canvasSize), context: ctx)
        } else if let slice = chrome.slice {
            drawSlice(slice, canvas: chrome.canvasSize, context: ctx)
        } else {
            return nil
        }

        punchScreenHole(chrome: chrome, context: ctx)
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: chrome.canvasSize)
    }

    static func maskImage(chrome: SimulatorOfficialAppleChrome, scale: CGFloat) -> NSImage? {
        let scale = max(1, scale)
        let size = chrome.screenRect.size
        let pixelWidth = max(1, Int((size.width * scale).rounded()))
        let pixelHeight = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        if let maskPath = chrome.framebufferMaskPath {
            drawPDF(maskPath, in: CGRect(origin: .zero, size: size), context: ctx)
        } else {
            let radius = max(0, chrome.screenCornerRadiusPoints)
            let path = CGPath(
                roundedRect: CGRect(origin: .zero, size: size),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.addPath(path)
            ctx.fillPath()
        }
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: size)
    }

    static func buttonImage(at path: String, scale: CGFloat) -> NSImage? {
        guard let size = pdfSize(at: path) else { return nil }
        let scale = max(1, scale)
        let pixelWidth = max(1, Int((size.width * scale).rounded()))
        let pixelHeight = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        drawPDF(path, in: CGRect(origin: .zero, size: size), context: ctx)
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: size)
    }

    private static func drawSlice(
        _ slice: SimulatorOfficialAppleChrome.Slice,
        canvas: CGSize,
        context: CGContext
    ) {
        let tl = pdfSize(at: slice.topLeft) ?? .zero
        let tr = pdfSize(at: slice.topRight) ?? .zero
        let bl = pdfSize(at: slice.bottomLeft) ?? .zero
        let br = pdfSize(at: slice.bottomRight) ?? .zero
        let top = pdfSize(at: slice.top) ?? CGSize(width: 1, height: tl.height)
        let bottom = pdfSize(at: slice.bottom) ?? CGSize(width: 1, height: bl.height)
        let left = pdfSize(at: slice.left) ?? CGSize(width: tl.width, height: 1)
        let right = pdfSize(at: slice.right) ?? CGSize(width: tr.width, height: 1)

        // DeviceKit PDFs use a bottom-left origin; canvas here is also bottom-left
        // because the bitmap context is not flipped.
        drawPDF(slice.topLeft, in: CGRect(x: 0, y: canvas.height - tl.height, width: tl.width, height: tl.height), context: context)
        drawPDF(slice.topRight, in: CGRect(x: canvas.width - tr.width, y: canvas.height - tr.height, width: tr.width, height: tr.height), context: context)
        drawPDF(slice.bottomLeft, in: CGRect(x: 0, y: 0, width: bl.width, height: bl.height), context: context)
        drawPDF(slice.bottomRight, in: CGRect(x: canvas.width - br.width, y: 0, width: br.width, height: br.height), context: context)

        let topWidth = max(0, canvas.width - tl.width - tr.width)
        if topWidth > 0 {
            drawPDF(
                slice.top,
                in: CGRect(x: tl.width, y: canvas.height - top.height, width: topWidth, height: top.height),
                context: context)
        }
        let bottomWidth = max(0, canvas.width - bl.width - br.width)
        if bottomWidth > 0 {
            drawPDF(
                slice.bottom,
                in: CGRect(x: bl.width, y: 0, width: bottomWidth, height: bottom.height),
                context: context)
        }
        let leftHeight = max(0, canvas.height - tl.height - bl.height)
        if leftHeight > 0 {
            drawPDF(
                slice.left,
                in: CGRect(x: 0, y: bl.height, width: left.width, height: leftHeight),
                context: context)
        }
        let rightHeight = max(0, canvas.height - tr.height - br.height)
        if rightHeight > 0 {
            drawPDF(
                slice.right,
                in: CGRect(x: canvas.width - right.width, y: br.height, width: right.width, height: rightHeight),
                context: context)
        }
    }

    private static func punchScreenHole(chrome: SimulatorOfficialAppleChrome, context: CGContext) {
        let rect = chrome.screenRect
        // Convert top-left screen rect into the bottom-left PDF context.
        let hole = CGRect(
            x: rect.minX,
            y: chrome.canvasSize.height - rect.maxY,
            width: rect.width,
            height: rect.height)
        context.saveGState()
        context.setBlendMode(.destinationOut)
        if let maskPath = chrome.framebufferMaskPath {
            drawPDF(maskPath, in: hole, context: context)
        } else {
            let radius = max(0, chrome.screenCornerRadiusPoints)
            context.setFillColor(gray: 0, alpha: 1)
            context.addPath(
                CGPath(
                    roundedRect: hole,
                    cornerWidth: radius,
                    cornerHeight: radius,
                    transform: nil))
            context.fillPath()
        }
        context.restoreGState()
    }

    private static func drawPDF(_ path: String, in rect: CGRect, context: CGContext) {
        guard rect.width > 0, rect.height > 0,
            let doc = CGPDFDocument(URL(fileURLWithPath: path) as CFURL),
            let page = doc.page(at: 1)
        else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        let box = page.getBoxRect(.mediaBox)
        if box.width > 0, box.height > 0 {
            context.scaleBy(x: rect.width / box.width, y: rect.height / box.height)
        }
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        context.restoreGState()
    }
}
