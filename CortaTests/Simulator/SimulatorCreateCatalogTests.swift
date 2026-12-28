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
import Foundation
import Testing

@testable import Corta

@MainActor
struct SimulatorCreateCatalogTests {
    private let runtime = SimulatorRuntime(
        identifier: "ios", name: "iOS", version: "27", isAvailable: true, supportedDeviceTypeIdentifiers: ["phone"])
    private let phone = SimulatorDeviceType(
        identifier: "phone", name: "Phone", productFamily: "iPhone", bundlePath: nil)
    private let image = AndroidSystemImage(apiLevel: "36", tag: "default", abi: "arm64", relativeSysdir: "old")
    private let failure = CortaIPCError(code: "SIMCTL_LIST_FAILED", message: "fixture")

    @Test func androidSuccessCannotHideIOSFailure() async {
        let catalog = SimulatorCreateCatalog()
        await catalog.loadIOS {
            await catalog.loadAndroid { [image] }
            throw failure
        }
        #expect(catalog.platform == .ios)
        #expect(catalog.status == .failed("fixture", cached: false))
        #expect(!catalog.hasCurrentSelection)
        catalog.platform = .android
        #expect(catalog.hasCurrentSelection)
        catalog.refresh()
        #expect(!catalog.hasCurrentSelection)
        await catalog.loadIOS { ([runtime], [phone]) }
        #expect(catalog.platform == .android)
        #expect(catalog.status == .idle)
        await catalog.loadAndroid { [image] }
        #expect(catalog.hasCurrentSelection)
        catalog.platform = .ios
        #expect(catalog.hasCurrentSelection)
    }

    @Test func emptyAndMissingToolsRemainDistinct() async {
        let catalog = SimulatorCreateCatalog()
        await catalog.loadIOS { ([], []) }
        await catalog.loadAndroid { [] }
        #expect(catalog.iosStatus == .empty)
        #expect(catalog.androidStatus == .empty)
        #expect(!catalog.hasCurrentSelection)
        catalog.refresh()
        await catalog.loadIOS { throw CortaIPCError(code: "XCRUN_MISSING", message: "missing") }
        await catalog.loadAndroid { nil }
        #expect(catalog.iosStatus == .missingTools)
        #expect(catalog.androidStatus == .missingTools)
        #expect(!catalog.hasCurrentSelection)
    }

    @Test func failedRefreshDisablesBothCachedChoicesUntilRecovery() async {
        let catalog = SimulatorCreateCatalog()
        await catalog.loadIOS { ([runtime], [phone]) }
        await catalog.loadAndroid { throw CocoaError(.fileReadNoPermission) }
        #expect(catalog.hasCurrentSelection)
        catalog.platform = .android
        let error = CocoaError(.fileReadNoPermission)
        #expect(catalog.status == .failed(error.localizedDescription, cached: false))
        catalog.refresh()
        await catalog.loadIOS { ([runtime], [phone]) }
        await catalog.loadAndroid { [image] }
        catalog.refresh()
        await catalog.loadIOS { throw failure }
        await catalog.loadAndroid { throw error }
        #expect(catalog.status == .failed(error.localizedDescription, cached: true))
        #expect(catalog.selectedImage == image)
        #expect(!catalog.hasCurrentSelection)
        catalog.platform = .ios
        #expect(catalog.status == .failed("fixture", cached: true))
        #expect(catalog.selectedModel == phone)
        #expect(!catalog.hasCurrentSelection)
        catalog.refresh()
        await catalog.loadIOS { ([runtime], [phone]) }
        #expect(catalog.hasCurrentSelection)
    }

    @Test func supersededLoadsCannotCommitLateResults() async {
        let catalog = SimulatorCreateCatalog()
        await catalog.loadIOS {
            await catalog.loadAndroid {
                catalog.refresh()
                await catalog.loadIOS { ([runtime], [phone]) }
                await catalog.loadAndroid { [image] }
                throw CocoaError(.fileReadUnknown)
            }
            return ([], [])
        }
        #expect(catalog.iosStatus == .available)
        #expect(catalog.androidStatus == .available)
        #expect(catalog.selectedModel == phone)
        #expect(catalog.selectedImage == image)
    }

    @Test(arguments: [true, false])
    func removedTargetsRequireNewSelections(emptyBetweenLoads: Bool) async {
        let catalog = SimulatorCreateCatalog()
        await catalog.loadIOS { ([runtime], [phone]) }
        await catalog.loadAndroid { [image] }
        catalog.refresh()
        if emptyBetweenLoads {
            await catalog.loadIOS { ([], []) }
            await catalog.loadAndroid { [] }
            catalog.refresh()
        }
        let newer = SimulatorRuntime(
            identifier: "new", name: "New", version: "28", isAvailable: true, supportedDeviceTypeIdentifiers: [])
        let other = AndroidSystemImage(apiLevel: "37", tag: "default", abi: "arm64", relativeSysdir: "other")
        await catalog.loadIOS { ([newer], [phone]) }
        await catalog.loadAndroid { [other] }
        #expect(catalog.selectedRuntime == nil)
        #expect(!catalog.hasCurrentSelection)
        catalog.selectedRuntimeID = newer.id
        #expect(catalog.hasCurrentSelection)
        catalog.platform = .android
        #expect(catalog.selectedImage == nil)
        #expect(!catalog.hasCurrentSelection)
        catalog.imageID = other.id
        #expect(catalog.hasCurrentSelection)
    }

    @Test func missingImageDirectoryIsEmptyButUnreadableInventoryThrows() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let images = root.appendingPathComponent("system-images")
        #expect(try AndroidSDKLocator.installedSystemImages(in: root).isEmpty)
        try Data().write(to: images)
        #expect(throws: (any Error).self) {
            try AndroidSDKLocator.installedSystemImages(in: root)
        }
    }

    @Test func incompatibleModelsNeverBecomeFallbacks() async {
        let catalog = SimulatorCreateCatalog()
        let tablet = SimulatorDeviceType(identifier: "pad", name: "Tablet", productFamily: "iPad", bundlePath: nil)
        await catalog.loadIOS { ([runtime], [phone]) }
        catalog.refresh()
        await catalog.loadIOS { ([runtime], [tablet]) }
        #expect(catalog.models.isEmpty)
        #expect(catalog.selectedModel == nil)
        #expect(!catalog.hasCurrentSelection)
    }
}
