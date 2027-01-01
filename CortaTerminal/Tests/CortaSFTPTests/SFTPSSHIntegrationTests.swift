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

import Darwin
import Foundation
import Testing

@testable import CortaSFTP

/// Opt-in encrypted TCP fixture. The runner creates private keys/configuration
/// and an unprivileged localhost sshd; no personal SSH policy is consulted.
@Suite("SSH/SFTP encrypted localhost integration", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["CORTA_SSH_TEST_ROOT"] != nil,
        "Run scripts/verify-ssh-integration.py to provide the isolated sshd fixture"))
struct SFTPSSHIntegrationTests {
    private var root: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["CORTA_SSH_TEST_ROOT"]!)
    }
    private func client(config: String = "ssh.conf") -> SFTPConnection {
        SFTPConnection(host: "fixture", arguments: ["-F", root.appendingPathComponent(config).path,
            "-s", "--", "fixture", "sftp"], environment: ProcessInfo.processInfo.environment)
    }

    @Test("real SSH authentication, host verification and SFTP round-trip")
    func authenticatedRoundTrip() async throws {
        let connection = client()
        defer { connection.close() }
        #expect(try await connection.connect().version == 3)
        let source = root.appendingPathComponent("payload")
        let target = root.appendingPathComponent("download")
        let bytes = Data((0..<200000).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        _ = try await connection.upload(from: source, to: root.appendingPathComponent("remote/file").path,
            policy: .overwrite, partialDisposition: .remove, progress: nil)
        _ = try await connection.download(remotePath: root.appendingPathComponent("remote/file").path,
            to: target, policy: .overwrite, partialDisposition: .remove, progress: nil)
        #expect(try Data(contentsOf: target) == bytes)
        connection.close()
        await #expect(throws: SFTPError.self) { try await connection.listDirectory(path: "/") }
    }

    /// The connect sheet's fields, not the config, name the user, port and
    /// key: the argv `SFTPSubprocessChannel.arguments(host:options:)` builds
    /// for them reaches a real sshd.
    @Test("a user, port and key given as options sign in")
    func optionsSignIn() async throws {
        let environment = ProcessInfo.processInfo.environment
        let port = try #require(environment["CORTA_SSH_TEST_PORT"])
        let options = ["-F", root.appendingPathComponent("bare.conf").path,
            "-l", NSUserName(), "-p", port,
            "-i", root.appendingPathComponent("client").path, "-oIdentitiesOnly=yes"]
        let connection = SFTPConnection(
            host: "127.0.0.1",
            arguments: SFTPSubprocessChannel.arguments(host: "127.0.0.1", options: options),
            environment: environment)
        defer { connection.close() }
        #expect(try await connection.connect().version == 3)
    }

    /// OpenSSH's `SSH_ASKPASS`, forced, with no terminal: what the app's
    /// askpass rides on. A stand-in program answers here; the app's own is
    /// tested against its broker in `SSHAskpassBrokerTests`.
    private func askpass(answering answer: String?) throws -> (environment: [String: String], log: URL) {
        let log = root.appendingPathComponent("askpass-\(UUID().uuidString).log")
        let script = root.appendingPathComponent("askpass-\(UUID().uuidString).sh")
        let response = answer.map { "printf '%s\\n' '\($0)'" } ?? "exit 1"
        try """
            #!/bin/sh
            printf '%s\\n--\\n' "$1" >> '\(log.path)'
            \(response)
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS"] = script.path
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment.removeValue(forKey: "DISPLAY")
        return (environment, log)
    }

    @Test("a key passphrase is asked through SSH_ASKPASS and signs in")
    func passphraseThroughAskpass() async throws {
        let (environment, log) = try askpass(answering: "corta pass phrase")
        let connection = SFTPConnection(
            host: "fixture",
            arguments: ["-F", root.appendingPathComponent("locked.conf").path, "-s", "--", "fixture", "sftp"],
            environment: environment)
        defer { connection.close() }
        #expect(try await connection.connect().version == 3)
        #expect(try String(contentsOf: log, encoding: .utf8).contains("passphrase"))
    }

    @Test("a wrong passphrase through SSH_ASKPASS is an authentication failure")
    func wrongPassphraseThroughAskpass() async throws {
        let (environment, _) = try askpass(answering: "not it")
        let connection = SFTPConnection(
            host: "fixture",
            arguments: ["-F", root.appendingPathComponent("locked.conf").path, "-s", "--", "fixture", "sftp"],
            environment: environment)
        defer { connection.close() }
        await #expect(throws: SFTPError.self) { try await connection.connect() }
    }

    /// The question the app shows as "Trust the host key": ssh's own, ending
    /// in "(yes/no/[fingerprint])?", answered "yes", and the key then saved.
    @Test("an unknown host key is asked through SSH_ASKPASS and accepted")
    func hostKeyThroughAskpass() async throws {
        let known = root.appendingPathComponent("tofu_known_hosts")
        try? FileManager.default.removeItem(at: known)
        let arguments = ["-F", root.appendingPathComponent("tofu.conf").path, "-s", "--", "fixture", "sftp"]
        let declined = try askpass(answering: nil)
        let refused = SFTPConnection(host: "fixture", arguments: arguments, environment: declined.environment)
        defer { refused.close() }
        await #expect(throws: SFTPError.self) { try await refused.connect() }
        #expect(!FileManager.default.fileExists(atPath: known.path))

        let (environment, log) = try askpass(answering: "yes")
        let connection = SFTPConnection(host: "fixture", arguments: arguments, environment: environment)
        defer { connection.close() }
        #expect(try await connection.connect().version == 3)
        let asked = try String(contentsOf: log, encoding: .utf8)
        #expect(asked.contains("(yes/no/[fingerprint])?"))
        let fingerprint = try String(contentsOf: root.appendingPathComponent("host_fingerprint"), encoding: .utf8)
        #expect(asked.contains(fingerprint))
        #expect(FileManager.default.fileExists(atPath: known.path))
    }

    /// A `RemoteCommand` or `RequestTTY force` written for interactive
    /// logins: ssh would refuse the subsystem, or a remote terminal would
    /// mangle the frames, unless the channel switches them off.
    @Test("login-only RemoteCommand and RequestTTY do not reach the channel")
    func loginSettingsAreOverridden() async throws {
        let connection = SFTPConnection(
            host: "fixture",
            arguments: SFTPSubprocessChannel.arguments(
                host: "fixture", options: ["-F", root.appendingPathComponent("login.conf").path]),
            environment: ProcessInfo.processInfo.environment)
        defer { connection.close() }
        #expect(try await connection.connect().version == 3)
    }

    @Test("wrong client key cannot establish an SFTP session")
    func authenticationFails() async {
        let connection = client(config: "auth-failure.conf")
        defer { connection.close() }
        await #expect(throws: SFTPError.self) { try await connection.connect() }
        #expect(connection.capabilities == nil)
    }

    @Test("wrong known host key cannot establish an SFTP session")
    func hostKeyFails() async {
        let connection = client(config: "key-failure.conf")
        defer { connection.close() }
        await #expect(throws: SFTPError.self) { try await connection.connect() }
        #expect(connection.capabilities == nil)
    }
}

extension SFTPSSHIntegrationTests {
    // SF01-N / SF06-N / SF08-B. The runner pins the host key. A fresh
    // owner-only directory and a random marker also bind each subsystem
    // to this run's filesystem, even when several fixtures run at once.
    @Test("cancel both directions and resume on independent SSH channels")
    func independentChannelResume() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["CORTA_SSH_TEST_ROOT"])
        let parent = try #require(fixtureRemoteDirectory(in: path))
        let directory = parent.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer {
            do { try manager.removeItem(at: directory) } catch {
                Issue.record("Could not remove the private transfer fixture")
            }
        }
        let marker = UUID().uuidString
        try Data().write(to: directory.appendingPathComponent(marker), options: .withoutOverwriting)
        try await Self.checkChannels(local: root, remote: directory.path, owner: getuid(), marker: marker) {
            client()
        }
    }

    static func checkChannels(
        local: URL, remote: String, owner: UInt32, marker: String, makeClient: () -> SFTPConnection
    ) async throws {
        let name = "-空 格 '[1] #.bin"
        func verifiedClient(expected: Set<String>) async throws -> SFTPConnection {
            let channel = makeClient()
            do {
                try await channel.connect()
                let attributes = try await channel.lstat(path: remote)
                try #require(attributes.userID == owner)
                try #require(attributes.permissions == 0o40700)
                try #require(try await channel.realPath(path: remote) == remote)
                let entries = try await channel.listDirectory(path: remote)
                let files = entries.filter { ![".", ".."].contains($0.filenameUTF8) }.map(\.filename)
                try #require(Set(files) == Set(expected.map { Array($0.utf8) }))
                return channel
            } catch {
                channel.close()
                throw error
            }
        }

        let first = try await verifiedClient(expected: [marker])
        defer { first.close() }
        let peer = try await verifiedClient(expected: [marker])
        defer { peer.close() }
        let path = remote + "/" + name
        let scratch = local.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: scratch) } catch {
                Issue.record("Could not remove the local transfer fixture")
            }
        }
        let source = scratch.appendingPathComponent("source")
        let target = scratch.appendingPathComponent("target")
        let payload = Data((0..<524288).map { UInt8($0 % 251) })
        try payload.write(to: source, options: .withoutOverwriting)
        try await resumeUpload(first, peer: peer, source: source, path: path, size: UInt64(payload.count))
        let fresh = try await verifiedClient(expected: [marker, name])
        defer { fresh.close() }
        try await resumeDownload(peer, fresh: fresh, target: target, path: path, payload: payload)
    }

    private static func resumeUpload(
        _ first: SFTPConnection, peer: SFTPConnection, source: URL, path: String, size: UInt64
    ) async throws {
        let job = Task {
            try await first.upload(from: source, to: path, policy: .fail, partialDisposition: .keepForResume) {
                if $0.completedBytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: SFTPError.cancelled) { try await job.value }
        first.close()
        let partial = path + SFTPTransferEngine.partialSuffix
        let folder = (path as NSString).deletingLastPathComponent
        let before = try await peer.listDirectory(path: folder)
        #expect(!before.contains { $0.filenameUTF8 == (path as NSString).lastPathComponent })
        let kept = try #require(try await peer.lstat(path: partial).size)
        try #require(kept > 0 && kept < size)
        let receipt = try await peer.upload(from: source, to: path, policy: .resume,
            partialDisposition: .keepForResume, progress: nil)
        #expect(receipt.resumedFromOffset == kept)
        #expect(receipt.bytesTransferred == size - kept)
    }

    private static func resumeDownload(
        _ peer: SFTPConnection, fresh: SFTPConnection, target: URL, path: String, payload: Data
    ) async throws {
        let partial = URL(fileURLWithPath: target.path + SFTPTransferEngine.partialSuffix)
        let job = Task {
            try await peer.download(remotePath: path, to: target, policy: .fail, partialDisposition: .keepForResume) {
                if $0.completedBytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: SFTPError.cancelled) { try await job.value }
        peer.close()
        #expect(!FileManager.default.fileExists(atPath: target.path))
        let prefix = try Data(contentsOf: partial)
        try #require(!prefix.isEmpty && prefix.count < payload.count)
        #expect(payload.starts(with: prefix))
        let receipt = try await fresh.download(remotePath: path, to: target, policy: .resume,
            partialDisposition: .keepForResume, progress: nil)
        #expect(receipt.resumedFromOffset == UInt64(prefix.count))
        #expect(receipt.bytesTransferred == UInt64(payload.count - prefix.count))
        #expect(try Data(contentsOf: target) == payload)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }
}

/// The runner creates a direct child of /private/tmp. Foundation can spell
/// that directory /tmp after resolving links, unlike the SFTP server.
private func fixtureRemoteDirectory(in path: String) -> URL? {
    let prefix = "/private/tmp/corta-ssh-fixture-"
    guard path.hasPrefix(prefix), path != prefix,
        !path.dropFirst(prefix.count).contains("/"), !path.utf8.contains(0) else { return nil }
    var rootInfo = stat()
    guard lstat(path, &rootInfo) == 0, rootInfo.st_mode & S_IFMT == S_IFDIR,
        rootInfo.st_uid == getuid(), rootInfo.st_mode & 0o7777 == 0o700 else { return nil }

    let remote = path + "/remote"
    var info = stat()
    guard lstat(remote, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
        let resolved = realpath(remote, nil) else { return nil }
    defer { free(resolved) }
    guard strcmp(resolved, remote) == 0 else { return nil }
    return URL(fileURLWithPath: remote, isDirectory: true)
}

struct SFTPFixturePathTests {
    @Test func acceptsOnlyThePrivatePhysicalDirectory() throws {
        let manager = FileManager.default
        let root = "/private/tmp/corta-ssh-fixture-" + UUID().uuidString
        try manager.createDirectory(atPath: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(atPath: root) }
        let remote = root + "/remote"
        #expect(fixtureRemoteDirectory(in: root) == nil)
        try manager.createDirectory(atPath: remote, withIntermediateDirectories: false)
        #expect(fixtureRemoteDirectory(in: root)?.path == remote)
        #expect(fixtureRemoteDirectory(in: String(root.dropFirst("/private".count))) == nil)
        #expect(fixtureRemoteDirectory(in: root + "/.") == nil)
        #expect(fixtureRemoteDirectory(in: root + "/") == nil)
        try manager.setAttributes([.posixPermissions: 0o750], ofItemAtPath: root)
        #expect(fixtureRemoteDirectory(in: root) == nil)
    }

    @Test func rejectsLinksAndOrdinaryFiles() throws {
        let manager = FileManager.default
        let root = "/private/tmp/corta-ssh-fixture-" + UUID().uuidString
        try manager.createDirectory(atPath: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(atPath: root) }
        let remote = root + "/remote"
        try manager.createDirectory(atPath: remote, withIntermediateDirectories: false)
        let alias = root + "-alias"
        try manager.createSymbolicLink(atPath: alias, withDestinationPath: root)
        defer { try? manager.removeItem(atPath: alias) }
        #expect(fixtureRemoteDirectory(in: alias) == nil)
        try manager.moveItem(atPath: remote, toPath: root + "/other")
        try manager.createSymbolicLink(atPath: remote, withDestinationPath: root + "/other")
        #expect(fixtureRemoteDirectory(in: root) == nil)
        try manager.removeItem(atPath: remote)
        try Data().write(to: URL(fileURLWithPath: remote), options: .withoutOverwriting)
        #expect(fixtureRemoteDirectory(in: root) == nil)
    }
}
