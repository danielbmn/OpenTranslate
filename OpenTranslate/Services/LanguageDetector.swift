import Foundation
import NaturalLanguage

enum LanguageDetector {
    /// Detects a BCP-47 language code from transcribed text for Apple Translation source pinning.
    static func detectLanguageCode(for text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return nil }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)

        guard let dominant = recognizer.dominantLanguage,
              dominant != .undetermined else {
            return nil
        }

        guard let confidence = recognizer.languageHypotheses(withMaximum: 1)[dominant],
              confidence >= 0.45 else {
            return nil
        }

        return normalize(dominant.rawValue)
    }

    static func localeLanguage(for text: String) -> Locale.Language? {
        guard let code = detectLanguageCode(for: text) else { return nil }
        return Locale.Language(identifier: code)
    }

    private static func normalize(_ code: String) -> String {
        let lower = code.lowercased()
        if lower.hasPrefix("zh") { return "zh" }
        if lower.hasPrefix("pt") { return "pt" }
        if lower.hasPrefix("nb") || lower.hasPrefix("nn") { return "no" }
        return String(lower.prefix(2))
    }
}
