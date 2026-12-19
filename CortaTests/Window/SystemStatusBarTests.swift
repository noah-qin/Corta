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
import Synchronization
import Testing

@testable import Corta

/// `stop` removes the bar's observations by name rather than every one
/// registered on the view, so it has to name each of them.
@MainActor
struct SystemStatusBarTests {
    /// A refresh puts `isHidden` back to what the configuration says, and
    /// reports the change; setting the opposite state makes a refresh observable.
    private func refreshes(_ bar: SystemStatusBar, on name: Notification.Name, object: NSWindow? = nil) -> Bool {
        var reported = false
        bar.onVisibilityChange = { reported = true }
        bar.isHidden = ConfigurationStore.shared.configuration.statusBar
        NotificationCenter.default.post(name: name, object: object)
        bar.onVisibilityChange = nil
        return reported
    }

    @Test("the bar refreshes on its notifications until it is stopped, not after")
    func stopDetachesEveryNotification() {
        let bar = SystemStatusBar(frame: NSRect(x: 0, y: 0, width: 400, height: SystemStatusBar.height))
        #expect(!refreshes(bar, on: SystemMetricsStore.didChange))
        #expect(refreshes(bar, on: ConfigurationStore.didChange))
        bar.stop()
        for name in [
            ConfigurationStore.didChange, SystemMetricsStore.didChange,
            NSWindow.didChangeOcclusionStateNotification, AppearanceController.didChange,
            AppearanceController.paletteDidStep,
        ] {
            #expect(!refreshes(bar, on: name), "still observing \(name.rawValue) after stop")
        }
    }

    @Test("occlusion changes refresh only the bar in the affected window")
    func ignoresUnrelatedWindows() {
        let bar = SystemStatusBar(frame: NSRect(x: 0, y: 0, width: 400, height: SystemStatusBar.height))
        let owner = NSWindow(contentRect: bar.frame, styleMask: .borderless, backing: .buffered, defer: true)
        let other = NSWindow(contentRect: bar.frame, styleMask: .borderless, backing: .buffered, defer: true)
        owner.contentView = bar
        defer { bar.stop() }
        let name = NSWindow.didChangeOcclusionStateNotification
        #expect(!refreshes(bar, on: name, object: other))
        #expect(refreshes(bar, on: name, object: owner))
    }

    @Test("meters stay neutral until 75% and turn red at 90%")
    func meterThresholds() {
        let normal = SystemStatusFormat.meterColor(0.749)
        #expect(normal == SystemStatusFormat.meterColor(0))
        #expect(normal != .controlAccentColor)
        #expect(normal.alphaComponent < NSColor.labelColor.alphaComponent)
        #expect(SystemStatusFormat.meterColor(0.75) == .systemOrange)
        #expect(SystemStatusFormat.meterColor(0.899) == .systemOrange)
        #expect(SystemStatusFormat.meterColor(0.9) == .systemRed)
    }

    @Test("the same sampled labels and meter follow the canvas at draw time")
    func colorsFollowDrawingAppearance() throws {
        let line = SystemStatusFormat.compactLine([.cpu], metrics: SystemMetrics(cpuPercent: 20), width: 440)
        let label = try #require(line.attribute(.foregroundColor, at: line.length - 1, effectiveRange: nil) as? NSColor)
        let meter = SystemStatusFormat.meterColor(0.2)
        let local = try #require(line.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor)
        let index = (line.string as NSString).range(of: L10n.text("status.short.cpu")).location
        try #require(index != NSNotFound)
        let cpu = try #require(line.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor)
        for dark in [false, true] {
            let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
            appearance.performAsCurrentDrawingAppearance {
                for color in [local, cpu, label, meter] {
                    let rgb = color.usingColorSpace(.sRGB)
                    #expect(rgb != nil)
                    #expect(((rgb?.redComponent ?? 0) > 0.5) == dark)
                    #expect(rgb?.redComponent == rgb?.blueComponent)
                    #expect(rgb?.redComponent == rgb?.greenComponent)
                }
            }
        }
    }

