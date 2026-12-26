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

import CortaIPC
import Darwin
import Foundation
import Synchronization
import Testing

@testable import Corta

@Suite("CortaSocketServer")
struct CortaSocketServerTests {
    @Test("start creates 0700 directory and 0600 socket, stop removes both and allows restart")
    func lifecycleAndPermissions() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ci-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let server = CortaSocketServer(baseDirectory: baseDir.path) { _ in
            .success(message: "ok")
        }
        #expect(server.start())
        let socketPath = try #require(server.activeSocketPath)
        let directoryPath = (socketPath as NSString).deletingLastPathComponent

        var dirInfo = stat()
        #expect(lstat(directoryPath, &dirInfo) == 0)
        #expect((dirInfo.st_mode & 0o777) == 0o700)

        var socketInfo = stat()
        #expect(lstat(socketPath, &socketInfo) == 0)
        #expect((socketInfo.st_mode & 0o777) == 0o600)

        server.stop()
        #expect(!server.isRunning)
        #expect(!FileManager.default.fileExists(atPath: socketPath))
        #expect(!FileManager.default.fileExists(atPath: directoryPath))

        // Hot restart works after stop().
        #expect(server.start())
        #expect(server.isRunning)
        server.stop()
    }

    @Test("accepts valid token and rejects wrong token")
    func authenticationEnforcement() async throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ca-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let server = CortaSocketServer(baseDirectory: baseDir.path) { request in
            .success(message: "handled:\(request.action)", data: CortaIPCData(deviceName: request.paneId))
        }
        #expect(server.start())
        defer { server.stop() }

        let socketPath = try #require(server.activeSocketPath)
        let token = try #require(server.childEnvironment(paneID: "pane-42").variables[CortaIPCProtocol.tokenVariable])

        let okResponse = try await send(token: token, pane: "pane-42", to: socketPath)
        #expect(okResponse.ok)
        #expect(okResponse.message == "handled:sim.list")
        #expect(okResponse.data?.deviceName == "pane-42")

        let other = server.childEnvironment(paneID: "pane-43").variables[CortaIPCProtocol.tokenVariable]
        #expect(other != token)
        server.revoke(paneID: "pane-42")
        for pane in ["pane-43", "pane-42"] {
            let result = try await send(token: token, pane: pane, to: socketPath)
            #expect(result.error?.code == "UNAUTHORIZED")
        }
        let badResponse = try await send(token: "wrong-token", pane: nil, to: socketPath)
        #expect(!badResponse.ok)
        #expect(badResponse.error?.code == "UNAUTHORIZED")
    }

    @Test("Changing a grant cancels in-flight work and keeps the pane credential for device discovery")
    func cancelOnGrantChange() async throws {
        let started = AsyncStream<Void>.makeStream()
        let pending = AsyncStream<Void>.makeStream()
        let sawCancellation = Mutex(false)
        let server = CortaSocketServer { request in
            if request.paneId == "active", !sawCancellation.withLock({ $0 }) {
                started.continuation.yield(())
                var work = pending.stream.makeAsyncIterator()
                _ = await work.next()
                sawCancellation.withLock { $0 = Task.isCancelled }
                return .success(message: "stale operation")
            }
            return .success(message: "discovery")
        }
        #expect(server.start())
        defer { server.stop() }
        let path = try #require(server.activeSocketPath)
        let variables = server.childEnvironment(paneID: "active").variables
        let token = try #require(variables[CortaIPCProtocol.tokenVariable])
        let peer = server.childEnvironment(paneID: "peer").variables
        let peerToken = try #require(peer[CortaIPCProtocol.tokenVariable])
        #expect(server.childEnvironment(paneID: "").variables.isEmpty)
        // Revoking before the handler starts would allow a subsequent
        // discovery request with the retained token. Keep this request
        // in flight until revocation, bounded by the socket client's timeout.
        let revoker = Task.detached(priority: .userInitiated) {
            for await _ in started.stream {
                server.revoke(paneID: "active", keepingToken: true)
                return
            }
        }
        defer {
            started.continuation.finish()
            pending.continuation.finish()
            revoker.cancel()
        }
        let cancelled = try await send(token: token, pane: "active", to: path)
        try #require(sawCancellation.withLock { $0 })
        #expect(cancelled.error?.code == "CANCELLED")
        #expect(server.childEnvironment(paneID: "active").variables == variables)
        for (credential, pane) in [(token, "active"), (peerToken, "peer")] {
            let discovery = try await send(token: credential, pane: pane, to: path)
            #expect(discovery.ok && discovery.message == "discovery")
        }
    }

    // The server handles requests on the cooperative pool. Run the blocking
    // client off that pool so it cannot starve its own response on small runners.
    private func send(token: String, pane: String?, to path: String) async throws -> CortaIPCResponse {
        let request = CortaIPCRequest(token: token, paneId: pane, action: CortaIPCAction.simList.rawValue)
        let timeout = 5 * Double(testTimeoutScale)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: CortaIPCSocket.send(request: request, to: path, timeoutSeconds: timeout))
            }
        }
    }

    @Test("pruneAbandoned removes dead PID dirs and preserves live PID dirs")
    func pruneAbandonedDirs() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let deadDir = baseDir.appendingPathComponent("c-ipc.999999.abcdef", isDirectory: true)
        let liveDir = baseDir.appendingPathComponent("c-ipc.\(getpid()).123456", isDirectory: true)
        try FileManager.default.createDirectory(at: deadDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try Data().write(to: deadDir.appendingPathComponent("s"))
        try Data().write(to: liveDir.appendingPathComponent("s"))

        CortaSocketServer.pruneAbandoned(in: baseDir.path)

        #expect(!FileManager.default.fileExists(atPath: deadDir.path))
        #expect(FileManager.default.fileExists(atPath: liveDir.path))
    }
}
