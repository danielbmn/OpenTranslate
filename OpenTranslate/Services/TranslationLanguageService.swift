import Foundation
import Translation

/// Queries Apple's Translation framework for installed vs downloadable languages.
@MainActor
enum TranslationLanguageService {
    static func pairStatus(
        from source: TargetLanguage,
        to target: TargetLanguage
    ) async -> LanguageAvailability.Status {
        await status(from: source.localeLanguage, to: target)
    }

    static func allPairStatuses(
        to target: TargetLanguage,
        sources: [TargetLanguage] = TargetLanguage.allCases
    ) async -> [TargetLanguage: LanguageAvailability.Status] {
        var result: [TargetLanguage: LanguageAvailability.Status] = [:]
        for source in sources {
            result[source] = await pairStatus(from: source, to: target)
        }
        return result
    }

    static func statuses(
        from source: Locale.Language,
        targets: [TargetLanguage] = TargetLanguage.allCases
    ) async -> [TargetLanguage: LanguageAvailability.Status] {
        let availability = LanguageAvailability()
        var result: [TargetLanguage: LanguageAvailability.Status] = [:]

        for target in targets {
            if source.maximalIdentifier == target.localeLanguage.maximalIdentifier {
                result[target] = .installed
            } else {
                result[target] = await availability.status(from: source, to: target.localeLanguage)
            }
        }

        return result
    }

    static func status(
        from source: Locale.Language,
        to target: TargetLanguage
    ) async -> LanguageAvailability.Status {
        if source.maximalIdentifier == target.localeLanguage.maximalIdentifier {
            return .installed
        }
        let availability = LanguageAvailability()
        return await availability.status(from: source, to: target.localeLanguage)
    }
}
