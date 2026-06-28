import AVFoundation
import Combine
import Foundation
import KokoroSwift
import MLX
import MLXUtilsLibrary

@MainActor
final class MLXKokoroSpeechService: ObservableObject, TranslationSpeechSynthesizing {
    @Published private(set) var isSpeaking = false
    @Published private(set) var speakingRange: NSRange?

    var onUtteranceFinished: ((Int) -> Void)?

    private var kokoroEngine: KokoroTTS?
    private var voiceEmbedding: MLXArray?
    private var configuredLanguage: TargetLanguage?
    private var kokoroLanguage: Language = .enUS
    private let playback = KokoroPlayback()

    private struct QueuedSentence {
        let text: String
        let offset: Int
    }

    private var sentenceQueue: [QueuedSentence] = []
    private var isProcessingQueue = false
    private var currentSentenceOffset = 0
    private var currentSentenceLength = 0
    private var highlightTimer: Timer?
    private var playbackTime: Double = 0
    private var currentTokens: [MToken] = []
    private var currentTokenIndex = 0
    private var tokenCharOffsets: [Int] = []
    private var synthesisTask: Task<Void, Never>?
    private(set) var lastConfigureError: String?

    var isModelLoaded: Bool {
        kokoroEngine != nil && voiceEmbedding != nil
    }

    @discardableResult
    func configure(for language: TargetLanguage) async -> Bool {
        await configure(for: language, activateAudioSession: true)
    }

    @discardableResult
    func configure(for language: TargetLanguage, activateAudioSession: Bool = true, skipWarmUp: Bool = false) async -> Bool {
        lastConfigureError = nil
        NeuralVoiceLog.info("MLX configure start language=\(language.displayName) activateSession=\(activateAudioSession)")

        guard KokoroLanguageSupport.supportsNeuralVoice(language) else {
            lastConfigureError = "Neural voice is not available for this language."
            NeuralVoiceLog.error(lastConfigureError!)
            return false
        }
        KokoroModelLoader.shared.refreshInstalledState()
        guard KokoroModelLoader.validModelExists() else {
            lastConfigureError = "Neural voice model is not downloaded."
            NeuralVoiceLog.error("\(lastConfigureError!) resolvedModel=\(KokoroModelLoader.resolvedModelURL()?.path ?? "nil")")
            return false
        }

        do {
            NeuralVoiceLog.info("ensureVoiceAssets…")
            try await KokoroVoiceLoader.ensureVoiceAssets(for: language)
            NeuralVoiceLog.info("loadEngineIfNeeded…")
            try loadEngineIfNeeded(for: language, skipWarmUp: skipWarmUp)
            if activateAudioSession {
                playback.activateSession()
            }
            let ready = kokoroEngine != nil && voiceEmbedding != nil
            if ready {
                NeuralVoiceLog.info("MLX configure success engineLoaded=true")
            } else {
                lastConfigureError = "Neural voice engine failed to start."
                NeuralVoiceLog.error(lastConfigureError!)
            }
            return ready
        } catch {
            lastConfigureError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            NeuralVoiceLog.error("MLX configure exception: \(error.localizedDescription)")
            return false
        }
    }

    func speakSentences(from text: String, startingAt offset: Int) {
        guard kokoroEngine != nil, voiceEmbedding != nil else {
            NeuralVoiceLog.error(
                "speakSentences aborted — engine not loaded (engine=\(kokoroEngine != nil) voice=\(voiceEmbedding != nil))"
            )
            return
        }

        for segment in TTSSentenceSplitter.segments(in: text, baseOffset: offset) {
            sentenceQueue.append(QueuedSentence(text: segment.text, offset: segment.offset))
        }

        if !isProcessingQueue {
            processNextSentence()
        }
    }

    func stop() {
        synthesisTask?.cancel()
        synthesisTask = nil
        highlightTimer?.invalidate()
        highlightTimer = nil
        playback.stop()
        sentenceQueue.removeAll()
        isProcessingQueue = false
        isSpeaking = false
        speakingRange = nil
        currentTokens = []
        tokenCharOffsets = []
    }

    func unloadModel() {
        stop()
        guard kokoroEngine != nil || voiceEmbedding != nil else { return }
        kokoroEngine = nil
        voiceEmbedding = nil
        configuredLanguage = nil
        MLXMemoryGate.setKokoroResident(false)
        GPU.clearCache()
    }

    private func loadEngineIfNeeded(for language: TargetLanguage, skipWarmUp: Bool = false) throws {
        guard let profile = KokoroLanguageSupport.profile(for: language) else {
            throw KokoroModelError.voiceAssetMissing
        }
        guard let embedding = KokoroVoiceLoader.voiceEmbedding(for: language) else {
            NeuralVoiceLog.error(
                "voiceEmbedding missing for \(language.displayName) key=\(profile.voiceStyleKey) available=\(KokoroVoiceLoader.availableVoiceKeys().count)"
            )
            throw KokoroModelError.voiceAssetMissing
        }

        if kokoroEngine == nil {
            guard KokoroModelLoader.resolvedModelURL() != nil else {
                throw KokoroModelError.modelNotInstalled
            }
            let modelURL = try KokoroModelLoader.inferenceModelURL()
            NeuralVoiceLog.info("creating KokoroTTS modelPath=\(modelURL.path)")
            kokoroEngine = KokoroTTS(modelPath: modelURL)
            NeuralVoiceLog.info("KokoroTTS created voiceShape=\(embedding.shape)")
        }

        if configuredLanguage != language, !skipWarmUp {
            NeuralVoiceLog.info("warm-up synthesis language=\(profile.kokoroLanguage)")
            do {
                let (samples, _) = try kokoroEngine!.generateAudio(
                    voice: embedding,
                    language: profile.kokoroLanguage,
                    text: warmUpText(for: language)
                )
                NeuralVoiceLog.info("warm-up done samples=\(samples.count)")
            } catch {
                lastConfigureError = "Neural voice warm-up failed: \(error.localizedDescription)"
                NeuralVoiceLog.error(lastConfigureError!)
                throw error
            }
        }

        voiceEmbedding = embedding
        kokoroLanguage = profile.kokoroLanguage
        configuredLanguage = language
        MLXMemoryGate.setKokoroResident(true)
    }

