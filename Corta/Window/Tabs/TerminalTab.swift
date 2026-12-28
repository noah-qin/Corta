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
import CortaTerminal
import QuartzCore

/// One tab of a terminal window (D30): its split view and the panes in it,
/// the identity restore keeps, and the title the user gave it. Its window
/// controller owns it and shows one tab at a time.
@MainActor
final class TerminalTab {
    let split: SplitViewController
    /// Survives a relaunch (`WindowState.id`); never derived from a title.
    var id = UUID().uuidString
    var workspaceTabID: UUID?
    var isWorkspaceImport = false
    weak var controller: TerminalWindowController?

    /// User-owned; terminal output never overwrites it. Part of the saved
    /// arrangement, so a rename is written like a move.
    var customTitle: String? {
        didSet {
            guard customTitle != oldValue else { return }
            if let controller {
                (NSApp.delegate as? AppDelegate)?.noteLayoutChanged(for: controller)
            } else {
                (NSApp.delegate as? AppDelegate)?.noteLayoutChanged()
            }
            controller?.refreshTabStrip()
            AgentDirectory.breadcrumbsChanged()
        }
    }

    /// The most urgent agent status among the tab's panes, and the first
    /// progress report, for the strip (`AgentDirectory.refreshTabs`).
    var agentStatus: ProgramStatus?
    var agentProgress: ProgramProgress?

    init(split: SplitViewController) {
        self.split = split
        split.tab = self
    }

    var isSelected: Bool { controller?.selectedTab === self }
    var window: NSWindow? { controller?.window }
}

/// The window's content: every tab's split view, stacked, one shown. The
/// others stay in the window, hidden, so their panes keep a window — for
/// titles, notifications and first responder — and their sessions run on.
final class TabContainerViewController: NSViewController {
    override func loadView() {
        view = WindowContentView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
    }

    private static let minSidebarWidth: CGFloat = 260
    private static let maxSidebarWidthCap: CGFloat = 680
    private static let minTerminalWidth: CGFloat = 320

    private(set) var simulatorSidebar: SimulatorSidebarViewController?
    private(set) var isSimulatorSidebarVisible = false

    weak var shown: SplitViewController?
    var revealsAfterClose = false
    /// Which way the canvas moves: 1 toward a tab further along the row,
    /// the new one coming in from the right; -1 back toward the start, the
    /// way a closing tab hands over, so a close reads as an open undone.
    var direction: CGFloat = 1
    var fadeGenerations: [ObjectIdentifier: UUID] = [:]
    /// The tab that stays drawn over a new one until the new one has drawn
    /// its shell's first output.
    weak var held: SplitViewController?

    private var tabletSidebar = false
    private var otherSidebarWidths: (CGFloat, CGFloat) = (520, 600)

    func setTabletSidebar(_ tablet: Bool) {
        guard tablet != tabletSidebar else { return }
        tabletSidebar = tablet
        let widths = (portraitSidebarWidth, landscapeSidebarWidth)
        (portraitSidebarWidth, landscapeSidebarWidth) = otherSidebarWidths
        otherSidebarWidths = widths
        setSimulatorSidebarLandscape(isLandscapeSidebar, animated: isSimulatorSidebarVisible)
    }

    private var portraitSidebarWidth: CGFloat = SimulatorSidebarViewController.defaultWidth
    private var landscapeSidebarWidth: CGFloat = SimulatorSidebarViewController.defaultLandscapeWidth
    private var currentSidebarWidth: CGFloat = SimulatorSidebarViewController.defaultWidth
    private var isLandscapeSidebar = false
    private var sidebarPresentation: CGFloat = 0
    private var sidebarWidthTimer: AnimationDisplayLink?
    private var sidebarPresentationTimer: AnimationDisplayLink?
    private var onSidebarHidden: (() -> Void)?
    private var draggingSidebar = false
    var defersTerminalResize: Bool {
        draggingSidebar || sidebarWidthTimer != nil || sidebarPresentationTimer != nil
    }

    private func settleSidebar() {
        guard !defersTerminalResize, view.window != nil, !view.inLiveResize else { return }
        view.layoutSubtreeIfNeeded()
        for case let split as SplitViewController in children {
            for pane in split.panes where !pane.didTeardown {
                pane.resizeSessionToFitView(coalesce: false)
                pane.endLiveResize()
            }
        }
    }

    private var sidebarDivider: SidebarResizeDividerView?

    private var effectiveMinSidebarWidth: CGFloat {
        let available = view.bounds.width
        guard available > 0 else { return Self.minSidebarWidth }
        return min(Self.minSidebarWidth, max(180, floor(available * 0.45)))
    }

    private var maxSidebarWidth: CGFloat {
        let available = view.bounds.width
        guard available > 0 else { return Self.maxSidebarWidthCap }
        if available >= Self.minTerminalWidth + Self.minSidebarWidth {
            return min(Self.maxSidebarWidthCap, available - Self.minTerminalWidth)
        }
        return max(effectiveMinSidebarWidth, floor(available * 0.48))
    }

