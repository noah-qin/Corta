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

/// Chosen once before the first shell spawns. A tab, split or replacement
/// shell inherits the same boundary. No terminal output can toggle it.
@MainActor
protocol PanePrivacy: AnyObject {
    var isPrivate: Bool { get }
}

extension PanePrivacy {
    var isPrivate: Bool { false }
}

extension AppDelegate {
    @objc func newPrivateWindow(_ sender: Any?) {
        open(setup: SplitViewController.Setup(isPrivate: true))
    }
}
