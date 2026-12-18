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

// Holds the update feed, the signatures in it and the archives it points
// at to one invariant (issue raised 2026-09-25).
//
// `corta-release-check --appcast` establishes that invariant for the
// version being released, at the moment it is released. Two things were
// missing from it, and this tool is both:
//
//   1. It checked that `sparkle:edSignature` was *present*, never that it
//      was *valid*. A signature made with a private key whose public half
//      is not the `SUPublicEDKey` the shipped app carries is a perfectly
//      well-formed signature that every installed Corta rejects — an
//      update nobody can install, with green checks all the way through.
//      The SHA-256 sidecar does not catch it: it proves the bytes are the
//      published bytes, not that the key pairs with the app.
//
//   2. Nothing looked at the feed again afterwards. `appcast.xml` on
//      `main` *is* the live feed (`SUFeedURL` points straight at it), so a
//      hand edit, a bad merge or a corrupted older entry is served to
//      every running Corta and no check ever runs against it.
//
//   verify-appcast.swift [APPCAST] [PLIST]
//       [--archive PATH --version V] [--download]
//
// With no options it is offline and needs nothing built: structure, the
// enclosure URL each item must carry for its own version, build numbers
// unique and ordered, signature and key well-formed. That is the layer
// cheap enough to run on every CI run.
//
// `--archive PATH --version V` additionally verifies that item's signature
// over a local archive — the release-time check, still offline.
//
// `--download` fetches every enclosure and verifies every item. That is
// the whole invariant, and it is what the nightly run does.
//
// Exit status is the number of failed checks, as `corta-release-check` does.

import CryptoKit
import Foundation

// MARK: - Arguments

var appcastPath = "appcast.xml"
var plistPath = "Sparkle-Info.plist"
var archivePath: String?
var archiveVersion: String?
var download = false
var positional: [String] = []

var arguments = Array(CommandLine.arguments.dropFirst())
while let argument = arguments.first {
    arguments.removeFirst()
    switch argument {
    case "--archive": archivePath = arguments.isEmpty ? nil : arguments.removeFirst()
    case "--version": archiveVersion = arguments.isEmpty ? nil : arguments.removeFirst()
    case "--download": download = true
    default:
        // Anything unrecognised is an error, never a positional. A typo'd
        // flag — `--downlaod` — would otherwise be swallowed and the tool
        // would print "all checks passed" having downloaded and verified
        // nothing, which is the class of silent pass this whole file
        // exists to remove.
        if argument.hasPrefix("-") || positional.count >= 2 {
            FileHandle.standardError.write(Data("unknown argument: \(argument)\n".utf8))
            exit(2)
        }
        positional.append(argument)
    }
}
if positional.count > 0 { appcastPath = positional[0] }
if positional.count > 1 { plistPath = positional[1] }
if (archivePath == nil) != (archiveVersion == nil) {
    FileHandle.standardError.write(Data("--archive and --version go together\n".utf8))
    exit(2)
}

var failures = 0
func fail(_ message: String) {
    print("FAIL  \(message)")
    failures += 1
}
func pass(_ message: String) { print("ok    \(message)") }

/// Exit status is the number of failed checks, as `corta-release-check` does.
func finish() -> Never {
    if failures == 0 {
        print("verify-appcast: all checks passed")
    } else {
        print("verify-appcast: \(failures) check(s) failed")
    }
    exit(Int32(min(failures, 125)))
}

// MARK: - The public key the shipped app carries

guard let plistData = FileManager.default.contents(atPath: plistPath),
    let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil)
        as? [String: Any]
else {
    fail("cannot read \(plistPath)")
    exit(1)
}
guard let publicKeyBase64 = plist["SUPublicEDKey"] as? String else {
    fail("\(plistPath) has no SUPublicEDKey")
    exit(1)
}
guard let publicKeyBytes = Data(base64Encoded: publicKeyBase64), publicKeyBytes.count == 32,
    let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyBytes)
else {
    fail("SUPublicEDKey is not a 32-byte Ed25519 public key")
    exit(1)
}
pass("SUPublicEDKey is a well-formed Ed25519 public key")

// MARK: - The feed

struct Item {
    let shortVersion: String
    let build: Int
    let url: String
    let length: Int
    let signature: Data
}

