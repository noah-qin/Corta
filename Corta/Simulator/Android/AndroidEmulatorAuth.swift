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

import CryptoKit
import Darwin
import Foundation

/// Signs the JWTs a running emulator requires on its gRPC port.
///
/// The emulator ignores the static `grpc.token` in its discovery file. It
/// watches a directory of JSON Web Keys, and accepts a request only when the
/// bearer token is an ES256 JWT whose `kid` is in the active set, whose
/// issuer is `android-studio`, and whose `aud` names the method. The private
/// key never leaves this process; only the public JWK is written, mode 0600,
/// into the emulator's own key directory.
nonisolated final class AndroidEmulatorAuth: @unchecked Sendable {
    private final class Registration {
        weak var auth: AndroidEmulatorAuth?
        init(_ auth: AndroidEmulatorAuth) { self.auth = auth }
    }
    private static let registrationLock = NSLock()
    nonisolated(unsafe) private static var registrations: [URL: Registration] = [:]

    static func shared(jwksDirectory: URL, activeJWK: URL) -> AndroidEmulatorAuth? {
        registrationLock.withLock {
            registrations = registrations.filter { $0.value.auth != nil }
            if let existing = registrations[activeJWK]?.auth { return existing }
            guard let auth = AndroidEmulatorAuth(jwksDirectory: jwksDirectory, activeJWK: activeJWK) else { return nil }
            registrations[activeJWK] = Registration(auth)
            return auth
        }
    }

    private let key: P256.Signing.PrivateKey
    private let kid: String
    private let publication: URL
    private let lock = NSLock()
    private var cached: (token: String, expires: Int)?

    /// Registers a fresh key with the emulator. `nil` when the key directory
    /// is missing, not owned by this user, or the emulator does not pick the
    /// key up.
    init?(jwksDirectory: URL, activeJWK: URL) {
        guard Self.isOwnedDirectory(jwksDirectory) else { return nil }
        let key = P256.Signing.PrivateKey()
        let kid = "corta-" + UUID().uuidString.lowercased()
        guard Self.publish(key: key, kid: kid, in: jwksDirectory) else { return nil }
        guard Self.waitUntilActive(kid: kid, activeJWK: activeJWK) else {
            try? FileManager.default.removeItem(
                at: jwksDirectory.appendingPathComponent("\(kid).jwk"))
            return nil
        }
        self.key = key
        self.kid = kid
        publication = jwksDirectory.appendingPathComponent(kid + ".jwk")
    }

    deinit {
        try? FileManager.default.removeItem(at: publication)
    }

    /// A bearer token for one emulator method, reused until shortly before it
    /// expires.
    func bearer(for method: String) -> String? {
        let now = Int(Date().timeIntervalSince1970)
        return lock.withLock {
            if let cached, cached.expires - 30 > now {
                let parts = cached.token.split(separator: ".")
                if parts.count == 3, Self.audience(of: String(parts[1])) == method {
                    return "Bearer \(cached.token)"
                }
            }
            guard let token = Self.token(key: key, kid: kid, method: method, now: now) else {
                return nil
            }
            cached = (token, now + 300)
            return "Bearer \(token)"
        }
    }

    /// Builds an ES256 JWT. The header carries no `typ`: the emulator rejects
    /// a token that sets one.
    static func token(
        key: P256.Signing.PrivateKey, kid: String, method: String, now: Int
    ) -> String? {
        let header = #"{"alg":"ES256","kid":"\#(kid)"}"#
        let payload =
            #"{"iss":"android-studio","aud":["\#(method)"],"iat":\#(now - 5),"exp":\#(now + 300)}"#
        let signing = base64URL(Data(header.utf8)) + "." + base64URL(Data(payload.utf8))
        guard let signature = try? key.signature(for: Data(signing.utf8)) else { return nil }
        return signing + "." + base64URL(signature.rawRepresentation)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func audience(of payload: String) -> String? {
        var encoded = payload.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded.append("=") }
        guard let data = Data(base64Encoded: encoded),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let aud = object["aud"] as? [String]
        else { return nil }
        return aud.first
    }

    private static func publish(
        key: P256.Signing.PrivateKey, kid: String, in directory: URL
    ) -> Bool {
        let raw = key.publicKey.x963Representation
        guard raw.count == 65 else { return false }
        let x = base64URL(raw.subdata(in: 1..<33))
        let y = base64URL(raw.subdata(in: 33..<65))
        let jwk =
            #"{"keys":[{"kty":"EC","crv":"P-256","alg":"ES256","use":"sig","kid":"\#(kid)","x":"\#(x)","y":"\#(y)"}]}"#
        let url = directory.appendingPathComponent("\(kid).jwk")
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        let written = jwk.utf8.withContiguousStorageIfAvailable { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            return Darwin.write(descriptor, base, buffer.count) == buffer.count
        } ?? false
        Darwin.close(descriptor)
        if !written { try? FileManager.default.removeItem(at: url) }
        return written
    }

    private static func waitUntilActive(kid: String, activeJWK: URL) -> Bool {
        for _ in 0..<40 {
            if let text = try? String(contentsOf: activeJWK, encoding: .utf8), text.contains(kid) {
                return true
            }
            usleep(50_000)
        }
        return false
    }

    private static func isOwnedDirectory(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return false }
        return info.st_uid == getuid()
    }
}
