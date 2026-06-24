import Foundation

/// Why the translation session is being rebound or verified.
enum TranslationReconcileReason: Equatable {
    case targetLanguageChange
    case sourceLanguageChange
    case directionFlip
    case downloadComplete
    case sessionAttached
    case recordingStopped
    case stallRecovery
}