    var preferredSimulatorSidebarWidth: CGFloat {
        clampedSidebarWidth(currentSidebarWidth)
    }

    private func clampedSidebarWidth(_ raw: CGFloat) -> CGFloat {
        min(max(raw, effectiveMinSidebarWidth), maxSidebarWidth)
    }

    private var isSidebarRendered: Bool {
        isSimulatorSidebarVisible || sidebarPresentation > 0.001
    }

    private var sidebarWidth: CGFloat {
        guard isSidebarRendered else { return 0 }
        let active = clampedSidebarWidth(currentSidebarWidth)
        return min(max(0, active * sidebarPresentation), maxSidebarWidth)
    }

    var tabBounds: NSRect {
        NSRect(
            x: 0, y: 0,
            width: max(0, view.bounds.width - sidebarWidth),
            height: view.bounds.height)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutContent()
    }

    private func syncSidebarTargetWidths() {
        guard let sidebar = simulatorSidebar else { return }
        sidebar.syncSidebarWidths(
            portrait: clampedSidebarWidth(portraitSidebarWidth),
            landscape: clampedSidebarWidth(landscapeSidebarWidth))
    }

    private func layoutContent() {
        let bounds = tabBounds
        for case let child as SplitViewController in children {
            child.view.frame = bounds
        }
        let rendered = isSidebarRendered
        let activeWidth = clampedSidebarWidth(currentSidebarWidth)
        if let sidebar = simulatorSidebar {
            sidebar.view.isHidden = !rendered
            if rendered {
                sidebar.view.frame = NSRect(
                    x: view.bounds.width - activeWidth * sidebarPresentation,
                    y: 0,
                    width: activeWidth,
                    height: view.bounds.height)
                sidebar.view.alphaValue = min(1, max(0, sidebarPresentation * 2.2))
            } else {
                sidebar.view.alphaValue = 1
            }
        }
        if let divider = sidebarDivider {
            divider.isHidden = !(isSimulatorSidebarVisible && sidebarPresentation > 0.85)
            let topChrome = max(0, view.safeAreaInsets.top + PaneSurfaceView.margin - TerminalLayout.titlebarOverlap)
            divider.frame = NSRect(
                x: bounds.width - PaneSurfaceView.margin,
                y: PaneSurfaceView.margin,
                width: PaneSurfaceView.gap,
                height: max(0, view.bounds.height - PaneSurfaceView.margin - topChrome))
        }
        syncSidebarTargetWidths()
    }
}