    private func warmUpText(for language: TargetLanguage) -> String {
        switch language {
        case .english: return "Hi"
        case .spanish: return "Hola"
        case .french: return "Bonjour"
        case .italian: return "Ciao"
        case .portuguese: return "Olá"
        case .japanese: return "こんにちは"
        case .chinese: return "你好"
        default: return "Hi"
        }
    }

    private func processNextSentence() {
        guard !sentenceQueue.isEmpty else {
            isProcessingQueue = false
            isSpeaking = false
            speakingRange = nil
            return
        }

        isProcessingQueue = true
        isSpeaking = true

        let sentence = sentenceQueue.removeFirst()
        currentSentenceOffset = sentence.offset
        currentSentenceLength = (sentence.text as NSString).length

        synthesisTask = Task { @MainActor [weak self] in
            self?.synthesizeAndPlay(sentence)
        }
    }

    private func synthesizeAndPlay(_ sentence: QueuedSentence) {
        guard !Task.isCancelled else {
            finishSentence(endOffset: sentence.offset + currentSentenceLength)
            return
        }
        guard let kokoroEngine, let voiceEmbedding else {
            processNextSentence()
            return
        }

        do {
            NeuralVoiceLog.info("synthesize \"\(sentence.text.prefix(40))…\"")
            let (rawAudio, tokens) = try kokoroEngine.generateAudio(
                voice: voiceEmbedding,
                language: kokoroLanguage,
                text: sentence.text
            )
            guard !Task.isCancelled else {
                finishSentence(endOffset: sentence.offset + currentSentenceLength)
                return
            }

            let audio = rawAudio.filter(\.isFinite)
            guard !audio.isEmpty else {
                NeuralVoiceLog.error("synthesis returned empty/non-finite audio")
                finishSentence(endOffset: sentence.offset + currentSentenceLength)
                return
            }

            NeuralVoiceLog.info("playing \(audio.count) samples")
            NeuralVoiceLog.logMemorySnapshot("after synthesis")
            MLXMemoryGate.softMemoryPressure()
            prepareHighlight(tokens: tokens ?? [], sentence: sentence.text)
            let endOffset = sentence.offset + (sentence.text as NSString).length
            highlightTimer?.invalidate()
            highlightTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                self?.tickHighlight()
            }
            try playback.play(samples: audio) { [weak self] in
                Task { @MainActor in
                    self?.finishSentence(endOffset: endOffset)
                }
            }
        } catch {
            NeuralVoiceLog.error("synthesize/play failed: \(error.localizedDescription)")
            finishSentence(endOffset: sentence.offset + currentSentenceLength)
            if lastConfigureError == nil {
                lastConfigureError = error.localizedDescription
            }
        }
    }

    private func prepareHighlight(tokens: [MToken], sentence: String) {
        currentTokens = tokens
        currentTokenIndex = 0
        playbackTime = 0

        var offsets: [Int] = []
        var cursor = 0
        let nsSentence = sentence as NSString
        for token in tokens {
            offsets.append(cursor)
            let fragment = token.text + (token.whitespace.isEmpty ? "" : token.whitespace)
            let searchRange = NSRange(location: cursor, length: max(0, nsSentence.length - cursor))
            let range = nsSentence.range(of: fragment, range: searchRange)
            if range.location != NSNotFound {
                cursor = range.location + range.length
            } else {
                cursor += (fragment as NSString).length
            }
        }
        tokenCharOffsets = offsets
    }

    private func tickHighlight() {
        playbackTime += 0.1
        guard currentTokenIndex < currentTokens.count else { return }

        let token = currentTokens[currentTokenIndex]
        if let start = token.start_ts, start <= playbackTime, speakingRange == nil {
            let localOffset = tokenCharOffsets[currentTokenIndex]
            speakingRange = NSRange(location: currentSentenceOffset + localOffset, length: (token.text as NSString).length)
        }

        if let end = token.end_ts, playbackTime >= end {
            currentTokenIndex += 1
            speakingRange = nil
            if currentTokenIndex < currentTokens.count {
                let next = currentTokens[currentTokenIndex]
                let localOffset = tokenCharOffsets[currentTokenIndex]
                speakingRange = NSRange(location: currentSentenceOffset + localOffset, length: (next.text as NSString).length)
            }
        }
    }

    private func finishSentence(endOffset: Int) {
        highlightTimer?.invalidate()
        highlightTimer = nil
        speakingRange = nil
        onUtteranceFinished?(endOffset)
        processNextSentence()
    }
}
