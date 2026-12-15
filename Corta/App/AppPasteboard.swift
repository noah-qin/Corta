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

/// Keep unit tests and staged UI fixtures off both system pasteboards.
/// The UI runner creates the named board and releases it at teardown.
@MainActor enum AppPasteboard {
    static var clipboard: NSPasteboard { fixture ?? .general }
    static var drag: NSPasteboard { fixtureDrag ?? NSPasteboard(name: .drag) }
    private static let fixtureDrag: NSPasteboard? = fixture == nil ? nil : .withUniqueName()

    static func releaseFixtures() {
        fixtureDrag?.releaseGlobally()
        fixture?.releaseGlobally()
    }

    private static let fixture: NSPasteboard? = {
        #if DEBUG || BENCHMARK || CORTA_HEADLESS_TESTS
        let process = ProcessInfo.processInfo
        if process.environment["XCTestConfigurationFilePath"] != nil {
            return .withUniqueName()
        }
        let arguments = process.arguments
        if DiagnosticsEnvironment.stageDirectory(in: process.environment) != nil,
            let index = arguments.firstIndex(of: "-CortaFixturePasteboard"),
            let name = arguments.dropFirst(index + 1).first,
            let id = UUID(uuidString: name) {
            return NSPasteboard(name: .init("dev.noahqin.Corta.tests." + id.uuidString))
        }
        #endif
        return nil
    }()
}
