import Foundation
import Observation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "跟随系统 / System"
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }
}

@MainActor
@Observable
public final class L10n {
    public static let shared = L10n()

    public var language: AppLanguage = .system

    public init(language: AppLanguage = .system) {
        self.language = language
    }

    public var isEnglish: Bool {
        switch language {
        case .zhHans:
            false
        case .en:
            true
        case .system:
            !(Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true)
        }
    }

    /// For dates, which would follow the system otherwise.
    public var locale: Locale { Locale(identifier: isEnglish ? "en" : "zh-Hans") }

    public func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    public static func s(_ zh: String, _ en: String) -> String {
        shared.t(zh, en)
    }
}
