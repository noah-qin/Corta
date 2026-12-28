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

// Compile-time declarations for DeviceKit 290.3. Only the module and text
// stub are built. Swift uses resilient accessors for these opaque types.
// These bodies are never linked or copied to the application.
public final class PluginManager {
    public static var shared: PluginManager { fatalError() }
    public var actionBarControlProviders: some Any { false }
}

public protocol ProviderProtocol {
    var identifier: String { get }
    var orderingPriority: Int { get }
}

public protocol ActionBarControlProvider: ProviderProtocol {
    @MainActor func controls(
        deviceID: UUID, onError: @escaping @MainActor @Sendable (Error) -> Void
    ) -> [ActionBarControl]
}

public struct ActionBarControl {
    public var id: ActionBarControlIdentifier { fatalError() }
    public var view: AnyView { fatalError() }
}

public struct ActionBarControlIdentifier {
    public var id: String { fatalError() }
}
