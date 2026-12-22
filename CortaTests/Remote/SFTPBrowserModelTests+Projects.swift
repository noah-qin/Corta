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

import CortaSFTP
import Foundation
import Testing

@testable import Corta

extension SFTPBrowserModelTests {
    private func link(_ path: String, host: String = "build-box") -> RemoteProject {
        RemoteProject(workspaceID: UUID(), target: SSHTarget(host: host), directory: path, usesAlias: true)
    }

    private func projectModel(_ fake: FakeSFTPClient) -> SFTPBrowserModel {
        let model = SFTPBrowserModel(host: "build-box", startDirectory: "/previous-report") { host in
            fake.connectedHosts.append(host)
            return fake
        }
        model.projectAliases = { ["build-box"] }
        return model
    }

    @Test func explicitProjectBypassesReportedFolderOnlyOnConnect() async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        defer { model.disconnect() }
        let folder = "/srv/My app $1"
        fake.listings[folder] = [makeEntry("source")]
        #expect(!model.selectProject(link("/other", host: "unrelated")))
        #expect(!model.selectProject(link("/broken/../escape")))
        #expect(model.startDirectory == "/previous-report")
        #expect(model.selectProject(link(folder)))
        #expect(model.startDirectory == nil)
        #expect(fake.connectedHosts.isEmpty && fake.listingCalls.isEmpty)
        model.connect()
        model.connect()
        await waitUntil("opened chosen folder") { model.connectionState == .connected }
        #expect(model.currentPath == folder && model.pathField == folder)
        #expect(model.entries.map(\.name) == ["source"])
        #expect(fake.listingCalls == [folder])
        #expect(fake.connectedHosts == ["build-box"])
        #expect(fake.transferCalls.isEmpty)
    }

    @Test(arguments: [true, false])
    func lateRowsOrPathErrorCannotReplaceNewerChoice(previousMissing: Bool) async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        defer { model.disconnect() }
        fake.listings["/old"] = [makeEntry("old.txt")]
        if previousMissing { fake.listingErrors["/old"] = .server(SFTPStatus(code: .noSuchFile)) }
        fake.listings["/new"] = [makeEntry("new.txt")]
        let gate = Guarded<CheckedContinuation<Void, Never>?>(wrappedValue: nil)
        fake.beforeListing = { path in
            if path == "/old" { await withCheckedContinuation { gate.wrappedValue = $0 } }
        }
        #expect(model.selectProject(link("/old")))
        model.connect()
        await waitUntil("first listing in flight") { gate.wrappedValue != nil }
        #expect(model.selectProject(link("/new")))
        model.connect()
        gate.wrappedValue?.resume()
        await waitUntil("latest folder wins") { model.connectionState == .connected || model.isFailed }
        #expect(fake.connectedHosts.count == 1)
        #expect(fake.listingCalls == ["/old", "/new"])
        #expect(model.pathField == "/new" && model.currentPath == "/new")
        #expect(model.entries.map(\.name) == ["new.txt"])
        #expect(model.listingError == nil && model.connectFailure == nil)
    }

    @Test(arguments: [true, false])
    func unavailableProjectNeverFallsBackToHome(denied: Bool) async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        defer { model.disconnect() }
        let folder = "/srv/old project"
        fake.listingErrors[folder] = .server(SFTPStatus(
            code: denied ? .permissionDenied : .noSuchFile, message: Array("cannot list".utf8)))
        #expect(model.selectProject(link(folder)))
        model.connect()
        await waitUntil("failed project lookup") { model.isFailed || model.connectionState == .connected }
        #expect(model.isFailed && fake.closed)
        #expect(model.connectFailure?.title == L10n.format("project.pathFailure", "build-box"))
        #expect(model.connectFailure?.body.contains(folder) == true)
        #expect(fake.listingCalls == [folder])
        #expect(model.entries.isEmpty)
        fake.listingErrors[folder] = nil
        model.retry()
        await waitUntil("same path after permissions change") { model.connectionState == .connected }
        #expect(fake.listingCalls == [folder, folder])
        #expect(model.currentPath == folder)
    }

    @Test func authenticationAndTransportFailuresRemainDistinctFromPathErrors() async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        defer { model.disconnect() }
        let folder = "/srv/app"
        fake.connectError = .transport(.authenticationFailed(diagnostics: "Permission denied"))
        #expect(model.selectProject(link(folder)))
        model.connect()
        await waitUntil("auth failure") { model.isFailed }
        #expect(model.connectFailure?.symbol == "lock.slash")
        #expect(fake.listingCalls.isEmpty)
        fake.connectError = nil
        fake.listingErrors[folder] = .transport(.closed)
        model.retry()
        await waitUntil("network failure during listing") { model.isFailed }
        #expect(model.connectFailure?.symbol != "folder.badge.questionmark")
        #expect(model.connectFailure?.symbol != "lock.slash")
        #expect(fake.listingCalls == [folder])
        fake.listingErrors[folder] = nil
        model.retry()
        await waitUntil("retry opened folder") { model.connectionState == .connected }
        #expect(model.currentPath == folder && model.host == "build-box")
        #expect(fake.connectedHosts.count == 3 && fake.transferCalls.isEmpty)
    }

    @Test func retryRefusesATypedAliasThatLeftTheConfig() async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        defer { model.disconnect() }
        let project = RemoteProject(
            workspaceID: UUID(), target: SSHTarget(host: "build-box"),
            directory: "/srv/app", usesAlias: false)
        fake.connectError = .transport(.closed)
        #expect(model.selectProject(project))
        model.connect()
        await waitUntil("initial connection failed") { model.isFailed }
        fake.connectError = nil
        model.projectAliases = { ["renamed-box"] }
        model.retry()
        await waitUntil("retry noticed the missing alias") { model.isFailed }
        #expect(fake.listingCalls.isEmpty)
        #expect(model.connectFailure?.body == L10n.text("project.aliasUnavailable"))
    }

    @Test func retryValidatesAnAliasAgainAndEditReturnsTheExactProject() async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        defer { model.disconnect() }
        let project = link("/srv/My Project")
        fake.connectError = .transport(.closed)
        #expect(model.selectProject(project))
        model.connect()
        await waitUntil("initial connection failed") { model.isFailed }
        fake.connectError = nil
        model.projectAliases = { ["renamed-box"] }
        model.retry()
        await waitUntil("retry rechecked the alias") { model.isFailed || model.connectionState == .connected }
        #expect(model.isFailed && fake.capabilities == nil && fake.listingCalls.isEmpty)
        #expect(model.connectFailure?.body == L10n.text("project.aliasUnavailable"))
        var selected: RemoteProject?
        model.onEditProject = { selected = $0 }
        model.editConnection()
        #expect(selected == project && model.isFailed)
        #expect(fake.listingCalls.isEmpty)
        model.projectAliases = { ["build-box"] }
        model.retry()
        await waitUntil("retry when the alias returns") { model.connectionState == .connected }
        #expect(fake.listingCalls == [project.directory])
    }

    @Test func cancellingAnAliasCheckCannotStartAnAbandonedClient() async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        var release: CheckedContinuation<[String], Never>?
        model.projectAliases = { await withCheckedContinuation { release = $0 } }
        #expect(model.selectProject(link("/srv/private")))
        model.connect()
        await waitUntil("checking alias") { release != nil }
        model.cancelConnect()
        release?.resume(returning: ["build-box"])
        await Task.yield()
        #expect(fake.closed && fake.capabilities == nil && fake.listingCalls.isEmpty)
        #expect(model.projectSelection == nil && model.projectDirectory == nil)
        #expect(model.connectionState == .needsHost)
    }

    @Test func cancellationAndChangingHostsForgetTheProjectDirectory() async {
        let fake = FakeSFTPClient()
        let model = projectModel(fake)
        defer { model.disconnect() }
        fake.connectHangs = true
        #expect(model.selectProject(link("/srv/private")))
        model.connect()
        await waitUntil("client started") { !fake.connectedHosts.isEmpty }
        model.passwordRefused(host: "build-box")
        #expect(model.connectionState == .needsHost && model.host == nil)
        #expect(fake.closed && fake.listingCalls.isEmpty)
        #expect(model.projectDirectory == nil && model.startDirectory == nil)
        fake.connectHangs = false
        model.hostField = "other-box"
        model.connect()
        await waitUntil("unrelated host uses its own home") { model.connectionState == .connected }
        #expect(model.host == "other-box")
        #expect(fake.listingCalls == ["/home/tester"])
        #expect(model.currentPath == "/home/tester")
        #expect(fake.transferCalls.isEmpty)
    }

    @Test func earlierLiveNavigationIsCancelledAndDeniedFolderDoesNotMasqueradeAsOpen() async {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("existing.txt")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        fake.hangingListings = ["/pending"]
        #expect(model.selectProject(link("/pending")))
        await waitUntil("first project pending") { fake.listingCalls.contains("/pending") }
        fake.listingErrors["/other"] = .server(SFTPStatus(code: .permissionDenied))
        #expect(model.selectProject(link("/other")))
        model.connect()
        await waitUntil("path error stays visible") { model.listingError != nil && !model.isLoading }
        #expect(model.currentPath == "/srv/app" && model.pathField == "/srv/app")
        #expect(model.entries.map(\.name) == ["existing.txt"])
        #expect(model.listingError?.contains("/other") == true)
        #expect(model.listingError?.contains("/srv/app") == true)
        #expect(model.connectionState == .connected && fake.connectedHosts.count == 1)
        await waitUntil("old request cancelled") { fake.cancelledListings == ["/pending"] }
        #expect(model.selectProject(link("/moved project")))
        await waitUntil("changed path opens in existing session") { model.currentPath == "/moved project" }
        #expect(model.listingError == nil && fake.connectedHosts == ["build-box"])
    }

    @Test func switchingProjectsDuringAliasCheckDoesNotRestoreOldSelection() async {
        let fake = FakeSFTPClient()
        let first = link("/srv/first")
        let second = RemoteProject(
            workspaceID: UUID(), target: SSHTarget(host: "build-box"), directory: "/srv/second", usesAlias: true)
        let model = SFTPBrowserModel(host: "build-box", startDirectory: nil, makeClient: { _ in fake })
        model.projectAliases = {
            await Task.yield()
            return []
        }
        defer { model.disconnect() }
        _ = model.selectProject(first)
        model.connect()
        _ = model.selectProject(second)
        await waitUntil("alias failure stopped connection") { model.connectFailure != nil }
        #expect(model.projectSelection == second)
        #expect(model.projectDirectory == "/srv/second")
    }
}
