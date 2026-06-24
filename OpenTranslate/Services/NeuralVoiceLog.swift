import Foundation
import MLX
import os

/// Console diagnostics for neural TTS — filter Xcode / device logs with `NeuralVoice`.
enum NeuralVoiceLog {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.opentranslate.app",
        category: "NeuralVoice"
    )

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        print("[NeuralVoice] \(message)")
    }

    static func warn(_ message: String) {
        logger.warning("\(message, privacy: .public)")
        print("[NeuralVoice] ⚠️ \(message)")
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        print("[NeuralVoice] ❌ \(message)")
    }

    static func logMemorySnapshot(_ label: String) {
        let activeMB = GPU.activeMemory / (1024 * 1024)
        let cacheMB = GPU.cacheMemory / (1024 * 1024)
        let peakMB = GPU.peakMemory / (1024 * 1024)
        info("MLX memory [\(label)] active=\(activeMB)MB cache=\(cacheMB)MB peak=\(peakMB)MB")
    }

    static func audioSession(_ operation: String, error: Error?) {
        if let error {
            warn("AVAudioSession \(operation) failed: \(error.localizedDescription)")
        } else {
            info("AVAudioSession \(operation) OK")
        }
    }

    @MainActor
    static func dumpState(
        context: String,
        language: TargetLanguage,
        ttsEngine: TTSEngineChoice,
        useSystemOnly: Bool,
        mlxLoaded: Bool,
        lastError: String?
    ) {
        let modelPath = KokoroModelLoader.resolvedModelURL()?.path ?? "nil"
        let modelInstalled = KokoroModelLoader.validModelExists()
        let voiceReadiness = KokoroVoiceLoader.voiceReadiness(for: language)
        let voiceKey = KokoroLanguageSupport.profile(for: language)?.voiceStyleKey ?? "nil"
        let voiceCount = KokoroVoiceLoader.availableVoiceKeys().count
        let voicesURL = KokoroVoiceLoader.resolvedVoicesURL()?.lastPathComponent ?? "nil"
        let memoryMB = GPU.memoryLimit / (1024 * 1024)
        let cacheMB = GPU.cacheLimit / (1024 * 1024)
        let kokoroResident = MLXMemoryGate.isKokoroResident

        info(
            """
            ── \(context) ──
            language=\(language.displayName) engine=\(ttsEngine.rawValue) useSystemOnly=\(useSystemOnly)
            modelInstalled=\(modelInstalled) modelPath=\(modelPath)
            voiceKey=\(voiceKey) voiceReadiness=\(voiceReadiness.settingsLabel) voiceCount=\(voiceCount) voicesFile=\(voicesURL)
            mlxEngineLoaded=\(mlxLoaded) kokoroResident=\(kokoroResident) mlxLimit=\(memoryMB)MB cache=\(cacheMB)MB
            mlxActive=\(GPU.activeMemory / (1024 * 1024))MB mlxPeak=\(GPU.peakMemory / (1024 * 1024))MB
            lastError=\(lastError ?? "none")
            """
        )
    }
}
