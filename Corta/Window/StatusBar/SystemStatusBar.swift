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

final class SystemStatusBar: NSView {
    static let height: CGFloat = 20
    private let client = UUID()
    private let button = NSButton(title: "", target: nil, action: nil)
    private var popover: NSPopover?
    var onVisibilityChange: (() -> Void)?
    private static let observedNotifications = [
        ConfigurationStore.didChange,
        NSWindow.didChangeOcclusionStateNotification, AppearanceController.didChange,
        // Each step of a theme or appearance blend, so the bar's ground
        // fades with the window's rather than snapping at the end.
        AppearanceController.paletteDidStep,
    ]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        button.isBordered = false
        button.alignment = .left
        button.lineBreakMode = .byClipping
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.target = self
        button.action = #selector(showDetails)
        button.identifier = NSUserInterfaceItemIdentifier("system-status-bar")
        button.setAccessibilityLabel(L10n.text("status.label"))
        button.toolTip = L10n.text("status.help")
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        // Allow for the window corners at either end. The borderless
        // button draws its 11 pt title slightly below its midpoint.
        let inset = PaneSurfaceView.margin + TerminalLayout.insets.left
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        // Resolve the singleton before observing its first-load notification;
        // a non-default config posts during init and must not re-enter shared.
        refresh()
        for name in Self.observedNotifications {
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(metricsChanged), name: SystemMetricsStore.didChange, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    isolated deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); refresh() }
    /// Resizing changes which whole metrics fit, without requesting a sample.
    private var laidOutWidth: CGFloat = 0
    override func layout() {
        super.layout()
        guard button.bounds.width != laidOutWidth else { return }
        laidOutWidth = button.bounds.width
        updateLine()
    }

    /// The visible line alone, from the last sample: what a width change
    /// needs, without the side effects of a full `refresh`.
    private func updateLine() {
        let enabled = ConfigurationStore.shared.configuration.statusItems
        let items = SystemMetrics.Item.allCases.filter { enabled.contains($0) }
        button.attributedTitle = SystemStatusFormat.compactLine(
            items, metrics: SystemMetricsStore.shared.snapshot, width: button.bounds.width)
    }

    @objc private func changed(_ notification: Notification) {
        if notification.name == NSWindow.didChangeOcclusionStateNotification,
            let source = notification.object as? NSWindow, source !== window { return }
        refresh()
    }

    private var isOnScreen: Bool {
        !isHiddenOrHasHiddenAncestor && window?.occlusionState.contains(.visible) == true
    }

    override func viewDidHide() {
        super.viewDidHide()
        visibilityChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        visibilityChanged()
    }

    private func visibilityChanged() {
        SystemMetricsStore.shared.setActive(isOnScreen, client: client)
        metricsChanged()
    }

    @objc private func metricsChanged() {
        guard isOnScreen else { return }
        let config = ConfigurationStore.shared.configuration
        let metrics = SystemMetricsStore.shared.snapshot
        let items = SystemMetrics.Item.allCases.filter { config.statusItems.contains($0) }
        let full = [L10n.text("status.local")] + items.map { SystemStatusFormat.text($0, metrics: metrics) }
        updateLine()
        let accessible = full.joined(separator: " · ")
        button.setAccessibilityValue(accessible)
        button.toolTip = accessible + "\n" + L10n.text("status.help")
        if popover?.isShown == true,
            let controller = popover?.contentViewController as? NSHostingController<SystemStatusDetails>,
            controller.rootView.metrics != metrics
        {
            controller.rootView = SystemStatusDetails(metrics: metrics, info: controller.rootView.info)
        }
    }

    func stop() {
        popover?.close()
        SystemMetricsStore.shared.setActive(false, client: client)
        // By name: the view outlives `stop`, and it can carry registrations
        // AppKit made, which a bare `removeObserver(self)` would take with
        // it. Only `deinit`, where nothing is left to notify, removes all.
        for name in Self.observedNotifications + [SystemMetricsStore.didChange] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
    }

    private func refresh() {
        let config = ConfigurationStore.shared.configuration
        let wasHidden = isHidden
        isHidden = !config.statusBar
        // The window's own ground, the colour the pane cards sit on, with
        // no rule of its own: the bar is the window's bottom margin, not a
        // panel. Light or dark follows the canvas, as the tab strip does.
        let name: NSAppearance.Name
        if SystemAccessibility.increaseContrast {
            name = PaneSurfaceView.isLightCanvas ? .accessibilityHighContrastAqua : .accessibilityHighContrastDarkAqua
        } else {
            name = PaneSurfaceView.isLightCanvas ? .aqua : .darkAqua
        }
        if appearance?.name != name { appearance = NSAppearance(named: name) }
        layer?.backgroundColor = PaneSurfaceView.gutterColor.cgColor
        visibilityChanged()
        if wasHidden != isHidden { onVisibilityChange?() }
    }

    @objc private func showDetails() {
        if popover?.isShown == true { popover?.close(); return }
        let popover = NSPopover()
        popover.behavior = .transient
        // The host's name, system and chip, read once per opening rather
        // than on every metrics update while it is open.
        popover.contentViewController = NSHostingController(
            rootView: SystemStatusDetails(metrics: SystemMetricsStore.shared.snapshot, info: LocalHostInfo.read()))
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }
}

struct SystemStatusDetails: View {
    let metrics: SystemMetrics
    var showMetrics = true
    /// Read by whoever opens the details: a view rebuilt per update read it
    /// again each time.
    let info: LocalHostInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("status.details")).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                row("status.host", info.name)
                row("status.system", info.system)
                row("status.chip", info.chip)
                row("status.cores", String(info.cores))
                row("status.item.memory", SystemStatusFormat.bytes(Int64(metrics.memoryTotal)))
            }
            if showMetrics {
            Divider()
            let items = ConfigurationStore.shared.configuration.statusItems
            ForEach(SystemMetrics.Item.allCases.filter { items.contains($0) }, id: \.self) { item in
                Text(SystemStatusFormat.text(item, metrics: metrics)).font(.system(size: 11, design: .monospaced))
            }
            Text(L10n.text("status.memory.help")).font(.caption).foregroundStyle(.secondary)
            Text(L10n.text("status.network.help")).font(.caption).foregroundStyle(.secondary)
            Text(L10n.text("status.thermal.help")).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(16).frame(width: 400, alignment: .leading)
    }
    private func row(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(L10n.text(key)).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).accessibilityIdentifier(key)
        }
    }
}

nonisolated struct LocalHostInfo {
    var name: String
    var system: String
    var chip: String
    var cores: Int
    static func read() -> Self {
        var size = 0
        var chip = "Apple silicon"
        if sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 && size < 256 {
            var bytes = [CChar](repeating: 0, count: size)
            if sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 {
                chip = String(decoding: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        let process = ProcessInfo.processInfo
        let version = process.operatingSystemVersion
        return Self(
            name: process.hostName,
            system: "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            chip: chip, cores: process.processorCount)
    }
}
