import Foundation
import KokoroSwift
import MLXUtilsLibrary

struct KokoroTestReport: Equatable {
    let phrase: String
    let steps: [String]
    let sampleCount: Int
    let durationSeconds: Double
    let peak: Float
    let rms: Float
    let nonZeroFraction: Float
    let zeroCrossingRate: Float
    let rawZeroCrossingRate: Float
    let wavURL: URL?
    let playbackStarted: Bool
    let modelPath: String?
    let modelBytes: Int64?
    let modelHashPrefix: String?
    let modelHashValid: Bool?
    let phonemes: String?
    let engineWordText: String?
    let enginePhonemes: String?
    let voiceShape: String?
    let voiceStats: String?
    let availableVoices: [String]?
    let samplePreview: String?
    let environmentChecks: [KokoroEnvironmentCheck.Result]
    let packageVersions: [String: String]
    let diagnosis: String
    let failureReason: String?

    var summary: String {
        if let failureReason, sampleCount == 0 {
            return failureReason
        }
        var parts = [
            String(
                format: "%d samples · %.2fs · peak %.3f · RMS %.4f · ZCR %.3f",
                sampleCount,
                durationSeconds,
                peak,
                rms,
                zeroCrossingRate
            ),
        ]
        if rawZeroCrossingRate != zeroCrossingRate {
            parts.append(String(format: "raw ZCR %.3f", rawZeroCrossingRate))
        }
        if let failureReason {
            parts.append(failureReason)
        }
        return parts.joined(separator: " · ")
    }

    var detailLines: [String] {
        var lines: [String] = [diagnosis]
        if let hash = modelHashPrefix, let valid = modelHashValid {
            lines.append("Model SHA256 \(hash)… \(valid ? "✓" : "✗ mismatch")")
        }
        if let stats = voiceStats {
            lines.append("Voice stats: \(stats)")
        }
        if let preview = samplePreview {
            lines.append("First samples: \(preview)")
        }
        if let phonemes, let engine = enginePhonemes {
            let match = KokoroEnvironmentCheck.normalizedPhonemes(phonemes)
                == KokoroEnvironmentCheck.normalizedPhonemes(engine)
            lines.append("Phonemes match engine: \(match)")
        }
        for check in environmentChecks where !check.ok {
            lines.append("\(check.label): \(check.detail)")
        }
        return lines
    }

    var looksLikeSpeech: Bool {
        sampleCount > 1_000
            && peak > 0.02
            && rms > 0.002
            && nonZeroFraction > 0.2
            && zeroCrossingRate < 0.22
    }

    static func failure(
        phrase: String,
        steps: [String],
        reason: String,
        modelPath: String? = nil,
        modelBytes: Int64? = nil,
        environmentChecks: [KokoroEnvironmentCheck.Result] = KokoroEnvironmentCheck.runAll()
    ) -> KokoroTestReport {
        let stub = KokoroTestReport(
            phrase: phrase,
            steps: steps,
            sampleCount: 0,
            durationSeconds: 0,
            peak: 0,
            rms: 0,
            nonZeroFraction: 0,
            zeroCrossingRate: 0,
            rawZeroCrossingRate: 0,
            wavURL: nil,
            playbackStarted: false,
            modelPath: modelPath,
            modelBytes: modelBytes,
            modelHashPrefix: nil,
            modelHashValid: nil,
            phonemes: nil,
            engineWordText: nil,
            enginePhonemes: nil,
            voiceShape: nil,
            voiceStats: nil,
            availableVoices: nil,
            samplePreview: nil,
            environmentChecks: environmentChecks,
            packageVersions: KokoroEnvironmentCheck.packageVersions,
            diagnosis: reason,
            failureReason: reason
        )
        return stub
    }
}

/// Standalone Kokoro test runner — not coupled to translation TTS or Whisper.
@MainActor
final class KokoroTestHarness: ObservableObject {
    static let shared = KokoroTestHarness()

    static let defaultPhrase = "Hello. This is a Kokoro voice test."
    static let baselinePhrase = "Hello world"
    static let wavFileName = "last-test.wav"

