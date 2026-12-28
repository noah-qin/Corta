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
import CortaIPC
import IOSurface
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

// MARK: - Isolated Touch Cursor Overlay

/// Separate view owning high-frequency hover/drag `@State` so 120 Hz pointer
/// movement never re-evaluates `SimulatorSidebarView` or `SimulatorLiveDisplayView`.
struct SimulatorTouchOverlayView: View {
    private static let transparentCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        return NSCursor(image: image, hotSpot: .zero)
    }()

    let screenSize: CGSize
    var bezelPadding: CGFloat = 0
    let onTouch: ((CGPoint, SimulatorHIDBridge.TouchPhase) -> Void)?

    @Environment(\.simulatorMagnifying) private var magnifying
    @GestureState private var dragActive = false
    @State private var ignoreDrag = false
    @State private var hoverPoint: CGPoint?
    @State private var pressPoint: CGPoint?
    @State private var isDragging = false
    @State private var isPointerInside = false

    var body: some View {
        let totalSize = CGSize(
            width: screenSize.width + bezelPadding * 2,
            height: screenSize.height + bezelPadding * 2)

        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        let screenPoint = toScreenPoint(location)
                        let insideScreen = isInsideScreen(screenPoint)
                        isPointerInside = insideScreen
                        if isDragging {
                            hoverPoint = clamped(screenPoint)
                            Self.transparentCursor.set()
                        } else if insideScreen {
                            hoverPoint = screenPoint
                            Self.transparentCursor.set()
                        } else {
                            hoverPoint = nil
                            NSCursor.arrow.set()
                        }
                    case .ended:
                        isPointerInside = false
                        if !isDragging {
                            hoverPoint = nil
                            NSCursor.arrow.set()
                        }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .updating($dragActive) { _, active, _ in active = true }
                        .onChanged { value in
                            guard !magnifying, !ignoreDrag else { ignoreDrag = true; return }
                            guard isDragging || !NSEvent.modifierFlags.contains(.command) else {
                                ignoreDrag = true
                                return
                            }
                            let local = clamped(toScreenPoint(value.location))
                            hoverPoint = local
                            pressPoint = local
                            Self.transparentCursor.set()
                            let phase: SimulatorHIDBridge.TouchPhase = isDragging ? .moved : .began
                            isDragging = true
                            onTouch?(normalized(local), phase)
                        }
                        .onEnded { value in
                            ignoreDrag = false
                            guard isDragging else { return }
                            let local = clamped(toScreenPoint(value.location))
                            isDragging = false
                            pressPoint = nil
                            if isPointerInside {
                                hoverPoint = local
                            } else {
                                hoverPoint = nil
                                NSCursor.arrow.set()
                            }
                            onTouch?(normalized(local), .ended)
                        }
                )

            if let cursor = pressPoint ?? hoverPoint {
                let isPressed = pressPoint != nil
                let diameter: CGFloat = isPressed ? 11.5 : 14
                Circle()
                    .fill(Color.white.opacity(isPressed ? 0.52 : 0.28))
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.68), lineWidth: 0.75)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(0.28), lineWidth: 0.5)
                            .padding(-0.5)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                    .frame(width: diameter, height: diameter)
                    .position(x: cursor.x + bezelPadding, y: cursor.y + bezelPadding)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: totalSize.width, height: totalSize.height)
        .onChange(of: magnifying) { _, live in
            guard live, dragActive || isDragging else { return }
            ignoreDrag = true
            releaseTouch()
        }
        .onChange(of: dragActive) { _, active in
            // A cancelled drag doesn't call onEnded.
            if !active { ignoreDrag = false; releaseTouch() }
        }
        .onDisappear { ignoreDrag = false; releaseTouch() }
    }

    private func releaseTouch() {
        guard isDragging, let point = pressPoint else { return }
        isDragging = false
        pressPoint = nil
        onTouch?(normalized(point), .ended)
    }

    private func toScreenPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: location.x - bezelPadding, y: location.y - bezelPadding)
    }

    private func isInsideScreen(_ point: CGPoint) -> Bool {
        point.x >= 0 && point.x <= screenSize.width && point.y >= 0 && point.y <= screenSize.height
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), screenSize.width),
            y: min(max(point.y, 0), screenSize.height))
    }

    func normalized(_ local: CGPoint) -> CGPoint {
        CGPoint(
            x: local.x / max(1, screenSize.width),
            y: local.y / max(1, screenSize.height))
    }
}
