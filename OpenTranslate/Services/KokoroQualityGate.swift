import Foundation

/// Tracks whether the last Kokoro test produced speech-quality audio (ZCR gate).
enum KokoroQualityGate {
    private static let passedKey = "kokoroNeuralQualityPassed"

    static var isPassed: Bool {
        UserDefaults.standard.bool(forKey: passedKey)
    }

    static func update(from report: KokoroTestReport) {
        let passed = report.looksLikeSpeech && report.failureReason == nil
        UserDefaults.standard.set(passed, forKey: passedKey)
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: passedKey)
    }
}
