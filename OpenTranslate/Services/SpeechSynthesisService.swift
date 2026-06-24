import AVFoundation
import Combine
import Foundation

@MainActor
final class SpeechSynthesisService: NSObject, ObservableObject, TranslationSpeechSynthesizing {
    @Published private(set) var isSpeaking = false
    @Published private(set) var speakingRange: NSRange?

    var onUtteranceFinished: ((Int) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var voice: AVSpeechSynthesisVoice?
    private var isRecordingActive = false
    private var utteranceOffsets: [ObjectIdentifier: Int] = [:]
    private var utteranceEndOffsets: [ObjectIdentifier: Int] = [:]
    private var pendingUtteranceCount = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    @discardableResult
    func configure(for language: TargetLanguage) async -> Bool {
        configure(languageCandidates: language.speechSynthesisLanguageCandidates)
    }

    @discardableResult
    func configure(languageCandidates: [String]) -> Bool {
        guard let best = Self.bestVoice(for: languageCandidates) else {
            voice = nil
            return false
        }
        voice = best
        activateAudioSession()
        return true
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
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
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

    func setRecordingActive(_ active: Bool) {
        isRecordingActive = active
        activateAudioSession()
    }

    private static func bestVoice(for languageCandidates: [String]) -> AVSpeechSynthesisVoice? {
        let matching = AVSpeechSynthesisVoice.speechVoices().filter { voice in
            languageCandidates.contains { candidate in
                voice.language == candidate || voice.language.hasPrefix(candidate + "-")
            }
        }

        let premium = matching.filter { $0.quality == .premium }
        if let best = premium.max(by: { voiceRank($0) < voiceRank($1) }) {
            return best
        }

        let enhanced = matching.filter { $0.quality == .enhanced }
        if let best = enhanced.max(by: { voiceRank($0) < voiceRank($1) }) {
            return best
        }

        return nil
    }

    private static func voiceRank(_ voice: AVSpeechSynthesisVoice) -> Int {
        var rank = qualityRank(voice.quality)
        if voice.identifier.localizedCaseInsensitiveContains("premium") {
            rank += 4
        }
        return rank
    }

    private static func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        if isRecordingActive {
            try? session.setCategory(
                .playAndRecord,
                mode: .spokenAudio,
                options: [.mixWithOthers, .duckOthers, .defaultToSpeaker]
            )
        } else {
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        }
        try? session.setActive(true)
    }

    private func utteranceDidFinish(utteranceID: ObjectIdentifier) {
        if let endOffset = utteranceEndOffsets.removeValue(forKey: utteranceID) {
            onUtteranceFinished?(endOffset)
        }
        utteranceOffsets.removeValue(forKey: utteranceID)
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
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.utteranceDidFinish(utteranceID: utteranceID)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let utteranceID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.utteranceDidFinish(utteranceID: utteranceID)
        }
    }
}
