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
import Synchronization

nonisolated enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case japanese = "ja"
    case korean = "ko"
    case german = "de"
    case french = "fr"
    case spanish = "es"
    case brazilianPortuguese = "pt-BR"

    /// Keep the choices recognizable even when the current UI is unfamiliar.
    var displayName: String {
        switch self {
        case .system: L10n.text("settings.appearance.followSystem")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .german: "Deutsch"
        case .french: "Français"
        case .spanish: "Español"
        case .brazilianPortuguese: "Português (Brasil)"
        }
    }
}

nonisolated enum L10n {
    /// AppKit menus and Settings search cache their titles. Resolve all Corta
    /// strings against one launch snapshot, including calls from background tasks.
    struct Catalog: Sendable {
        let language: AppLanguage
        private let resources: Bundle

        init(language: AppLanguage) {
            self.language = language
            // Pin the chosen catalog for the entire launch. Preference-based
            // lookup can return raw keys for English in a non-English host.
            if language != .system,
                let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
                let bundle = Bundle(path: path)
            {
                resources = bundle
            } else {
                resources = .main
            }
        }

        func text(_ key: String) -> String {
            resources.localizedString(forKey: key, value: nil, table: nil)
        }

        func format(_ key: String, arguments: [CVarArg]) -> String {
            let template = text(key)
            // A stringsdict substitution (%#@name@ or %1$#@name@) also needs
            // the language's plural rules. Keep ordinary format strings unchanged.
            if language != .system, template.contains("#@") {
                return String(format: template, locale: Locale(identifier: language.rawValue), arguments: arguments)
            }
            return String(format: template, arguments: arguments)
        }
    }

    private static let catalog = Mutex(Catalog(language: .system))

    @MainActor static func configureAtLaunch(_ language: AppLanguage) {
        catalog.withLock { $0 = Catalog(language: language) }
    }

    static var language: AppLanguage { catalog.withLock { $0.language } }

    static func text(_ key: String) -> String {
        catalog.withLock { $0 }.text(key)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        catalog.withLock { $0 }.format(key, arguments: arguments)
    }
}
