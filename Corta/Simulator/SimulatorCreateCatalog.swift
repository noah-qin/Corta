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
import Observation

/// The two catalogs load independently. A retry may leave cached choices visible,
/// but only a current catalog can authorize creation.
@MainActor
@Observable
final class SimulatorCreateCatalog {
    enum Platform { case ios, android }

    var platform = Platform.ios
    private(set) var revision = 0
    private(set) var iosStatus = SimulatorCatalogStatus.idle
    private(set) var androidStatus = SimulatorCatalogStatus.idle
    private(set) var runtimes: [SimulatorRuntime] = []
    private var deviceTypes: [SimulatorDeviceType] = []
    private(set) var images: [AndroidSystemImage] = []
    private var didOfferRuntime = false
    private var didOfferImage = false
    private var runtimeID = ""
    var modelID = ""
    var imageID = ""

    var selectedRuntimeID: String {
        get { runtimeID }
        set {
            runtimeID = newValue
            if selectedModel == nil { modelID = preferredModelID }
        }
    }

    var selectedRuntime: SimulatorRuntime? { runtimes.first { $0.id == runtimeID } }
    var selectedModel: SimulatorDeviceType? { models.first { $0.id == modelID } }
    var selectedImage: AndroidSystemImage? { images.first { $0.id == imageID } }

    var models: [SimulatorDeviceType] {
        guard let runtime = selectedRuntime else { return [] }
        let supported = runtime.supportedDeviceTypeIdentifiers
        return supported.isEmpty ? deviceTypes : deviceTypes.filter { supported.contains($0.id) }
    }

    private var preferredModelID: String {
        models.first { $0.productFamily == "iPhone" }?.id ?? models.first?.id ?? ""
    }

    var status: SimulatorCatalogStatus { platform == .ios ? iosStatus : androidStatus }

    var hasCurrentSelection: Bool {
        guard status == .available else { return false }
        return platform == .ios ? selectedModel != nil : selectedImage != nil
    }

    func refresh() {
        revision += 1
        iosStatus = .idle
        androidStatus = .idle
    }

    func loadIOS(_ fetch: () async throws -> ([SimulatorRuntime], [SimulatorDeviceType])) async {
        let request = revision
        do {
            let (versions, types) = try await fetch()
            guard request == revision, !Task.isCancelled else { return }
            runtimes = versions
            deviceTypes = types
            iosStatus = SimulatorCatalogStatus(isEmpty: versions.isEmpty)
            if !didOfferRuntime {
                didOfferRuntime = !versions.isEmpty
                selectedRuntimeID = versions.first?.id ?? ""
            } else {
                // Never silently substitute a different target on refresh.
                if selectedRuntime == nil { runtimeID = "" }
                if selectedModel == nil { modelID = "" }
            }
        } catch {
            guard request == revision, !Task.isCancelled else { return }
            iosStatus = SimulatorCatalogStatus(iosError: error, cached: !runtimes.isEmpty)
        }
    }

    /// nil means the SDK was not found. A present SDK with no images returns [].
    func loadAndroid(_ fetch: () async throws -> [AndroidSystemImage]?) async {
        let request = revision
        do {
            let result = try await fetch()
            guard request == revision, !Task.isCancelled else { return }
            guard let result else {
                androidStatus = .missingTools
                return
            }
            images = result
            androidStatus = SimulatorCatalogStatus(isEmpty: images.isEmpty)
            if !didOfferImage {
                didOfferImage = !images.isEmpty
                imageID = images.first?.id ?? ""
            } else if selectedImage == nil {
                imageID = ""
            }
        } catch {
            guard request == revision, !Task.isCancelled else { return }
            androidStatus = .failed(error.localizedDescription, cached: !images.isEmpty)
        }
    }
}
