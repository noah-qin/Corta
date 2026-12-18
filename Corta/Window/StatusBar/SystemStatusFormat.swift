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

enum SystemStatusFormat {
    static func bytes(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .memory)
    }
    static func rate(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return bytes(Int64(min(Double(Int64.max - 1024), max(0, value)))) + "/s"
    }
    static func thermal(_ value: ProcessInfo.ThermalState?) -> String {
        guard let value else { return "—" }
        return switch value {
        case .nominal: L10n.text("status.thermal.nominal")
        case .fair: L10n.text("status.thermal.fair")
        case .serious: L10n.text("status.thermal.serious")
        case .critical: L10n.text("status.thermal.critical")
        @unknown default: "—"
        }
    }
    /// Compact visual labels; full names and precision remain in details/AX.
    static func compactBytes(_ value: Int64?) -> String {
        guard let value else { return "—" }
        var amount = Double(max(0, value))
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var index = 0
        while amount >= 1024 && index < units.count - 1 { amount /= 1024; index += 1 }
        return amount.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) + " " + units[index]
    }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let valueAttributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor.labelColor,
    ]

    // A sample can arrive outside the bar's drawing appearance. Changing
    // labelColor's alpha there would freeze the wrong light or dark variant.
    private static func neutral(alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(white: dark ? 1 : 0, alpha: alpha)
        }
    }
    private static let normalLabel = neutral(alpha: 0.68)
    private static let normalMeter = neutral(alpha: 0.42)
    private static let contrastMeter = neutral(alpha: 0.65)

    private static var labelColor: NSColor {
        SystemAccessibility.increaseContrast ? .labelColor : normalLabel
    }

    /// One column. Both network directions belong to the same metric.
    private struct Compact {
        var label: String
        var value: String
        /// The widest value this metric is expected to show, so the metrics
        /// after it keep their place as its digits come and go.
        var template: String
        /// A representative value for centering when this is the last
        /// column. Its full template still determines whether it fits.
        var typical: String?
        var warning: NSColor?
        /// How full, from 0 to 1, for a metric drawn with a meter.
        var fraction: Double?
    }

    private static func columns(_ item: SystemMetrics.Item, metrics: SystemMetrics) -> [Compact] {
        // Just below the next binary unit we can show four digits and a
        // decimal. M is the widest unit initial in the status font.
        var byteTemplate: String { 1023.9.formatted(.number.grouping(.never)) + " MB" }
        let label = L10n.text("status.short.\(item.rawValue)")
        func rate(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "—" }
            return compactBytes(Int64(min(Double(Int64.max - 1024), max(0, value)))) + "/s"
        }
        switch item {
        case .cpu:
            let value = metrics.cpuPercent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) }
            return [Compact(
                label: label, value: value ?? "—", template: (1.0).formatted(.percent.precision(.fractionLength(0))),
                fraction: (metrics.cpuPercent ?? 0) / 100)]
        case .load:
            // The one-minute figure; all three are in the details.
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2)).grouping(.never)
            let value = metrics.load.first.map { $0.formatted(format) }
            return [Compact(label: label, value: value ?? "—", template: 9999.99.formatted(format),
                            typical: 88.88.formatted(format))]
        case .memory:
            let total = compactBytes(Int64(metrics.memoryTotal))
            let fraction = metrics.memoryUsed.map { Double($0) / Double(max(1, metrics.memoryTotal)) }
            let used = compactBytes(metrics.memoryUsed.map(Int64.init))
            return [Compact(label: label, value: used + " / " + total,
                            template: byteTemplate + " / " + total, typical: "88.8 GB / " + total,
                            fraction: fraction ?? 0)]
        case .network:
            // The arrows say what it is; the interface is in the details.
            return [
                Compact(label: "", value: "↓ \(rate(metrics.downloadRate))", template: "↓ " + byteTemplate + "/s"),
                Compact(label: "", value: "↑ \(rate(metrics.uploadRate))", template: "↑ " + byteTemplate + "/s",
                        typical: "↑ 88.8 KB/s"),
            ]
        case .disk:
            return [Compact(label: label, value: compactBytes(metrics.diskAvailable),
                            template: byteTemplate, typical: "888 GB")]
        case .thermal:
            guard let state = metrics.thermal, state != .nominal else { return [] }
            let warning: NSColor? = switch state {
            case .serious: .systemOrange
            case .critical: .systemRed
            default: nil
            }
            return [Compact(label: label, value: thermal(state), template: thermalTemplate, warning: warning)]
        }
    }

    private static let thermalTemplate: String = {
        let states: [ProcessInfo.ThermalState] = [.fair, .serious, .critical]
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: attributes).width }
        return states.map { thermal($0) }.max { width($0) < width($1) } ?? ""
    }()

    /// Looked up once; its palette colour resolves when the bar draws.
    private static let hostSymbol = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .regular)
            .applying(.init(paletteColors: [.labelColor])))

    private struct Cell {
        let text: NSAttributedString
        let width: CGFloat
        let trailingAllowance: CGFloat
    }

    private struct Group {
        let item: SystemMetrics.Item
        let cells: [Cell]
        static let rateGap: CGFloat = 6
        var width: CGFloat {
            cells.reduce(0) { $0 + $1.width } + CGFloat(cells.count - 1) * Self.rateGap
        }
    }

    private static func cell(_ part: Compact) -> Cell {
        let labelAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor]
        let prefix = part.label.isEmpty ? "" : part.label + " "
        let cell = NSMutableAttributedString(string: prefix, attributes: labelAttributes)
        var meterWidth: CGFloat = 0
        if let fraction = part.fraction {
            let space = NSAttributedString(string: " ", attributes: valueAttributes)
            let meter = meter(fraction)
            cell.append(meter)
            cell.append(space)
            meterWidth = meter.size().width + space.size().width
        }
        var attributes = valueAttributes
        if let warning = part.warning { attributes[.foregroundColor] = warning }
        cell.append(NSAttributedString(string: part.value, attributes: attributes))
        @MainActor func measure(_ value: String) -> CGFloat {
            ceil(((prefix + value) as NSString).size(withAttributes: valueAttributes).width + meterWidth)
        }
        let reserved = max(measure(part.template), ceil(cell.size().width))
        let allowance = part.typical.map { reserved - measure($0) } ?? 0
        return Cell(text: cell, width: reserved, trailingAllowance: allowance)
    }

    /// The host mark and "Local", where the line starts.
    private static func leading() -> NSMutableAttributedString {
        let line = NSMutableAttributedString()
        if let host = hostSymbol {
            let attachment = NSTextAttachment()
            attachment.image = host
            attachment.bounds = NSRect(x: 0, y: (font.capHeight - host.size.height) / 2,
                                       width: host.size.width, height: host.size.height)
            line.append(NSAttributedString(attachment: attachment))
            line.append(NSAttributedString(string: " ", attributes: valueAttributes))
        }
        line.append(NSAttributedString(string: L10n.text("status.local"), attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: labelColor,
        ]))
        return line
    }

    /// Keep thermal warnings and the two resource meters longest. Load
    /// overlaps CPU, disk changes slowly, and the network pair needs two
    /// columns. Hiding a group never changes the order of the others.
    private static let removalOrder: [SystemMetrics.Item] = [.load, .disk, .network, .memory, .cpu, .thermal]

    private static func fit(_ groups: inout [Group], available: CGFloat) -> (gap: CGFloat, indent: CGFloat) {
        // Share spare room only between metrics. Beyond 32 pt split the
        // rest between the two ends of the row, including the host mark.
        var spare = available - groups.reduce(0) { $0 + $1.width }
        for item in removalOrder {
            if spare >= 10 * CGFloat(groups.count) { break }
            if let index = groups.firstIndex(where: { $0.item == item }) {
                spare += groups.remove(at: index).width
            }
        }
        let count = CGFloat(groups.count)
        // Keep room for a wider final value without centering its unused
        // padding or letting live samples move the entire row.
        let tail = groups.last?.cells.last?.trailingAllowance ?? 0
        let gap = groups.isEmpty ? 0 : min(32, max(10, floor((spare - tail) / count)))
        let remaining = max(0, spare - gap * count)
        return (gap, min(remaining, floor((remaining + tail) / 2)))
    }

    static func compactLine(_ items: [SystemMetrics.Item], metrics: SystemMetrics,
                            width: CGFloat) -> NSAttributedString {
        let line = leading()
        var groups = items.compactMap { item -> Group? in
            let cells = columns(item, metrics: metrics).map(cell)
            return cells.isEmpty ? nil : Group(item: item, cells: cells)
        }
        var x = ceil(line.size().width)
        // Leave four points for the borderless button's title insets.
        let (gap, indent) = fit(&groups, available: width - 4 - x)
        x += indent
        var stops: [NSTextTab] = []
        for group in groups {
            for (index, cell) in group.cells.enumerated() {
                x += index == 0 ? gap : Group.rateGap
                stops.append(NSTextTab(textAlignment: .left, location: x))
                x += cell.width
                line.append(NSAttributedString(string: "\t", attributes: valueAttributes))
                line.append(cell.text)
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = indent
        paragraph.tabStops = stops
        paragraph.lineBreakMode = .byClipping
        line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
        return line
    }

    static func meterColor(_ level: Double) -> NSColor {
        if level >= 0.9 { return .systemRed }
        if level >= 0.75 { return .systemOrange }
        return SystemAccessibility.increaseContrast ? contrastMeter : normalMeter
    }

    /// A small capsule meter, neutral until three quarters full. Drawn when
    /// the bar draws, so its colours follow the bar's appearance.
    private static func meter(_ fraction: Double) -> NSAttributedString {
        let size = NSSize(width: 26, height: 5)
        let level = min(1, max(0, fraction.isFinite ? fraction : 0))
        let color = meterColor(level)
        let image = NSImage(size: size, flipped: false) { rect in
            let track = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
            NSColor.labelColor.withAlphaComponent(0.1).setFill()
            track.fill()
            guard level > 0 else { return true }
            let width = max(rect.height, rect.width * level)
            let fill = NSRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)
            color.setFill()
            NSBezierPath(roundedRect: fill, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: ((font.capHeight - size.height) / 2).rounded(),
                                   width: size.width, height: size.height)
        return NSAttributedString(attachment: attachment)
    }

    static func text(_ item: SystemMetrics.Item, metrics: SystemMetrics) -> String {
        let value: String
        switch item {
        case .cpu:
            value = metrics.cpuPercent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) } ?? "—"
        case .load:
            value = metrics.load.map { $0.formatted(.number.precision(.fractionLength(2))) }.joined(separator: " / ")
        case .memory: value = bytes(metrics.memoryUsed.map(Int64.init)) + " / " + bytes(Int64(metrics.memoryTotal))
        case .network:
            value = "\(metrics.networkInterface ?? "—") ↓ \(rate(metrics.downloadRate)) ↑ \(rate(metrics.uploadRate))"
        case .disk: value = bytes(metrics.diskAvailable)
        case .thermal: value = thermal(metrics.thermal)
        }
        return L10n.text("status.item.\(item.rawValue)") + " " + (value.isEmpty ? "—" : value)
    }
}
