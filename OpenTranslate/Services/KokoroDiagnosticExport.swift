import Foundation

enum KokoroDiagnosticExport {
    static let reportFileName = "kokoro-diagnostic.txt"
    static let jsonFileName = "kokoro-diagnostic.json"

    static var shareReportURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(reportFileName)
    }

    static var shareJSONURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(jsonFileName)
    }

    @discardableResult
    static func write(report: KokoroTestReport) throws -> URL {
        let text = formattedText(report: report)
        let json = try JSONEncoder.pretty.encode(report.exportPayload)

        let textURL = shareReportURL
        let jsonURL = shareJSONURL
        try text.write(to: textURL, atomically: true, encoding: .utf8)
        try json.write(to: jsonURL, options: .atomic)
        return textURL
    }

    static func formattedText(report: KokoroTestReport) -> String {
        var lines: [String] = []
        lines.append("OpenTranslate Kokoro Diagnostic")
        lines.append("Generated: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("")
        lines.append("VERDICT: \(report.diagnosis)")
        lines.append("")
        lines.append("Summary: \(report.summary)")
        lines.append("Phrase: \(report.phrase)")
        lines.append("Looks like speech: \(report.looksLikeSpeech)")
        lines.append("")

        lines.append("Audio")
        lines.append("  samples: \(report.sampleCount)")
        lines.append("  duration: \(String(format: "%.3f", report.durationSeconds))s")
        lines.append("  peak: \(String(format: "%.4f", report.peak))")
        lines.append("  RMS: \(String(format: "%.4f", report.rms))")
        lines.append("  ZCR: \(String(format: "%.4f", report.zeroCrossingRate)) (raw \(String(format: "%.4f", report.rawZeroCrossingRate)))")
        lines.append("  non-zero: \(String(format: "%.1f%%", report.nonZeroFraction * 100))")
        if let preview = report.samplePreview {
            lines.append("  first samples: \(preview)")
        }
        lines.append("")

        lines.append("Model")
        if let path = report.modelPath { lines.append("  path: \(path)") }
        if let bytes = report.modelBytes {
            lines.append("  size: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
        }
        if let hash = report.modelHashPrefix {
            lines.append("  SHA256 prefix: \(hash)…")
        }
        if let valid = report.modelHashValid {
            lines.append("  hash valid: \(valid)")
        }
        lines.append("")

        lines.append("Voice / G2P")
        if let shape = report.voiceShape { lines.append("  embedding shape: \(shape)") }
        if let stats = report.voiceStats { lines.append("  embedding stats: \(stats)") }
        if let voices = report.availableVoices {
            lines.append("  voices.npz keys: \(voices.joined(separator: ", "))")
        }
        if let phonemes = report.phonemes { lines.append("  Misaki phonemes: \(phonemes)") }
        if let words = report.engineWordText { lines.append("  engine words: \(words)") }
        if let engine = report.enginePhonemes { lines.append("  engine phonemes: \(engine)") }
        lines.append("")

        lines.append("Environment")
        for check in report.environmentChecks {
            lines.append("  [\(check.ok ? "OK" : "FAIL")] \(check.label): \(check.detail)")
        }
        lines.append("")

        lines.append("Packages")
        for (name, version) in report.packageVersions.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(name): \(version)")
        }
        lines.append("")

        lines.append("Steps")
        for (index, step) in report.steps.enumerated() {
            lines.append("  \(index + 1). \(step)")
        }

        if let wav = report.wavURL {
            lines.append("")
            lines.append("WAV: \(wav.path)")
        }

        lines.append("")
        lines.append("Next: Run KokoroTestApp on the same iPhone (Scripts/kokoro-testapp-baseline.sh).")
        lines.append("  TestApp speech + OpenTranslate static → integration bug")
        lines.append("  Both static → model / MLX / device issue")

        return lines.joined(separator: "\n")
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

struct KokoroExportPayload: Codable {
    let generatedAt: Date
    let phrase: String
    let diagnosis: String
    let summary: String
    let looksLikeSpeech: Bool
    let sampleCount: Int
    let durationSeconds: Double
    let peak: Float
    let rms: Float
    let zeroCrossingRate: Float
    let rawZeroCrossingRate: Float
    let nonZeroFraction: Float
    let samplePreview: String?
    let modelPath: String?
    let modelBytes: Int64?
    let modelHashPrefix: String?
    let modelHashValid: Bool?
    let voiceShape: String?
    let voiceStats: String?
    let availableVoices: [String]?
    let phonemes: String?
    let engineWordText: String?
    let enginePhonemes: String?
    let environmentChecks: [KokoroEnvironmentPayload]
    let packageVersions: [String: String]
    let steps: [String]
    let wavPath: String?
    let failureReason: String?
}

struct KokoroEnvironmentPayload: Codable {
    let label: String
    let ok: Bool
    let detail: String
}

extension KokoroTestReport {
    fileprivate var exportPayload: KokoroExportPayload {
        KokoroExportPayload(
            generatedAt: Date(),
            phrase: phrase,
            diagnosis: diagnosis,
            summary: summary,
            looksLikeSpeech: looksLikeSpeech,
            sampleCount: sampleCount,
            durationSeconds: durationSeconds,
            peak: peak,
            rms: rms,
            zeroCrossingRate: zeroCrossingRate,
            rawZeroCrossingRate: rawZeroCrossingRate,
            nonZeroFraction: nonZeroFraction,
            samplePreview: samplePreview,
            modelPath: modelPath,
            modelBytes: modelBytes,
            modelHashPrefix: modelHashPrefix,
            modelHashValid: modelHashValid,
            voiceShape: voiceShape,
            voiceStats: voiceStats,
            availableVoices: availableVoices,
            phonemes: phonemes,
            engineWordText: engineWordText,
            enginePhonemes: enginePhonemes,
            environmentChecks: environmentChecks.map {
                KokoroEnvironmentPayload(label: $0.label, ok: $0.ok, detail: $0.detail)
            },
            packageVersions: packageVersions,
            steps: steps,
            wavPath: wavURL?.path,
            failureReason: failureReason
        )
    }
}
