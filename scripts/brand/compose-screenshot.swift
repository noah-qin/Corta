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

// Composes the README and social screenshots from shadowless window captures
// (`screencapture -o -l <window id>`), so every image gets the same shadow,
// margin and type. Pure AppKit; compile it (the interpreter has crashed on
// long runs) and run it from anywhere:
//
//   swiftc -O scripts/brand/compose-screenshot.swift -o /tmp/compose
//   /tmp/compose plain   window.png out.png
//   /tmp/compose poster  window.png out.png "Title" "Subtitle"
//   /tmp/compose overlay window.png floating.png dx dy out.png
//
// `plain` is the window and its shadow on a transparent canvas (the README
// images). A capture's square corners are clipped to the window's continuous
// corner first: `screencapture` leaves the desktop there, which otherwise
// sticks out past the rounded frame. `poster` is a 1620 × 2160 card: title,
// subtitle, the window, and the project's address at the foot. `overlay`
// lays a separate window — the command palette, a popover — onto a capture
// at an offset in pixels from the window's top-left corner.

import AppKit
import QuartzCore

/// macOS 26 rounds a window with a compact toolbar to 16 pt. The same
/// measurement as `TerminalLayout.windowCornerRadius`.
let windowCornerRadius: CGFloat = 16

/// A capture as an image that keeps its alpha. Drawing the
/// `NSBitmapImageRep` itself scaled filled the window's transparent rounded
/// corners with black, which read as square corners.
struct Capture {
    let image: NSImage
    let pixelsWide: Int
    let pixelsHigh: Int
    /// Capture pixels per point. `screencapture` records this on the file
    /// (144 dpi on a Retina display); the corner radius is in points.
    let scale: CGFloat
    let colorSpace: CGColorSpace
    /// Straight RGBA, top row first, one byte per channel.
    let bytes: Data

    func draw(in rect: NSRect) {
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
    }
}

func load(_ path: String) -> Capture {
    guard let data = FileManager.default.contents(atPath: path),
        let rep = NSBitmapImageRep(data: data), let source = rep.cgImage,
        let space = source.colorSpace, let raw = rep.bitmapData
    else { fatalError("cannot read \(path)") }
    let width = rep.pixelsWide, height = rep.pixelsHigh
    guard width > 0, height > 0, rep.bitsPerPixel == 32, rep.samplesPerPixel == 4, !rep.isPlanar,
        source.alphaInfo == .last
    else { fatalError("unsupported bitmap \(path)") }
    let scale = CGFloat(width) / rep.size.width
    guard scale.isFinite, scale > 0 else { fatalError("unsupported scale \(path)") }
    var bytes = Data(count: width * height * 4)
    bytes.withUnsafeMutableBytes { destination in
        guard let base = destination.baseAddress else { return }
        for row in 0..<height {
            let from = raw.advanced(by: row * rep.bytesPerRow)
            (base + row * width * 4).copyMemory(from: from, byteCount: width * 4)
        }
    }
    return Capture(
        image: image(bytes: bytes, width: width, height: height, space: space),
        pixelsWide: width, pixelsHigh: height, scale: scale, colorSpace: space, bytes: bytes)
}

func image(bytes: Data, width: Int, height: Int, space: CGColorSpace) -> NSImage {
    guard let provider = CGDataProvider(data: bytes as CFData),
        let cgImage = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false,
            intent: .relativeColorimetric)
    else { fatalError("could not build an image") }
    return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
}

/// Coverage of the window's continuous corner, 0...255, top row first.
/// `screencapture -o -l` keeps the square backing-store corners; clipping to
/// this curve removes them without taking the 1 px rim, which lies on the
/// curve. The radius is the window's own, in pixels.
func windowCoverage(width: Int, height: Int, radius: CGFloat) -> [UInt8] {
    var rendered = [UInt8](repeating: 0, count: width * height * 4)
    var drewMask = false
    rendered.withUnsafeMutableBytes { raw in
        guard let context = CGContext(
            data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        drewMask = true
        let layer = CALayer()
        layer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        layer.contentsScale = 1
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.backgroundColor = CGColor(gray: 1, alpha: 1)
        layer.masksToBounds = true
        layer.render(in: context)
    }
    guard drewMask else { fatalError("could not build the window mask") }
    var coverage = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            // The layer renders with a bottom-left origin.
            let renderedRow = height - 1 - y
            coverage[y * width + x] = rendered[(renderedRow * width + x) * 4 + 3]
        }
    }
    return coverage
}