guard let document = try? XMLDocument(contentsOf: URL(fileURLWithPath: appcastPath)) else {
    fail("cannot parse \(appcastPath) as XML")
    exit(1)
}
pass("\(appcastPath) is well-formed XML")

let sparkleNamespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
func sparkleText(_ element: XMLElement, _ name: String) -> String? {
    element.elements(forName: "sparkle:\(name)").first?.stringValue
}

var items: [Item] = []
let itemElements = (try? document.nodes(forXPath: "//item")) as? [XMLElement] ?? []
if itemElements.isEmpty { fail("the feed has no <item>") }

for element in itemElements {
    let short = sparkleText(element, "shortVersionString") ?? "?"
    guard let buildText = sparkleText(element, "version"), let build = Int(buildText) else {
        fail("item \(short) has no integer sparkle:version — Sparkle compares build numbers")
        continue
    }
    guard let enclosure = element.elements(forName: "enclosure").first else {
        fail("item \(short) has no <enclosure>")
        continue
    }
    guard let url = enclosure.attribute(forName: "url")?.stringValue else {
        fail("item \(short) enclosure has no url")
        continue
    }
    guard let lengthText = enclosure.attribute(forName: "length")?.stringValue,
        let length = Int(lengthText), length > 0
    else {
        fail("item \(short) enclosure has no positive length")
        continue
    }
    let signatureAttribute =
        enclosure.attribute(forName: "sparkle:edSignature")
        ?? enclosure.attribute(forLocalName: "edSignature", uri: sparkleNamespace)
    guard let signatureText = signatureAttribute?.stringValue,
        let signature = Data(base64Encoded: signatureText), signature.count == 64
    else {
        fail("item \(short) has no base64 64-byte sparkle:edSignature")
        continue
    }
    // D26: immutable historical ZIPs remain valid; every later release is DMG.
    let parts = short.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
          let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else {
        fail("item \(short) has no stable semantic version")
        continue
    }
    let version = [major, minor, patch], lastZIP = [1, 1, 8]
    let suffix = version == lastZIP || version.lexicographicallyPrecedes(lastZIP) ? "zip" : "dmg"
    let expectedURL =
        "https://github.com/noah-qin/Corta/releases/download/v\(short)/Corta-\(short).\(suffix)"
    if url != expectedURL {
        fail("item \(short) enclosure url is \(url), expected \(expectedURL)")
    }
    items.append(
        Item(shortVersion: short, build: build, url: url, length: length, signature: signature))
}

if !items.isEmpty {
    pass("\(items.count) item(s) carry a version, a build, an enclosure and a signature")
}

// Sparkle offers whichever item has the highest build number, so a repeat
// makes one release invisible to everyone on the other.
// Guarded on a non-empty list: with every item rejected above, both of
// these are vacuously true and the summary would read as though ordering
// had been checked.
let builds = items.map(\.build)
if items.isEmpty {
    if !itemElements.isEmpty {
        fail("no item in the feed could be read; nothing was checked for order or uniqueness")
    }
} else {
    if Set(builds).count != builds.count {
        fail("build numbers repeat in the feed: \(builds)")
    } else {
        pass("build numbers are unique")
    }
    if builds != builds.sorted(by: >) {
        fail("items are not newest-first by build number: \(builds)")
    } else {
        pass("items are newest-first by build number")
    }
}
let shortVersions = items.map(\.shortVersion)
if Set(shortVersions).count != shortVersions.count {
    fail("versions repeat in the feed: \(shortVersions)")
}

// MARK: - What else an item may say

