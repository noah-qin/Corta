# Copyright 2026 Noah Qin
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0

"""Verify signed ZIP/DMG feed fixtures without changing the app's update key."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
GENERATOR = r'''
import CryptoKit
import Foundation
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let version = CommandLine.arguments[2], suffix = CommandLine.arguments[3]
// How this fixture is broken, if it is; each is signed as the real key would
// sign it, so that only the one thing is wrong.
let defect = CommandLine.arguments.count > 4 ? CommandLine.arguments[4] : "none"
let bytes = Data("signed fixture bytes; not a production disk image".utf8)
let key = Curve25519.Signing.PrivateKey()
let name = "Corta-\(version).\(suffix)"
var archive = bytes
if defect == "tampered-archive" { archive[0] ^= 1 }
if defect == "truncated-archive" { archive.removeLast() }
try archive.write(to: directory.appendingPathComponent(name))
let signature = try key.signature(for: bytes).base64EncodedString()
var channelBundle = ""
if defect == "bundle-id" { channelBundle = "<sparkle:bundleIdentifier>dev.noahqin.Corta</sparkle:bundleIdentifier>" }
if defect == "wrong-bundle-id" { channelBundle = "<sparkle:bundleIdentifier>dev.noahqin.Corta.dev</sparkle:bundleIdentifier>" }
if defect == "two-bundle-ids" {
    channelBundle = "<sparkle:bundleIdentifier>dev.noahqin.Corta</sparkle:bundleIdentifier><sparkle:bundleIdentifier>dev.noahqin.Other</sparkle:bundleIdentifier>"
}
let itemBundle = defect == "item-bundle-id" ? "<sparkle:bundleIdentifier>dev.noahqin.Corta</sparkle:bundleIdentifier>" : ""
let xml = """
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>\(channelBundle)<item>
<sparkle:version>11</sparkle:version><sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
\(defect == "notes" ? "<description>Untrusted prose</description>" : "")
\(itemBundle)
<enclosure url="https://github.com/noah-qin/Corta/releases/download/v\(version)/\(name)" length="\(defect == "wrong-length" ? bytes.count + 1 : bytes.count)" type="application/octet-stream" sparkle:edSignature="\(signature)"/>
</item></channel></rss>

"""
let content = Data(xml.utf8)
let signed = xml + "<!-- sparkle-signatures:\nedSignature: \(try key.signature(for: content).base64EncodedString())\nlength: \(content.count)\n-->\n"
var feed = signed
if defect == "tampered-feed" { feed = signed.replacingOccurrences(of: "arm64", with: "arm65") }
if defect == "unsigned-feed" { feed = xml }
try Data(feed.utf8).write(to: directory.appendingPathComponent("appcast.xml"))
let appKey = defect == "wrong-key" ? Curve25519.Signing.PrivateKey().publicKey : key.publicKey
let plist: [String: Any] = ["SUPublicEDKey": appKey.rawRepresentation.base64EncodedString(),
 "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true, "SUSignedFeedFailureExpirationInterval": 0]
try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
 .write(to: directory.appendingPathComponent("key.plist"))
'''


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "CryptoKit fixtures require macOS")
class AppcastFormatTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temporary.name)
        source = cls.root / "generate.swift"
        source.write_text(GENERATOR)
        cls.generator = cls.root / "generate"
        subprocess.run(["swiftc", str(source), "-o", str(cls.generator)], check=True, capture_output=True)

    @classmethod
    def tearDownClass(cls):
        cls.temporary.cleanup()

    def verify(self, version, suffix, defect="none"):
        with tempfile.TemporaryDirectory() as directory:
            subprocess.run([str(self.generator), directory, version, suffix, defect], check=True, capture_output=True)
            return subprocess.run(["swift", str(ROOT / "scripts/verify-appcast.swift"),
                                   str(Path(directory) / "appcast.xml"), str(Path(directory) / "key.plist"),
                                   "--archive", str(Path(directory) / f"Corta-{version}.{suffix}"),
                                   "--version", version], capture_output=True, text=True)

    def test_signed_dmg_item_and_archive_pass(self):
        result = self.verify("1.1.9", "dmg")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("signature verifies", result.stdout)

    def test_branded_version_keeps_prose_out_of_signed_feed(self):
        ok = self.verify("1.9.0", "dmg")
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        bad = self.verify("1.9.0", "dmg", "notes")
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("item 1.9.0: <description>", bad.stdout + bad.stderr)

    def test_last_zip_remains_valid(self):
        result = self.verify("1.1.8", "zip")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_formats_cannot_cross_the_transition_boundary(self):
        for version, suffix in (("1.1.9", "zip"), ("1.1.8", "dmg"), ("1.2.0", "zip")):
            result = self.verify(version, suffix)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("enclosure url", result.stdout)

    def assert_rejected(self, defect, *reasons):
        result = self.verify("1.2.0", "dmg", defect)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        for reason in reasons:
            self.assertIn(reason, result.stdout)
        return result

    def test_a_feed_changed_after_signing_is_rejected(self):
        self.assert_rejected("tampered-feed", "sparkle-signatures block does not verify")

    def test_a_feed_stripped_of_its_signature_is_rejected(self):
        self.assert_rejected("unsigned-feed", "carries no sparkle-signatures block")

    def test_a_feed_and_archive_signed_with_another_key_are_rejected(self):
        self.assert_rejected("wrong-key", "sparkle-signatures block does not verify", "does NOT verify")

    def test_a_length_that_is_not_the_archives_is_rejected(self):
        self.assert_rejected("wrong-length", "feed says")

    def test_an_archive_shorter_than_the_feed_says_is_rejected(self):
        self.assert_rejected("truncated-archive", "feed says")

    def test_an_archive_with_changed_bytes_is_rejected(self):
        self.assert_rejected("tampered-archive", "does NOT verify")

    def test_the_shipping_bundle_identifier_is_admitted_once(self):
        result = self.verify("1.9.1", "dmg", "bundle-id")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("the feed names dev.noahqin.Corta", result.stdout)

    def test_another_bundle_identifier_is_rejected(self):
        self.assert_rejected("wrong-bundle-id", "dev.noahqin.Corta.dev", "expected dev.noahqin.Corta")

    def test_a_second_bundle_identifier_is_rejected(self):
        self.assert_rejected("two-bundle-ids", "2 bundle identifiers")

    def test_a_bundle_identifier_on_an_item_is_rejected(self):
        self.assert_rejected("item-bundle-id", "item 1.2.0: <sparkle:bundleIdentifier>")
