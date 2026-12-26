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
import Testing

@testable import Corta

@MainActor
@Suite("Quick Jump and passive Git worktree discovery")
struct QuickJumpTests {
    private struct Fixture {
        let root: URL
        let repo: URL
        let tree: URL
        let admin: URL
    }

    private func fixture() throws -> Fixture {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let repo = root.appendingPathComponent("api", isDirectory: true)
        let tree = root.appendingPathComponent("fix api", isDirectory: true)
        let admin = repo.appendingPathComponent(".git/worktrees/fix", isDirectory: true)
        try manager.createDirectory(at: admin, withIntermediateDirectories: true)
        try manager.createDirectory(at: tree.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent(".git/HEAD"),
                                            atomically: true, encoding: .utf8)
        try "ref: refs/heads/fix/login\n".write(to: admin.appendingPathComponent("HEAD"),
                                                atomically: true, encoding: .utf8)
        try "\(tree.path)/.git\n".write(to: admin.appendingPathComponent("gitdir"),
                                         atomically: true, encoding: .utf8)
        try "gitdir: \(admin.path)\n".write(to: tree.appendingPathComponent(".git"),
                                             atomically: true, encoding: .utf8)
        return Fixture(root: root, repo: repo, tree: tree, admin: admin)
    }

    @Test func resolveFromBothSidesAndDeduplicateNestedDirectories() throws {
        let sample = try fixture()
        let root = sample.root
        let repo = sample.repo
        let tree = sample.tree
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = tree.appendingPathComponent("src").path
        for paths in [[nested, repo.path, nested], [repo.path, nested]] {
            let index = GitWorktreeIndex(directories: paths)
            #expect(index.checkouts.count == 2)
            #expect(index.current[nested]?.branch == "fix/login")
            #expect(index.current[nested]?.root == tree.path)
            #expect(index.current[repo.path]?.branch == "main")
        }
    }

    @Test func brokenBacklinksSymlinksAndOversizedMetadataAreIgnored() throws {
        let sample = try fixture()
        let root = sample.root
        let repo = sample.repo
        let tree = sample.tree
        let admin = sample.admin
        defer { try? FileManager.default.removeItem(at: root) }
        let head = admin.appendingPathComponent("HEAD")
        try String(repeating: "a", count: 4097).write(to: head, atomically: true, encoding: .utf8)
        #expect(GitWorktreeIndex(directories: [repo.path]).checkouts.count == 1)
        try FileManager.default.removeItem(at: head)
        try FileManager.default.createSymbolicLink(
            at: head, withDestinationURL: repo.appendingPathComponent(".git/HEAD"))
        #expect(GitWorktreeIndex(directories: [tree.path]).checkouts.count == 1)
        try FileManager.default.removeItem(at: head)
        try String(repeating: "b", count: 40).write(to: head, atomically: true, encoding: .utf8)
        #expect(GitWorktreeIndex(directories: [tree.path]).current[tree.path]?.branch == "bbbbbbbbbbbb")
        try "/missing/.git".write(to: admin.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
        #expect(GitWorktreeIndex(directories: [tree.path]).checkouts.isEmpty)
        #expect(GitWorktreeIndex(directories: [repo.path]).checkouts.count == 1)
    }

    @Test func worktreeFilterKeepsTheSelectedIdentityAndNoDuplicateFolder() throws {
        let sample = try fixture()
        let root = sample.root
        let repo = sample.repo
        defer { try? FileManager.default.removeItem(at: root) }
        let history = QuickJump.Item(title: "api", detail: repo.path, symbol: "folder", action: .directory(repo.path))
        let other = QuickJump.Item(title: "api", detail: "staging", symbol: "terminal",
                                   action: .focus(pane: UUID(), session: UUID()))
        let model = QuickJump(entries: [other, history])
        model.move(1)
        let index = GitWorktreeIndex(directories: [repo.path])
        model.apply(index)
        #expect(model.rows.count == 3)
        #expect(model.selection == history.id)
        model.onlyWorktrees = true
        #expect(model.rows.count == 2)
        model.query = "login FIX"
        #expect(model.rows.map(\.branch) == ["fix/login"])
        model.query = "staging"
        #expect(model.selection == nil)
        model.onlyWorktrees = false
        #expect(model.selection == other.id)
        model.move(3)
        #expect(model.selection == other.id)
    }
}
