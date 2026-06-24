import Combine
import Foundation

@MainActor
protocol TranslationSpeechSynthesizing: AnyObject, ObservableObject {
    var isSpeaking: Bool { get }
    var speakingRange: NSRange? { get }
    var onUtteranceFinished: ((Int) -> Void)? { get set }

    @discardableResult
    func configure(for language: TargetLanguage) async -> Bool
    func speakSentences(from text: String, startingAt offset: Int)
    func stop()
}
