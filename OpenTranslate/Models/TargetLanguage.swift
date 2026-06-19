import Foundation

/// Target language for on-device translation via Apple's Translation framework.
enum TargetLanguage: String, CaseIterable, Identifiable {
    private static let storageKey = "targetLanguage"
    private static let sourceStorageKey = "sourceLanguage"

    static var stored: TargetLanguage {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let language = TargetLanguage(rawValue: raw) else {
            return .english
        }
        return language
    }

    static var storedSource: TargetLanguage {
        guard let raw = UserDefaults.standard.string(forKey: sourceStorageKey),
              let language = TargetLanguage(rawValue: raw) else {
            return .english
        }
        return language
    }

    func store() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }

    func storeSource() {
        UserDefaults.standard.set(rawValue, forKey: Self.sourceStorageKey)
    }

    case english = "en"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case japanese = "ja"
    case chinese = "zh"
    case korean = "ko"
    case portuguese = "pt"
    case italian = "it"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .spanish: return "Spanish"
        case .french: return "French"
        case .german: return "German"
        case .japanese: return "Japanese"
        case .chinese: return "Chinese"
        case .korean: return "Korean"
        case .portuguese: return "Portuguese"
        case .italian: return "Italian"
        }
    }

    var menuTitle: String {
        "\(flag) \(displayName)"
    }

    var flag: String {
        Self.flagEmoji(for: flagCountryCode)
    }

    var localeLanguage: Locale.Language {
        Locale.Language(identifier: rawValue)
    }

    var speechSynthesisLanguage: String { rawValue }

    var speechSynthesisLanguageCandidates: [String] {
        switch self {
        case .chinese:
            return ["zh-CN", "zh-TW", "zh-Hans", "zh"]
        case .portuguese:
            return ["pt-BR", "pt-PT", "pt"]
        default:
            return [rawValue]
        }
    }

    static func matching(_ locale: Locale.Language) -> TargetLanguage? {
        if let code = locale.languageCode?.identifier,
           let match = TargetLanguage(rawValue: code) {
            return match
        }
        let prefix = String(locale.maximalIdentifier.prefix(2))
        return TargetLanguage(rawValue: prefix)
    }

    private var flagCountryCode: String {
        switch self {
        case .english: return "US"
        case .spanish: return "ES"
        case .french: return "FR"
        case .german: return "DE"
        case .japanese: return "JP"
        case .chinese: return "CN"
        case .korean: return "KR"
        case .portuguese: return "BR"
        case .italian: return "IT"
        }
    }

    private static func flagEmoji(for countryCode: String) -> String {
        countryCode.uppercased().unicodeScalars.compactMap { scalar in
            guard (65 ... 90).contains(scalar.value) else { return nil }
            return UnicodeScalar(127397 + scalar.value)
        }
        .map(String.init)
        .joined()
    }
}