func masked(_ capture: Capture) -> Capture {
    let width = capture.pixelsWide, height = capture.pixelsHigh
    let coverage = windowCoverage(
        width: width, height: height, radius: windowCornerRadius * capture.scale)
    var bytes = capture.bytes
    bytes.withUnsafeMutableBytes { raw in
        guard let pixels = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        for index in 0..<(width * height) {
            let factor = Int(coverage[index])
            let alpha = index * 4 + 3
            if factor == 255 { continue }
            pixels[alpha] = UInt8((Int(pixels[alpha]) * factor + 127) / 255)
            if pixels[alpha] == 0 {
                pixels[alpha - 3] = 0
                pixels[alpha - 2] = 0
                pixels[alpha - 1] = 0
            }
        }
    }
    return Capture(
        image: image(bytes: bytes, width: width, height: height, space: capture.colorSpace),
        pixelsWide: width, pixelsHigh: height, scale: capture.scale,
        colorSpace: capture.colorSpace, bytes: bytes)
}

func save(_ image: NSImage, size: NSSize, to path: String) {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { fatalError("could not allocate \(path)") }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    write(rep, to: path)
}

func write(_ rep: NSBitmapImageRep, to path: String) {
    guard let png = rep.representation(using: .png, properties: [:]) else {
        FileHandle.standardError.write(Data("could not encode \(path) as PNG\n".utf8))
        exit(1)
    }
    do {
        try png.write(to: URL(fileURLWithPath: path))
    } catch {
        FileHandle.standardError.write(Data("could not write \(path): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

func write(_ image: CGImage, to path: String) {
    write(NSBitmapImageRep(cgImage: image), to: path)
}

/// The window, drawn at `rect` with the shadow macOS gives a key window.
func drawWindow(_ window: Capture, in rect: NSRect, scale: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 46 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -18 * scale)
    shadow.set()
    window.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
}

func plain(_ windowPath: String, _ out: String) {
    let window = masked(load(windowPath))
    let margin = 120
    let width = window.pixelsWide + margin * 2
    let height = window.pixelsHigh + margin * 2
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: window.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fatalError("could not allocate \(out)") }
    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    context.interpolationQuality = .none
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    graphics.imageInterpolation = .none
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    let origin = CGFloat(margin)
    drawWindow(
        window,
        in: NSRect(
            x: origin, y: origin + 10, width: CGFloat(window.pixelsWide),
            height: CGFloat(window.pixelsHigh)),
        scale: 1)
    NSGraphicsContext.restoreGraphicsState()
    // The shadow draw above can filter the window. Stamp the masked pixels
    // back so glyphs and the rim stay the capture's own, and so a transparent
    // corner keeps the shadow that was just drawn under it.
    stamp(window, onto: context, margin: margin)
    guard let composed = context.makeImage() else { fatalError("could not read \(out)") }
    write(composed, to: out)
}

func stamp(_ window: Capture, onto context: CGContext, margin: Int) {
    guard let base = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
    let rowBytes = context.bytesPerRow
    let width = window.pixelsWide
    window.bytes.withUnsafeBytes { raw in
        guard let pixels = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        // Bitmap storage is top-row first. The context's y axis runs the
        // other way, so the row the shadow was drawn into is the complement.
        let contextHeight = context.height
        for y in 0..<window.pixelsHigh {
            let fromBottom = margin + 10 + (window.pixelsHigh - 1 - y)
            let row = contextHeight - 1 - fromBottom
            for x in 0..<width {
                let source = (y * width + x) * 4
                let alpha = Int(pixels[source + 3])
                if alpha == 0 { continue }
                let destination = row * rowBytes + (margin + x) * 4
                base[destination] = UInt8((Int(pixels[source]) * alpha + 127) / 255)
                base[destination + 1] = UInt8((Int(pixels[source + 1]) * alpha + 127) / 255)
                base[destination + 2] = UInt8((Int(pixels[source + 2]) * alpha + 127) / 255)
                base[destination + 3] = pixels[source + 3]
            }
        }
    }
}

/// Centred system-font text in one of the poster's greys.
func posterText(
    _ string: String, size: CGFloat, weight: NSFont.Weight, white: CGFloat, kern: CGFloat? = nil
) -> NSAttributedString {
    let center = NSMutableParagraphStyle()
    center.alignment = .center
    var attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor(white: white, alpha: 1), .paragraphStyle: center,
    ]
    if let kern { attributes[.kern] = kern }
    return NSAttributedString(string: string, attributes: attributes)
}

func poster(_ windowPath: String, _ out: String, title: String, subtitle: String) {
    let window = masked(load(windowPath))
    let size = NSSize(width: 1620, height: 2160)
    let maxWidth: CGFloat = 1440, maxHeight: CGFloat = 1180
    let scale = min(maxWidth / CGFloat(window.pixelsWide), maxHeight / CGFloat(window.pixelsHigh), 1)
    let windowSize = NSSize(
        width: CGFloat(window.pixelsWide) * scale, height: CGFloat(window.pixelsHigh) * scale)

    let titleText = posterText(title, size: 92, weight: .bold, white: 0.11, kern: -1.5)
    let subtitleText = posterText(subtitle, size: 42, weight: .medium, white: 0.36)
    let footerText = posterText("Corta · github.com/noah-qin/Corta", size: 34, weight: .regular, white: 0.42)
    let textWidth: CGFloat = 1380
    let titleHeight = ceil(titleText.boundingRect(
        with: NSSize(width: textWidth, height: 1000), options: .usesLineFragmentOrigin).height)
    let subtitleHeight = ceil(subtitleText.boundingRect(
        with: NSSize(width: textWidth, height: 1000), options: .usesLineFragmentOrigin).height)
    let gapTitle: CGFloat = 34, gapWindow: CGFloat = 96
    let block = titleHeight + gapTitle + subtitleHeight + gapWindow + windowSize.height
    // The block sits a little above the middle, as the eye expects.
    let top = (size.height - block) / 2 + 40

    let image = NSImage(size: size, flipped: false) { bounds in
        NSGradient(colors: [
            NSColor(srgbRed: 0.957, green: 0.957, blue: 0.949, alpha: 1),
            NSColor(srgbRed: 0.902, green: 0.925, blue: 0.957, alpha: 1),
        ])!.draw(in: bounds, angle: -90)
        var y = size.height - top - titleHeight
        titleText.draw(
            with: NSRect(x: (size.width - textWidth) / 2, y: y, width: textWidth, height: titleHeight),
            options: .usesLineFragmentOrigin)
        y -= gapTitle + subtitleHeight
        subtitleText.draw(
            with: NSRect(x: (size.width - textWidth) / 2, y: y, width: textWidth, height: subtitleHeight),
            options: .usesLineFragmentOrigin)
        y -= gapWindow + windowSize.height
        drawWindow(
            window,
            in: NSRect(x: (size.width - windowSize.width) / 2, y: y, width: windowSize.width,
                height: windowSize.height),
            scale: 1)
        footerText.draw(
            with: NSRect(x: 0, y: 150, width: size.width, height: 60), options: .usesLineFragmentOrigin)
        return true
    }
    save(image, size: size, to: out)
}

func overlay(_ windowPath: String, _ floatingPath: String, dx: CGFloat, dy: CGFloat, _ out: String) {
    let window = masked(load(windowPath))
    let floating = load(floatingPath)
    let windowWidth = CGFloat(window.pixelsWide), windowHeight = CGFloat(window.pixelsHigh)
    let floatingWidth = CGFloat(floating.pixelsWide), floatingHeight = CGFloat(floating.pixelsHigh)
    // A popover may hang past the window's edge, as it does on screen: the
    // canvas grows to hold it, transparent where neither is.
    let extra: CGFloat = 40
    let width = max(windowWidth, dx + floatingWidth + extra), height = max(windowHeight, dy + floatingHeight + extra)
    let size = NSSize(width: width, height: height)
    let image = NSImage(size: size, flipped: false) { _ in
        window.draw(in: NSRect(x: 0, y: height - windowHeight, width: windowWidth, height: windowHeight))
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 36
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.set()
        floating.draw(in: NSRect(x: dx, y: height - dy - floatingHeight, width: floatingWidth, height: floatingHeight))
        NSGraphicsContext.restoreGraphicsState()
        return true
    }
    save(image, size: size, to: out)
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "plain" where args.count == 4: plain(args[2], args[3])
case "poster" where args.count == 6: poster(args[2], args[3], title: args[4], subtitle: args[5])
case "overlay" where args.count == 7:
    overlay(args[2], args[3], dx: CGFloat(Double(args[4])!), dy: CGFloat(Double(args[5])!), args[6])
default:
    FileHandle.standardError.write(Data("usage: see the comment at the top of this file\n".utf8))
    exit(2)
}
