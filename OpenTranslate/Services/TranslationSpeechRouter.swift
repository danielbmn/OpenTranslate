import AVFoundation
import Combine
import Foundation

@MainActor
final class TranslationSpeechRouter: ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var speakingRange: NSRange?

    var onUtteranceFinished: ((Int) -> Void)? {
        didSet {
            appleEngine.onUtteranceFinished = onUtteranceFinished
            mlxEngine.onUtteranceFinished = onUtteranceFinished
        }
    }

    var useSystemOnly = false

    let appleEngine = SpeechSynthesisService()
    let mlxEngine = MLXKokoroSpeechService()
    let kokoroLoader = KokoroModelLoader.shared

    private var ttsEngine: TTSEngineChoice = .stored
    private var configuredLanguage: TargetLanguage = .english
    private var cancellables = Set<AnyCancellable>()

    init() {
        wireEngineUpdates()
        syncPublishedState()
    }

    var activeEngineName: String {
        switch activeEngineKind {
        case .apple: return "System"
        case .mlx: return "Neural"
        }
    }

    func setEngineChoice(_ choice: TTSEngineChoice) {
        ttsEngine = choice
        choice.store()
        if choice == .system {
            mlxEngine.stop()
        }
    }

    func engineChoice() -> TTSEngineChoice {
        ttsEngine
    }

    @discardableResult
    func configure(for language: TargetLanguage) async -> Bool {
        configuredLanguage = language
        NeuralVoiceLog.info("configure(start) language=\(language.displayName)")

        if shouldUseMLX(for: language) {
            let mlxReady = await mlxEngine.configure(for: language, activateAudioSession: true)
            if mlxReady {
                lastConfigureError = nil
                NeuralVoiceLog.info("configure(success) MLX ready")
                return true
            }
            lastConfigureError = mlxEngine.lastConfigureError
            NeuralVoiceLog.dumpState(
                context: "configure failed",
                language: language,
                ttsEngine: ttsEngine,
                useSystemOnly: useSystemOnly,
                mlxLoaded: mlxEngine.isModelLoaded,
                lastError: lastConfigureError
            )
            objectWillChange.send()
            return false
        }

        if useSystemOnly {
            NeuralVoiceLog.info(
                "configure: skipping MLX while recording (useSystemOnly) — keeping MLX resident=\(mlxEngine.isModelLoaded)"
            )
        } else {
            mlxEngine.stop()
        }
        lastConfigureError = nil
        NeuralVoiceLog.info("configure falling back to Apple TTS")
        let appleReady = await appleEngine.configure(for: language)
        if !appleReady {
            lastConfigureError = "No system voice installed for \(language.displayName)."
            NeuralVoiceLog.warn("Apple TTS configure failed — \(lastConfigureError!)")
        }
        return appleReady
    }

    /// Loads / warms MLX Kokoro regardless of `useSystemOnly` (recording-time routing flag).
    @discardableResult
    func ensureNeuralVoiceReady(for language: TargetLanguage, activateAudioSession: Bool = true) async -> Bool {
        configuredLanguage = language
        NeuralVoiceLog.info(
            "ensureNeuralVoiceReady language=\(language.displayName) activateSession=\(activateAudioSession) useSystemOnly=\(useSystemOnly) mlxLoaded=\(mlxEngine.isModelLoaded)"
        )

        guard ttsEngine == .neural else {
            lastConfigureError = "Neural voice engine is not selected."
            NeuralVoiceLog.error(lastConfigureError!)
            return false
        }
        guard KokoroLanguageSupport.supportsNeuralVoice(language) else {
            lastConfigureError = "Neural voice is not available for this language."
            NeuralVoiceLog.error(lastConfigureError!)
            return false
        }
        guard KokoroModelLoader.validModelExists() else {
            lastConfigureError = "Neural voice model is not downloaded."
            NeuralVoiceLog.error(lastConfigureError!)
            return false
        }

        let ready = await mlxEngine.configure(for: language, activateAudioSession: activateAudioSession)
        if ready {
            lastConfigureError = nil
            NeuralVoiceLog.info("ensureNeuralVoiceReady succeeded")
        } else {
            lastConfigureError = mlxEngine.lastConfigureError
            NeuralVoiceLog.dumpState(
                context: "ensureNeuralVoiceReady failed",
                language: language,
                ttsEngine: ttsEngine,
                useSystemOnly: useSystemOnly,
                mlxLoaded: mlxEngine.isModelLoaded,
                lastError: lastConfigureError
            )
        }
        return ready
    }

    private(set) var lastConfigureError: String?

    var beforeMLXSpeak: (() async -> Void)?

    /// When true, Kokoro must not load — Whisper weights are in memory.
    var isWhisperMemoryOccupied: () -> Bool = { false }

    func speakSentences(from text: String, startingAt offset: Int, language: TargetLanguage) {
        let preview = text.prefix(60)
        NeuralVoiceLog.info(
            "speakSentences language=\(language.displayName) offset=\(offset) text=\"\(preview)…\" mlxLoaded=\(mlxEngine.isModelLoaded) useSystemOnly=\(useSystemOnly)"
        )

        if shouldUseMLX(for: language), !mlxEngine.isModelLoaded {
            NeuralVoiceLog.warn("speakSentences: MLX not loaded — preloading then retrying")
            Task { @MainActor in
                await beforeMLXSpeak?()
                await preloadNeuralVoice(for: language)
                if mlxEngine.isModelLoaded {
                    mlxEngine.speakSentences(from: text, startingAt: offset)
                } else {
                    NeuralVoiceLog.error(
                        "speakSentences: preload failed — \(mlxEngine.lastConfigureError ?? "unknown")"
                    )
                    NeuralVoiceLog.dumpState(
                        context: "speak after failed preload",
                        language: language,
                        ttsEngine: ttsEngine,
                        useSystemOnly: useSystemOnly,
                        mlxLoaded: mlxEngine.isModelLoaded,
                        lastError: mlxEngine.lastConfigureError
                    )
                }
                syncPublishedState()
            }
            return
        }

        if shouldUseMLX(for: language) {
            Task { @MainActor in
                await beforeMLXSpeak?()
                guard mlxEngine.isModelLoaded else {
                    NeuralVoiceLog.error("speakSentences: MLX not loaded after whisper handoff")
                    return
                }
                NeuralVoiceLog.info("speakSentences using MLX engine")
                mlxEngine.speakSentences(from: text, startingAt: offset)
                syncPublishedState()
            }
            return
        }

        let engine = activeEngine(for: language)
        let engineName = engine is MLXKokoroSpeechService ? "MLX" : "Apple"
        NeuralVoiceLog.info("speakSentences using \(engineName) engine")
        engine.speakSentences(from: text, startingAt: offset)
        syncPublishedState()
    }

    func stop() {
        appleEngine.stop()
        mlxEngine.stop()
        syncPublishedState()
    }

    func stopMLXAndUnload() {
        NeuralVoiceLog.info("stopMLXAndUnload")
        mlxEngine.unloadModel()
        syncPublishedState()
    }

    func handleMemoryWarning(allowUnload: Bool) {
        if isSpeaking || (mlxEngine.isModelLoaded && !allowUnload) {
            NeuralVoiceLog.warn("handleMemoryWarning — ignored (neural playback active)")
            return
        }
        guard allowUnload else {
            NeuralVoiceLog.warn("handleMemoryWarning — retaining Kokoro (neural TTS enabled)")
            return
        }
        NeuralVoiceLog.warn("handleMemoryWarning — unloading MLX Kokoro")
        mlxEngine.unloadModel()
        syncPublishedState()
    }

    var kokoroNeuralQualityPassed: Bool {
        KokoroQualityGate.isPassed
    }

    func handleRecordingStateChanged(isRecording: Bool) {
        MLXMemoryGate.apply(whisperActive: isRecording)
        appleEngine.setRecordingActive(isRecording)
        if isRecording {
            mlxEngine.stop()
        } else {
            MLXMemoryGate.apply(whisperActive: false)
        }
    }

    /// Loads Kokoro on GPU (MLX). Safe alongside Whisper when it runs on the Neural Engine.
    func preloadNeuralVoice(for language: TargetLanguage) async {
        guard ttsEngine == .neural else { return }
        guard KokoroLanguageSupport.supportsNeuralVoice(language) else { return }
        guard KokoroModelLoader.validModelExists() else { return }
        if isWhisperMemoryOccupied() {
            NeuralVoiceLog.warn("preloadNeuralVoice skipped — Whisper on GPU or compile in progress")
            return
        }
        NeuralVoiceLog.info("preloadNeuralVoice language=\(language.displayName)")
        MLXMemoryGate.prepareForKokoro()
        let ready = await mlxEngine.configure(for: language, activateAudioSession: false, skipWarmUp: true)
        if ready {
            NeuralVoiceLog.info("preloadNeuralVoice succeeded")
        } else {
            NeuralVoiceLog.error("preloadNeuralVoice failed — \(mlxEngine.lastConfigureError ?? "unknown")")
            NeuralVoiceLog.dumpState(
                context: "preload failed",
                language: language,
                ttsEngine: ttsEngine,
                useSystemOnly: useSystemOnly,
                mlxLoaded: mlxEngine.isModelLoaded,
                lastError: mlxEngine.lastConfigureError
            )
        }
    }

    var neuralVoiceIsLoaded: Bool {
        mlxEngine.isModelLoaded
    }

    private enum ActiveEngineKind {
        case apple
        case mlx
    }

    private var activeEngineKind: ActiveEngineKind {
        if mlxEngine.isSpeaking { return .mlx }
        if appleEngine.isSpeaking { return .apple }
        return shouldUseMLX(for: configuredLanguage) ? .mlx : .apple
    }

    private func shouldUseMLX(for language: TargetLanguage) -> Bool {
        !useSystemOnly
            && ttsEngine == .neural
            && KokoroLanguageSupport.supportsNeuralVoice(language)
            && KokoroModelLoader.validModelExists()
    }

    private func activeEngine(for language: TargetLanguage) -> any TranslationSpeechSynthesizing {
        if shouldUseMLX(for: language) {
            return mlxEngine
        }
        return appleEngine
    }

    private func wireEngineUpdates() {
        appleEngine.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncPublishedState()
            }
            .store(in: &cancellables)

        mlxEngine.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncPublishedState()
            }
            .store(in: &cancellables)
    }

    private func syncPublishedState() {
        if mlxEngine.isSpeaking {
            isSpeaking = true
            speakingRange = mlxEngine.speakingRange
        } else if appleEngine.isSpeaking {
            isSpeaking = true
            speakingRange = appleEngine.speakingRange
        } else {
            isSpeaking = false
            speakingRange = nil
        }
        objectWillChange.send()
    }
}