    @Test("thermal state is quiet when nominal and coloured at both warning levels")
    func thermalShowsOnlyWhenItMatters() {
        let local = SystemStatusFormat.compactLine([], metrics: SystemMetrics(), width: 440)
        for state in [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical] {
            let metrics = SystemMetrics(thermal: state)
            let line = SystemStatusFormat.compactLine([.thermal], metrics: metrics, width: 440)
            if state == .nominal {
                #expect(line.string == local.string)
                continue
            }
            let value = SystemStatusFormat.thermal(state)
            #expect(line.string.hasSuffix(value))
            let color = line.attribute(.foregroundColor, at: line.length - 1, effectiveRange: nil) as? NSColor
            let expected: NSColor = state == .critical ? .systemRed : state == .serious ? .systemOrange : .labelColor
            #expect(color == expected)
        }
    }

    private func stops(_ line: NSAttributedString) throws -> [CGFloat] {
        let style = try #require(line.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.lineBreakMode == .byClipping)
        #expect(style.tabStops.allSatisfy { $0.alignment == .left })
        return style.tabStops.map(\.location)
    }

    /// A stop alone does not tell us where an arrow inside a column was drawn.
    private func positions(_ line: NSAttributedString, of strings: [String]) throws -> [CGFloat] {
        let storage = NSTextStorage(attributedString: line)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1600, height: 50))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return try strings.map { string in
            let index = (line.string as NSString).range(of: string).location
            try #require(index != NSNotFound)
            return layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: index)).x
        }
    }

    @Test("either rate can change units without moving either arrow, disk or heat")
    func networkColumnsHoldTheirPlace() throws {
        let items: [SystemMetrics.Item] = [.network, .disk, .thermal]
        let labels = ["↓", "↑", L10n.text("status.short.disk"), L10n.text("status.short.thermal")]
        var metrics = SystemMetrics(thermal: .serious)
        let rates: [Double] = [0, 94.2 * 1024, 12.8 * 1_048_576, 1023.9 * 1_048_576]
        for width: CGFloat in [900, 1560] {
            let initial = SystemStatusFormat.compactLine(items, metrics: metrics, width: width)
            let expected = try stops(initial)
            #expect(expected.count == 4)
            for rate in rates {
                for download in [true, false] {
                    metrics.downloadRate = download ? rate : 812 * 1024
                    metrics.uploadRate = download ? 812 * 1024 : rate
                    let line = SystemStatusFormat.compactLine(items, metrics: metrics, width: width)
                    #expect(try stops(line) == expected)
                    #expect(try positions(line, of: labels) == expected)
                }
            }
        }
    }

    @Test("metric gaps expand only to 32 points while the two rate columns stay together")
    func cappedSpacing() throws {
        let metrics = SystemMetrics(memoryTotal: 24 << 30, thermal: .fair)
        func tabs(_ width: CGFloat) throws -> [CGFloat] {
            try stops(SystemStatusFormat.compactLine(SystemMetrics.Item.allCases, metrics: metrics, width: width))
        }
        let compact = try tabs(820)
        let wide = try tabs(1200)
        let local = SystemStatusFormat.compactLine([], metrics: metrics, width: 440)
        try #require(compact.count == 7 && wide.count == 7)
        #expect(compact[0] < wide[0])
        let line = SystemStatusFormat.compactLine(SystemMetrics.Item.allCases, metrics: metrics, width: 1200)
        let style = try #require(line.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(wide[0] == style.firstLineHeadIndent + ceil(local.size().width) + 32)
        #expect(compact[4] - compact[3] == wide[4] - wide[3])
        #expect(try tabs(1560) == wide.map { $0 + 180 })
    }

    @Test("the host icon and the last reading share the width left after centering")
    func rowIsCenteredWithoutFollowingTheLastSample() throws {
        var metrics = SystemMetrics(cpuPercent: 21, memoryUsed: 20 << 30, memoryTotal: 32 << 30,
                                    downloadRate: 600_000, uploadRate: 33_000, diskAvailable: 458 << 30)
        let items = SystemMetrics.Item.allCases
        for width: CGFloat in [880, 1526] {
            metrics.diskAvailable = 458 << 30
            let line = SystemStatusFormat.compactLine(items, metrics: metrics, width: width)
            let style = try #require(line.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            let leading = style.firstLineHeadIndent
            #expect(leading > 0)
            #expect(abs(leading - (width - 4 - line.size().width)) <= 2)
            metrics.diskAvailable = 1
            let short = SystemStatusFormat.compactLine(items, metrics: metrics, width: width)
            #expect(try stops(short) == stops(line))
        }
    }

    @Test("narrowing removes whole groups in priority order, independent of the sampled digits")
    func wholeMetricsFit() throws {
        let items = SystemMetrics.Item.allCases
        let idle = SystemMetrics(cpuPercent: 4, load: [0.5], memoryUsed: 1 << 30, memoryTotal: 24 << 30,
                                 downloadRate: 0, uploadRate: 0, diskAvailable: 1, thermal: .serious)
        let busy = SystemMetrics(cpuPercent: 100, load: [1234.56], memoryUsed: 23 << 30, memoryTotal: 24 << 30,
                                 downloadRate: 1023.9 * 1024, uploadRate: 12.8 * 1_048_576,
                                 diskAvailable: 1_073_600_000, thermal: .critical)
        let local = SystemStatusFormat.compactLine([], metrics: idle, width: 100)
        #expect(local.string.contains(L10n.text("status.local")))
        #expect(local.attribute(.attachment, at: 0, effectiveRange: nil) != nil)
        var remaining = items
        let order: [SystemMetrics.Item] = [.load, .disk, .network, .memory, .cpu, .thermal]
        var expected = [SystemStatusFormat.compactLine(items, metrics: idle, width: 900).string]
        for item in order {
            remaining.removeAll { $0 == item }
            expected.append(SystemStatusFormat.compactLine(remaining, metrics: idle, width: 900).string)
        }
        var seen = [String]()
        for width in stride(from: CGFloat(900), through: 100, by: -8) {
            let line = SystemStatusFormat.compactLine(items, metrics: idle, width: width)
            let peak = SystemStatusFormat.compactLine(items, metrics: busy, width: width)
            #expect(try stops(line) == stops(peak))
            #expect(line.size().width <= width - 4)
            #expect(peak.size().width <= width - 4)
            if seen.last != line.string { seen.append(line.string) }
        }
        #expect(seen == expected)
        #expect(seen.last == local.string)
    }

    /// Every bar redraws on the notification; an unchanged sample used to
    /// send it every two seconds regardless.
    @Test("an unchanged sample posts no change")
    func unchangedSamplePostsNothing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("config")
        try "status-bar = true\n".write(to: file, atomically: true, encoding: .utf8)
        let config = ConfigurationStore(fileURL: file)
        var fixed = SystemMetrics()
        fixed.cpuPercent = 12
        let constant = fixed
        let metrics = SystemMetricsStore(store: config) { _, _, _ in constant }
        final class Posts: Sendable { let count = Mutex(0) }
        let posts = Posts()
        let observer = NotificationCenter.default.addObserver(
            forName: SystemMetricsStore.didChange, object: metrics, queue: nil
        ) { _ in posts.count.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }
        let client = UUID()
        metrics.setActive(true, client: client)
        let deadline = SuspendingClock.now + .seconds(5)
        while posts.count.withLock({ $0 }) == 0, SuspendingClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(posts.count.withLock { $0 } == 1)
        metrics.setActive(false, client: client)
        metrics.setActive(true, client: client)
        try await Task.sleep(for: .milliseconds(300))
        #expect(posts.count.withLock { $0 } == 1)
        metrics.setActive(false, client: client)
    }

}
