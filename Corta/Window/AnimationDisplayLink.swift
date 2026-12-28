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
import QuartzCore

/// The display retains the proxy but never the animation owner. Invalidate
/// explicitly on completion. An offscreen transition still has a deadline.
@MainActor
final class AnimationDisplayLink {
    private final class Target: NSObject {
        weak var owner: AnimationDisplayLink?
        @objc func step(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.tick(min(1.0 / 20.0, max(0, link.targetTimestamp - link.timestamp)))
        }
    }

    private var link: CADisplayLink?
    private let tick: (TimeInterval) -> Void
    private var deadline: Task<Void, Never>?

    init(view: NSView, duration: TimeInterval? = nil, tick: @escaping (TimeInterval) -> Void) {
        self.tick = tick
        let proxy = Target()
        proxy.owner = self
        let link = view.displayLink(target: proxy, selector: #selector(Target.step(_:)))
        self.link = link
        link.add(to: .main, forMode: .common)
        if let duration {
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(duration + 0.05)) } catch { return }
                self?.tick(0)
            }
        }
    }

    func invalidate() {
        deadline?.cancel()
        deadline = nil
        link?.invalidate()
        link = nil
    }

    isolated deinit { invalidate() }
}
