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

import Foundation
import SwiftUI
import Testing

@testable import Corta

@MainActor
struct SFTPConflictSheetTests {
    @Test("A late sheet dismissal cannot skip the next conflict at the same path")
    func lateDismissal() {
        func prompt() -> SFTPBrowserModel.ConflictPrompt {
            .init(id: UUID(), transferID: UUID(), path: "/fixture/item",
                  sourceDescription: "new", destinationDescription: "old", canResume: false, partialOnly: false)
        }
        let model = SFTPBrowserModel(host: nil, startDirectory: nil)
        let view = SFTPBrowserView(model: model)
        let first = prompt()
        let next = prompt()
        model.transferQueue.conflictPrompts = [first, next]
        let sheet = view.conflictBinding
        #expect(sheet.wrappedValue == first)

        // The button answers first. SwiftUI may write nil back after the queue advances.
        model.resolveConflict(first.id, choice: .skip)
        sheet.wrappedValue = nil
        #expect(model.conflictPrompts == [next])

        view.conflictBinding.wrappedValue = nil
        #expect(model.conflictPrompts.isEmpty)
    }

    @Test func delayedDismissalLeavesTheReplacementTextPromptOpen() {
        func prompt() -> SFTPBrowserModel.TextPrompt {
            .init(action: .newDirectory, directory: "/fixture", connection: 1,
                  title: "New folder", message: "Name", initialText: "")
        }
        let model = SFTPBrowserModel(host: nil, startDirectory: nil)
        let view = SFTPBrowserView(model: model)
        model.textPrompt = prompt()
        let old = view.textPromptBinding
        let next = prompt()
        model.textPrompt = next
        old.wrappedValue = nil
        #expect(model.textPrompt?.id == next.id)
        view.textPromptBinding.wrappedValue = nil
        #expect(model.textPrompt == nil)
    }
}