extension TabContainerViewController {
    func setSimulatorSidebar(
        _ sidebar: SimulatorSidebarViewController,
        visible: Bool,
        animated: Bool = true,
        onHidden: (() -> Void)? = nil
    ) {
        if simulatorSidebar !== sidebar {
            simulatorSidebar?.view.removeFromSuperview()
            simulatorSidebar?.removeFromParent()
            simulatorSidebar = sidebar
            addChild(sidebar)
            sidebar.view.autoresizingMask = [.minXMargin, .height]
            view.addSubview(sidebar.view)
        }
        installSidebarDivider(for: sidebar)

        cancelSidebarPresentationAnimation()
        if visible {
            onSidebarHidden = nil
            isSimulatorSidebarVisible = true
            syncSidebarTargetWidths()
            if animated, view.window != nil, !view.inLiveResize,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                animateSidebarPresentation(to: 1, response: 0.38, dampingRatio: 0.78, duration: 0.52)
            } else {
                sidebarPresentation = 1
                layoutContent()
                settleSidebar()
            }
        } else {
            cancelSidebarWidthAnimation()
            isSimulatorSidebarVisible = false
            onSidebarHidden = onHidden
            if animated, view.window != nil, !view.inLiveResize,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, sidebarPresentation > 0.01 {
                animateSidebarPresentation(to: 0, response: 0.24, dampingRatio: 0.94, duration: 0.28)
            } else {
                sidebarPresentation = 0
                layoutContent()
                settleSidebar()
                let callback = onSidebarHidden
                onSidebarHidden = nil
                callback?()
            }
        }
    }

    private func installSidebarDivider(for sidebar: SimulatorSidebarViewController) {
        if sidebarDivider == nil {
            let divider = SidebarResizeDividerView()
            divider.currentWidth = { [weak self] in
                self?.preferredSimulatorSidebarWidth ?? SimulatorSidebarViewController.defaultWidth
            }
            divider.onEndDrag = { [weak self] in
                self?.draggingSidebar = false
                self?.settleSidebar()
            }
            divider.onDrag = { [weak self] proposed in
                guard let self else { return }
                self.draggingSidebar = true
                self.cancelSidebarWidthAnimation()
                let clamped = self.clampedSidebarWidth(proposed)
                self.currentSidebarWidth = clamped
                if self.isLandscapeSidebar {
                    self.landscapeSidebarWidth = clamped
                } else {
                    self.portraitSidebarWidth = clamped
                }
                self.syncSidebarTargetWidths()
                self.layoutContent()
            }
            divider.onDoubleClick = { [weak self] in
                guard let self else { return }
                let target = self.isLandscapeSidebar
                    ? (self.tabletSidebar ? 600 : SimulatorSidebarViewController.defaultLandscapeWidth)
                    : (self.tabletSidebar ? 520 : SimulatorSidebarViewController.defaultWidth)
                if self.isLandscapeSidebar {
                    self.landscapeSidebarWidth = target
                } else {
                    self.portraitSidebarWidth = target
                }
                self.syncSidebarTargetWidths()
                self.animateSidebarWidth(to: target, animated: true)
            }
            sidebarDivider = divider
            view.addSubview(divider)
        } else if let divider = sidebarDivider {
            view.addSubview(divider, positioned: .above, relativeTo: sidebar.view)
        }
    }

    func setSimulatorSidebarLandscape(_ isLandscape: Bool, animated: Bool) {
        isLandscapeSidebar = isLandscape
        let target = isLandscape ? landscapeSidebarWidth : portraitSidebarWidth
        syncSidebarTargetWidths()
        animateSidebarWidth(to: target, animated: animated && isSimulatorSidebarVisible)
    }

    private func cancelSidebarWidthAnimation() {
        sidebarWidthTimer?.invalidate()
        sidebarWidthTimer = nil
    }

    private func cancelSidebarPresentationAnimation() {
        sidebarPresentationTimer?.invalidate()
        sidebarPresentationTimer = nil
    }

    /// Evaluates a damped harmonic spring from `0` to `1` at elapsed time `t`.
    /// For `dampingRatio < 1`, produces a lively elastic overshoot.
    private static func springProgress(elapsed: TimeInterval, response: TimeInterval, dampingRatio: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        let omega = (2.0 * .pi) / max(0.05, response)
        let zeta = min(max(dampingRatio, 0.2), 1.0)
        let decay = exp(-zeta * omega * elapsed)
        if zeta < 0.999 {
            let root = sqrt(1.0 - zeta * zeta)
            let omegaD = omega * root
            return 1.0 - decay * (cos(omegaD * elapsed) + (zeta / root) * sin(omegaD * elapsed))
        } else {
            return 1.0 - decay * (1.0 + omega * elapsed)
        }
    }

    private func animateSidebarPresentation(
        to target: CGFloat,
        response: TimeInterval,
        dampingRatio: Double,
        duration: TimeInterval
    ) {
        let start = sidebarPresentation
        let startTime = CACurrentMediaTime()
        sidebarPresentationTimer = AnimationDisplayLink(view: view, duration: duration) { [weak self] _ in
            guard let self else { return }
            let elapsed = CACurrentMediaTime() - startTime
            if elapsed >= duration || self.view.window == nil || self.view.inLiveResize {
                self.sidebarPresentation = target
                self.cancelSidebarPresentationAnimation()
                self.layoutContent()
                self.settleSidebar()
                if target == 0 {
                    let callback = self.onSidebarHidden
                    self.onSidebarHidden = nil
                    callback?()
                }
                return
            }
            let progress = Self.springProgress(
                elapsed: elapsed,
                response: response,
                dampingRatio: dampingRatio)
            let next = start + (target - start) * CGFloat(progress)
            let pixels = self.currentSidebarWidth * (self.view.window?.backingScaleFactor ?? 1)
            guard (next * pixels).rounded() != (self.sidebarPresentation * pixels).rounded() else { return }
            self.sidebarPresentation = next
            self.layoutContent()
        }
        // Defer terminal resizes from the very first visual layout.
        layoutContent()
    }

    private func animateSidebarWidth(to target: CGFloat, animated: Bool) {
        cancelSidebarWidthAnimation()
        let end = clampedSidebarWidth(target)
        guard animated, view.window != nil, !view.inLiveResize,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              abs(end - currentSidebarWidth) > 0.5 else {
            currentSidebarWidth = end
            layoutContent()
            settleSidebar()
            return
        }
        let start = currentSidebarWidth
        let duration: TimeInterval = 0.48
        let startTime = CACurrentMediaTime()
        sidebarWidthTimer = AnimationDisplayLink(view: view, duration: duration) { [weak self] _ in
            guard let self else { return }
            let elapsed = CACurrentMediaTime() - startTime
            if elapsed >= duration || self.view.window == nil || self.view.inLiveResize {
                self.currentSidebarWidth = end
                self.cancelSidebarWidthAnimation()
                self.layoutContent()
                self.settleSidebar()
                return
            }
            let progress = Self.springProgress(
                elapsed: elapsed,
                response: 0.42,
                dampingRatio: 0.84)
            let next = self.clampedSidebarWidth(start + (end - start) * CGFloat(progress))
            let scale = self.view.window?.backingScaleFactor ?? 1
            guard (next * scale).rounded() != (self.currentSidebarWidth * scale).rounded() else { return }
            self.currentSidebarWidth = next
            self.layoutContent()
        }
    }
}
