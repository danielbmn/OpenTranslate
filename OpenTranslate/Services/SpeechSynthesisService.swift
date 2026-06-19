import AVFoundation
import Combine
import Foundation
import NaturalLanguage

private enum TTSSentenceSplitter {
    struct Segment {
        let text: String
        let offset: Int
    }

    static func segments(in text: String, baseOffset: Int) -> [Segment] {
        guard !text.isEmpty else { return [] }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var segments: [Segment] = []

        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { tokenRange, _ in
            let sentence = String(text[tokenRange])
            let nsRange = NSRange(tokenRange, in: text)
            segments.append(Segment(text: sentence, offset: baseOffset + nsRange.location))
            return true
        }

        if segments.isEmpty {
            segments.append(Segment(text: text, offset: baseOffset))
        }
        return segments
    }
}

@MainActor
final class SpeechSynthesisService: NSObject, ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var speakingRange: NSRange?

    var onUtteranceFinished: ((Int) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var voice: AVSpeechSynthesisVoice?
    private var utteranceOffsets: [ObjectIdentifier: Int] = [:]
    private var utteranceEndOffsets: [ObjectIdentifier: Int] = [:]
    private var pendingUtteranceCount = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    @discardableResult
    func configure(languageCandidates: [String]) -> Bool {
        for code in languageCandidates {
            if let voice = AVSpeechSynthesisVoice(language: code) {
                self.voice = voice
                activateAudioSession()
                return true
            }
        }
        if let fallback = AVSpeechSynthesisVoice(language: "en-US") {
            voice = fallback
            activateAudioSession()
            return true
        }
        return false
    }

    func speakSentences(from text: String, startingAt offset: Int) {
        for segment in TTSSentenceSplitter.segments(in: text, baseOffset: offset) {
            speak(text: segment.text, atOffset: segment.offset)
        }
    }

    func speak(text: String, atOffset: Int) {
        guard let voice, !text.isEmpty else { return }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        let id = ObjectIdentifier(utterance)
        utteranceOffsets[id] = atOffset
        utteranceEndOffsets[id] = atOffset + (text as NSString).length
        pendingUtteranceCount += 1
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        utteranceOffsets.removeAll()
        utteranceEndOffsets.removeAll()
        pendingUtteranceCount = 0
        isSpeaking = false
        speakingRange = nil
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers, .defaultToSpeaker])
        try? session.setActive(true)
    }

    private func utteranceDidFinish(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        if let endOffset = utteranceEndOffsets.removeValue(forKey: id) {
            onUtteranceFinished?(endOffset)
        }
        utteranceOffsets.removeValue(forKey: id)
        pendingUtteranceCount = max(0, pendingUtteranceCount - 1)
        if pendingUtteranceCount == 0, !synthesizer.isSpeaking {
            isSpeaking = false
            speakingRange = nil
        }
    }
}

extension SpeechSynthesisService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let offset = utteranceOffsets[utteranceID] ?? 0
            speakingRange = NSRange(location: offset + characterRange.location, length: characterRange.length)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.utteranceDidFinish(utterance)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.utteranceDidFinish(utterance)
        }
    }
}