// Sparkle acts on more of an item than its enclosure: release notes it
// renders, a link it opens, a critical or informational flag it obeys, a
// phased-rollout or channel tag. None of it is covered by the enclosure's
// EdDSA signature, and copies of Corta built before `SURequireSignedFeed`
// do not check the feed's own signature, so one edit to this file on
// `main` would reach them. The feed publishes none of these; a change that
// wants one adds it here, deliberately, in the same pull request.
//
// Sparkle 2.11's `generate_appcast` inserts one channel-level
// `sparkle:bundleIdentifier` while signing. Older clients ignore it.
// `SURequireFeedBundleIdentifier` stays off until a feed that already
// carries this element is live: the key rejects a feed without it, and the
// element is written only when that release is signed. The text is pinned
// to the shipping app, so a later opt-in can be satisfied only by that id.
let shippingBundleIdentifier = "dev.noahqin.Corta"
let channelChildren: Set<String> = ["title", "link", "description", "language", "item"]
let itemChildren: Set<String> = [
    "title", "pubDate", "sparkle:version", "sparkle:shortVersionString",
    "sparkle:minimumSystemVersion", "sparkle:hardwareRequirements", "enclosure",
]
let enclosureAttributes: Set<String> = ["url", "length", "type", "sparkle:edSignature"]
func names(_ nodes: [XMLNode]?) -> [String] { (nodes ?? []).compactMap(\.name) }
func isFeedBundleIdentifier(_ node: XMLNode) -> Bool {
    if node.name == "sparkle:bundleIdentifier" { return true }
    return node.localName == "bundleIdentifier" && node.uri == sparkleNamespace
}
var bundleIdentifiers: [String] = []
var unexpected: [String] = []
for channel in (try? document.nodes(forXPath: "/rss/channel")) as? [XMLElement] ?? [] {
    for child in channel.children ?? [] where child.kind == .element {
        if isFeedBundleIdentifier(child) {
            bundleIdentifiers.append(
                child.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        } else if let name = child.name, !channelChildren.contains(name) {
            unexpected.append("channel: <\(name)>")
        }
    }
}
for element in itemElements {
    let short = sparkleText(element, "shortVersionString") ?? "?"
    let extra = names(element.children?.filter { $0.kind == .element }).filter { !itemChildren.contains($0) }
    unexpected += extra.map { "item \(short): <\($0)>" }
    for enclosure in element.elements(forName: "enclosure") {
        unexpected += names(enclosure.attributes).filter { !enclosureAttributes.contains($0) }
            .map { "item \(short): enclosure attribute \($0)" }
    }
}
if unexpected.isEmpty {
    pass("no item carries release notes, links or flags the signature does not cover")
} else {
    for entry in unexpected {
        fail("\(entry) is not something this feed publishes unsigned")
    }
}
if bundleIdentifiers.count > 1 {
    fail(
        "the feed names \(bundleIdentifiers.count) bundle identifiers; "
            + "it may name \(shippingBundleIdentifier) once")
} else if let value = bundleIdentifiers.first, value != shippingBundleIdentifier {
    let shown = value.isEmpty ? "empty" : value
    fail("the feed's bundle identifier is \(shown), expected \(shippingBundleIdentifier)")
} else if bundleIdentifiers.first == shippingBundleIdentifier {
    pass("the feed names \(shippingBundleIdentifier)")
}

// MARK: - The feed's own signature

// `SURequireSignedFeed` in `Sparkle-Info.plist` makes every Corta built with
// it refuse a feed whose trailing `<!-- sparkle-signatures:` block does not
// verify under `SUPublicEDKey`, and `SUSignedFeedFailureExpirationInterval =
// 0` takes away the fallback that would accept one anyway after twenty days
// of failures. `generate_appcast` writes the block as soon as the archive it
// signs carries the key. What is signed is every byte before the block, and
// its length — `SPUExtractAppcastContent`, mirrored here.
//
// The first build with the key is 11 (1.1.8 is 10). Until the feed offers it,
// the feed may still be unsigned; from then on an unsigned feed is a feed no
// new copy of Corta accepts, and a broken block equally so.
let firstBuildRequiringSignedFeed = 11
let requiresSignedFeed = (plist["SURequireSignedFeed"] as? Bool) == true
let feedBytes = FileManager.default.contents(atPath: appcastPath) ?? Data()
if let prefix = feedBytes.range(of: Data("<!-- sparkle-signatures:\n".utf8), options: .backwards) {
    let content = feedBytes.subdata(in: feedBytes.startIndex..<prefix.lowerBound)
    let afterPrefix = feedBytes.subdata(in: prefix.upperBound..<feedBytes.endIndex)
    var signatureText: String?
    var lengthText: String?
    if let suffix = afterPrefix.range(of: Data("-->".utf8)) {
        let block = String(
            decoding: afterPrefix.subdata(in: afterPrefix.startIndex..<suffix.lowerBound), as: UTF8.self)
        for line in block.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("edSignature:") {
                signatureText = line.dropFirst("edSignature:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("length:") {
                lengthText = line.dropFirst("length:".count).trimmingCharacters(in: .whitespaces)
            }
        }
    }
    if let signatureText, let signature = Data(base64Encoded: signatureText),
        let lengthText, Int(lengthText) == content.count,
        publicKey.isValidSignature(signature, for: content)
    {
        pass("the feed's own signature verifies under SUPublicEDKey (\(content.count) bytes)")
    } else {
        fail(
            "the feed's sparkle-signatures block does not verify over the \(content.count) bytes "
                + "before it — every Corta built with SURequireSignedFeed would refuse this feed")
    }
} else if requiresSignedFeed, items.contains(where: { $0.build >= firstBuildRequiringSignedFeed }) {
    fail(
        "the feed offers build \(firstBuildRequiringSignedFeed) or later, which requires a signed "
            + "feed, and carries no sparkle-signatures block")
} else {
    pass("the feed is unsigned, and offers no build that requires it signed yet")
}

// MARK: - Signatures

func verify(_ item: Item, bytes: Data, source: String) {
    if bytes.count != item.length {
        fail("\(item.shortVersion): \(source) is \(bytes.count) bytes, feed says \(item.length)")
        return
    }
    if publicKey.isValidSignature(item.signature, for: bytes) {
        pass("\(item.shortVersion): signature verifies under SUPublicEDKey (\(bytes.count) bytes)")
    } else {
        fail(
            "\(item.shortVersion): sparkle:edSignature does NOT verify under the app's "
                + "SUPublicEDKey — every installed Corta would reject this update")
    }
}

if let archivePath, let archiveVersion {
    // Recorded and carried on rather than exiting: `--archive` and
    // `--download` are allowed together, and a run that stops here would
    // print a summary implying the whole tool had run.
    if let item = items.first(where: { $0.shortVersion == archiveVersion }) {
        if let bytes = FileManager.default.contents(atPath: archivePath) {
            verify(item, bytes: bytes, source: archivePath)
        } else {
            fail("cannot read \(archivePath)")
        }
    } else {
        fail("the feed has no item for \(archiveVersion)")
    }
}

/// One retry, and a deadline, because this runs unattended. The job
/// exists to detect a corrupted feed; a transient GitHub blip that turns
/// it red teaches the reader to ignore it, which costs more than the check
/// is worth.
func fetch(_ url: URL, attempts: Int = 2, timeout: TimeInterval = 120) -> Result<Data, Error> {
    var lastError: Error = URLError(.unknown)
    for attempt in 1...attempts {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = timeout
        configuration.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: configuration)
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<Data, Error>?
        session.dataTask(with: url) { data, response, error in
            defer { semaphore.signal() }
            if let error { result = .failure(error); return }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                result = .failure(
                    NSError(
                        domain: "verify-appcast", code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
                return
            }
            result = .success(data ?? Data())
        }.resume()
        semaphore.wait()
        switch result {
        case .success(let data): return .success(data)
        case .failure(let error):
            lastError = error
            if attempt < attempts {
                print("      retrying \(url.lastPathComponent) after \(error.localizedDescription)")
            }
        case nil: lastError = URLError(.unknown)
        }
    }
    return .failure(lastError)
}

if download {
    // Every item is held to the *current* SUPublicEDKey. That is right
    // while the key is the one it has always been; rotating it (the
    // private half lives in the reviewed `release` environment, D20) would
    // make every historical entry fail here for ever, since each was
    // signed with the old key and is only ever offered to clients that
    // hold it. A rotation therefore means pruning the entries signed with
    // the retired key, or teaching this loop which key each item belongs
    // to — not silencing the failure.
    for item in items {
        guard let url = URL(string: item.url) else {
            fail("\(item.shortVersion): enclosure url is not a URL")
            continue
        }
        switch fetch(url) {
        case .success(let bytes):
            verify(item, bytes: bytes, source: item.url)
        case .failure(let error):
            fail("\(item.shortVersion): cannot download \(item.url) — \(error.localizedDescription)")
        }
    }
}

finish()