    @Published private(set) var isRunning = false
    @Published private(set) var report: KokoroTestReport?
    @Published private(set) var lastSamples: [Float] = []
    @Published private(set) var shareWAVURL: URL?
    @Published private(set) var shareReportURL: URL?

    private let playback = KokoroPlayback()

    private init() {}

    static var wavOutputURL: URL {
        KokoroModelLoader.modelDirectory.appendingPathComponent(wavFileName)
    }

    static var shareOutputURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("kokoro-share.wav")
    }

    func run(playAudio: Bool, forcePlay: Bool = false, phrase: String = defaultPhrase) async {
        isRunning = true
        defer { isRunning = false }

        var steps: [String] = []
        let environment = KokoroEnvironmentCheck.runAll()
        let testPhrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultPhrase
            : phrase

        func step(_ message: String) {
            steps.append(message)
        }

        step("Test started (\(testPhrase)).")

        for check in environment {
            step("[\(check.ok ? "OK" : "FAIL")] \(check.label): \(check.detail)")
        }

        KokoroModelLoader.shared.refreshInstalledState()
        _ = KokoroModelLoader.consolidateExistingInstall()

        guard let storageURL = KokoroModelLoader.resolvedModelURL() else {
            let info = KokoroModelLoader.modelIntegrityInfo()
            step(info.validationMessage ?? "No model file on disk.")
            let failed = KokoroTestReport.failure(
                phrase: testPhrase,
                steps: steps,
                reason: "Neural model not found. Download it first.",
                modelPath: info.resolvedPath,
                environmentChecks: environment
            )
            report = failed
            try? KokoroDiagnosticExport.write(report: failed)
            shareReportURL = KokoroDiagnosticExport.shareReportURL
            return
        }

        let modelBytes = KokoroModelLoader.fileByteCount(at: storageURL) ?? 0
        let modelSizeLabel = ByteCountFormatter.string(fromByteCount: modelBytes, countStyle: .file)
        step("Model OK (\(modelSizeLabel)): \(storageURL.lastPathComponent)")

        let integrity = await KokoroModelLoader.verifiedIntegrityInfo()
        if let prefix = integrity.hashPrefix {
            step("Model SHA256 \(prefix)… \(integrity.hashValid == true ? "valid" : "mismatch")")
        }

        let inferenceURL: URL
        do {
            inferenceURL = try KokoroModelLoader.inferenceModelURL()
            step("Inference copy: \(inferenceURL.path)")
        } catch {
            step("Inference copy failed: \(error.localizedDescription)")
            let failed = KokoroTestReport.failure(
                phrase: testPhrase,
                steps: steps,
                reason: error.localizedDescription,
                modelPath: storageURL.path,
                modelBytes: modelBytes,
                environmentChecks: environment
            )
            report = failed
            try? KokoroDiagnosticExport.write(report: failed)
            shareReportURL = KokoroDiagnosticExport.shareReportURL
            return
        }

        guard let voiceURL = Bundle.main.url(forResource: "voices", withExtension: "npz") else {
            step("voices.npz missing from app bundle.")
            let failed = KokoroTestReport.failure(
                phrase: testPhrase,
                steps: steps,
                reason: "voices.npz is missing from the app bundle.",
                modelPath: storageURL.path,
                modelBytes: modelBytes,
                environmentChecks: environment
            )
            report = failed
            try? KokoroDiagnosticExport.write(report: failed)
            shareReportURL = KokoroDiagnosticExport.shareReportURL
            return
        }
        step("voices.npz found.")

        let voices = NpyzReader.read(fileFromPath: voiceURL) ?? [:]
        let voiceKeys = voices.keys.sorted()
        step("Available voices: \(voiceKeys.joined(separator: ", "))")

        guard let embedding = voices[KokoroVoice.defaultStyleKey] else {
            step("\(KokoroVoice.defaultStyleKey) missing from voices.npz.")
            let failed = KokoroTestReport.failure(
                phrase: testPhrase,
                steps: steps,
                reason: "\(KokoroVoice.defaultStyleKey) voice style missing from voices.npz.",
                modelPath: storageURL.path,
                modelBytes: modelBytes,
                environmentChecks: environment
            )
            report = failed
            try? KokoroDiagnosticExport.write(report: failed)
            shareReportURL = KokoroDiagnosticExport.shareReportURL
            return
        }

        let voiceShape = embedding.shape.map(String.init).joined(separator: "×")
        let voiceStats = KokoroEnvironmentCheck.voiceEmbeddingStats(embedding)
        step("Voice embedding shape: (\(voiceShape))")
        step("Voice stats: \(voiceStats)")

        step("Voice style: \(KokoroVoice.defaultStyleKey)")

        var phonemes = ""

        // KokoroTestApp does not touch MLX memory before synthesis.
        step("MLX memory: TestApp-aligned (no Memory overrides before synthesis).")

        do {
            let engine = KokoroTTS(modelPath: inferenceURL)
            step("KokoroTTS engine loaded.")

            // kokoro-ios README: quality on Release builds after warm-up / first MLX run.
            let warmup = try engine.generateAudio(
                voice: embedding,
                language: KokoroVoice.defaultLanguage,
                text: "Hi"
            )
            let warmupStats = KokoroAudioMetrics.analyze(
                samples: warmup.0,
                sampleRate: KokoroTTS.Constants.samplingRate
            )
            step(
                String(
                    format: "Warm-up pass: %d samples, ZCR %.3f (discarded).",
                    warmup.0.count,
                    warmupStats.zeroCrossingRate
                )
            )

            let (rawAudio, tokenArray) = try engine.generateAudio(
                voice: embedding,
                language: KokoroVoice.defaultLanguage,
                text: testPhrase
            )
            step("Measured pass (post warm-up).")

            let engineWordText: String?
            let enginePhonemes: String?
            if let tokenArray, !tokenArray.isEmpty {
                engineWordText = tokenArray.map(\.text).joined()
                enginePhonemes = tokenArray
                    .map { $0.phonemes ?? "" }
                    .joined()
                phonemes = enginePhonemes ?? ""
                step("Engine words (\(tokenArray.count)): \(engineWordText!)")
                step("Engine phonemes: \(enginePhonemes!)")
            } else {
                engineWordText = nil
                enginePhonemes = nil
                step("Engine returned no alignment tokens.")
            }

            guard !rawAudio.isEmpty else {
                step("Synthesis returned zero samples.")
                let failed = KokoroTestReport.failure(
                    phrase: testPhrase,
                    steps: steps,
                    reason: "Synthesis produced no audio.",
                    modelPath: storageURL.path,
                    modelBytes: modelBytes,
                    environmentChecks: environment
                )
                report = failed
                try? KokoroDiagnosticExport.write(report: failed)
                shareReportURL = KokoroDiagnosticExport.shareReportURL
                return
            }

            step("Synthesized \(rawAudio.count) samples.")
            step("First samples: \(KokoroEnvironmentCheck.samplePreview(rawAudio))")

            let sampleRate = KokoroTTS.Constants.samplingRate
            let rawStats = KokoroAudioMetrics.analyze(samples: rawAudio, sampleRate: sampleRate)
            let prepared = KokoroAudioMetrics.preparedSamples(from: rawAudio)
            let stats = KokoroAudioMetrics.analyze(samples: prepared, sampleRate: sampleRate)
            step(
                String(
                    format: "Stats — peak %.3f, RMS %.4f, ZCR %.3f (raw %.3f).",
                    stats.peak,
                    stats.rms,
                    stats.zeroCrossingRate,
                    rawStats.zeroCrossingRate
                )
            )

            let wavURL = Self.wavOutputURL
            var savedWAVURL: URL?
            do {
                try KokoroWAVWriter.write(samples: rawAudio, sampleRate: sampleRate, to: wavURL)
                let wavBytes = KokoroModelLoader.fileByteCount(at: wavURL) ?? 0
                step("WAV saved (\(wavBytes) bytes): \(wavURL.lastPathComponent)")

                let shareURL = Self.shareOutputURL
                try? FileManager.default.removeItem(at: shareURL)
                try FileManager.default.copyItem(at: wavURL, to: shareURL)
                savedWAVURL = shareURL
                shareWAVURL = shareURL
                step("Share copy ready: \(shareURL.lastPathComponent)")
            } catch {
                step("WAV save failed: \(error.localizedDescription)")
                shareWAVURL = nil
            }

            lastSamples = rawAudio

            var qualityNote: String?
            if stats.peak < 0.001 {
                qualityNote = "Peak near zero — likely silence."
            } else if stats.zeroCrossingRate >= 0.22 {
                qualityNote = "High zero-crossing rate — static, not speech."
            }
            var playbackStarted = false
            if playAudio {
                if stats.zeroCrossingRate < 0.22 || forcePlay {
                    do {
                        try playback.play(samples: rawAudio) { }
                        playbackStarted = true
                        step(forcePlay && stats.zeroCrossingRate >= 0.22
                            ? "Playback started (forced)."
                            : "Playback started.")
                    } catch {
                        step("Playback failed: \(error.localizedDescription)")
                    }
                } else {
                    step("Playback skipped — failed quality gate (tap Play anyway).")
                }
            } else {
                step("Playback skipped (synthesize-only).")
            }

            let diagnosis = KokoroEnvironmentCheck.diagnosis(
                sampleCount: prepared.count,
                peak: stats.peak,
                zeroCrossingRate: stats.zeroCrossingRate,
                phonemes: phonemes,
                enginePhonemes: enginePhonemes,
                environment: environment,
                modelHashValid: integrity.hashValid
            )

            let finished = KokoroTestReport(
                phrase: testPhrase,
                steps: steps,
                sampleCount: prepared.count,
                durationSeconds: stats.duration,
                peak: stats.peak,
                rms: stats.rms,
                nonZeroFraction: stats.nonZeroFraction,
                zeroCrossingRate: stats.zeroCrossingRate,
                rawZeroCrossingRate: rawStats.zeroCrossingRate,
                wavURL: savedWAVURL ?? (FileManager.default.fileExists(atPath: wavURL.path) ? wavURL : nil),
                playbackStarted: playbackStarted,
                modelPath: storageURL.path,
                modelBytes: modelBytes,
                modelHashPrefix: integrity.hashPrefix,
                modelHashValid: integrity.hashValid,
                phonemes: phonemes,
                engineWordText: engineWordText,
                enginePhonemes: enginePhonemes,
                voiceShape: "(\(voiceShape))",
                voiceStats: voiceStats,
                availableVoices: voiceKeys,
                samplePreview: KokoroEnvironmentCheck.samplePreview(rawAudio),
                environmentChecks: environment,
                packageVersions: KokoroEnvironmentCheck.packageVersions,
                diagnosis: diagnosis,
                failureReason: qualityNote
            )
            report = finished
            KokoroQualityGate.update(from: finished)
            step(finished.looksLikeSpeech ? "Quality gate: passed." : "Quality gate: failed.")
            step("Diagnosis: \(finished.diagnosis)")
            try? KokoroDiagnosticExport.write(report: finished)
            shareReportURL = KokoroDiagnosticExport.shareReportURL
        } catch {
            step("Synthesis error: \(error.localizedDescription)")
            let failed = KokoroTestReport.failure(
                phrase: testPhrase,
                steps: steps,
                reason: error.localizedDescription,
                modelPath: storageURL.path,
                modelBytes: modelBytes,
                environmentChecks: environment
            )
            report = failed
            try? KokoroDiagnosticExport.write(report: failed)
            shareReportURL = KokoroDiagnosticExport.shareReportURL
        }
    }

    func runBaseline(playAudio: Bool) async {
        await run(playAudio: playAudio, phrase: Self.baselinePhrase)
    }

    func playLastSampleAnyway() {
        guard !lastSamples.isEmpty else { return }
        try? playback.play(samples: lastSamples) { }
    }
}
