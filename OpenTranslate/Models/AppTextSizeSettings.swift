import SwiftUI

/// Discrete transcript text sizes, similar to iPhone Settings text size steps.
enum AppTextSizeStep: Int, CaseIterable, Identifiable {
    case extraSmall = 0
    case small
    case mediumSmall
    case medium
    case mediumLarge
    case large
    case extraLarge

    static let defaultStep: AppTextSizeStep = .medium
    static let storageKey = "transcriptTextSizeStep"

    var id: Int { rawValue }

    var bodyPointSize: CGFloat {
        switch self {
        case .extraSmall: return 14
        case .small: return 15
        case .mediumSmall: return 16
        case .medium: return 17
        case .mediumLarge: return 19
        case .large: return 21
        case .extraLarge: return 23
        }
    }

    var emptyTitlePointSize: CGFloat { bodyPointSize + 2 }
    var emptyMessagePointSize: CGFloat { max(13, bodyPointSize - 2) }

    var bodyFont: Font { .system(size: bodyPointSize) }
    var emptyTitleFont: Font { .system(size: emptyTitlePointSize, weight: .semibold) }
    var emptyMessageFont: Font { .system(size: emptyMessagePointSize) }

    static func stored() -> AppTextSizeStep {
        let raw = UserDefaults.standard.integer(forKey: storageKey)
        return AppTextSizeStep(rawValue: raw) ?? .defaultStep
    }

    func store() {
        UserDefaults.standard.set(rawValue, forKey: Self.storageKey)
    }
}
