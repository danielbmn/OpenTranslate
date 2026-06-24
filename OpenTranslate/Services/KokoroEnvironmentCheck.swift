import Foundation
import UIKit
import KokoroSwift
import MLX
import MLXUtilsLibrary

enum KokoroEnvironmentCheck {
    struct Result: Equatable {
        let label: String
        let ok: Bool
        let detail: String
    }

    static func runAll() -> [Result] {
        [
            deviceInfo(),
            misakiResources(),
            kokoroConfigBundle(),
            voicesAsset(),
            mlxMemory(),
        ]
    }

    static func deviceInfo() -> Result {
        let device = UIDevice.current
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        return Result(
            label: "App / device",
            ok: true,
            detail: "\(device.model) · iOS \(version) · OpenTranslate \(short) (\(build))"
        )
    }

    static func kokoroConfigBundle() -> Result {
        if let url = Bundle.main.url(forResource: "KokoroSwift_KokoroSwift", withExtension: "bundle"),
           let bundle = Bundle(url: url),
           bundle.url(forResource: "config", withExtension: "json", subdirectory: "KokoroData") != nil {
            return Result(
                label: "Kokoro config",
                ok: true,
                detail: "config.json in \(bundle.bundlePath)"
            )
        }
        return Result(
            label: "Kokoro config",
            ok: false,
            detail: "KokoroSwift_KokoroSwift.bundle or config.json missing"
        )
    }

    static func misakiResources() -> Result {
        if let bundle = misakiResourceBundle() {
            if bundle.url(forResource: "us_gold", withExtension: "json", subdirectory: "MisakiData") != nil {
                return Result(
                    label: "Misaki G2P lexicon",
                    ok: true,
                    detail: "us_gold in \(bundle.bundlePath)"
                )
            }
            return Result(
                label: "Misaki G2P lexicon",
                ok: true,
                detail: "MisakiSwift_MisakiSwift.bundle present — verify G2P at synthesis"
            )
        }
        return Result(
            label: "Misaki G2P lexicon",
            ok: false,
            detail: "MisakiSwift_MisakiSwift.bundle missing"
        )
    }

    private static func misakiResourceBundle() -> Bundle? {
        if let url = Bundle.main.url(forResource: "MisakiSwift_MisakiSwift", withExtension: "bundle") {
            return Bundle(url: url)
        }
        return Bundle.allBundles.first { $0.bundlePath.hasSuffix("MisakiSwift_MisakiSwift.bundle") }
    }

    static func voicesAsset() -> Result {
        let keys = KokoroVoiceLoader.availableVoiceKeys()
        let hasDefault = keys.contains(KokoroVoice.defaultStyleKey)
        let multilingual = KokoroVoiceLoader.bundledHasMultilingualVoices()
        let url = KokoroVoiceLoader.resolvedVoicesURL()
        let size = url.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber }?.int64Value ?? 0
        let sizeLabel = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)

        return Result(
            label: "voices.npz",
            ok: hasDefault && !keys.isEmpty,
            detail: "\(sizeLabel) · \(keys.count) voices · multilingual: \(multilingual ? "yes" : "download on first use")"
        )
    }

    static func mlxMemory() -> Result {
        let limitMB = GPU.memoryLimit / (1024 * 1024)
        let cacheMB = GPU.cacheLimit / (1024 * 1024)
        return Result(
            label: "MLX memory limits",
            ok: limitMB >= 400,
            detail: "limit \(limitMB) MB · cache \(cacheMB) MB (device default when Whisper idle)"
        )
    }

    static func voiceEmbeddingStats(_ embedding: MLXArray) -> String {
        let values = embedding.asArray(Float.self)
        guard !values.isEmpty else { return "empty embedding" }

        var minV: Float = .greatestFiniteMagnitude
        var maxV: Float = -.greatestFiniteMagnitude
        var sum: Double = 0
        var finite = 0

        for value in values {
            guard value.isFinite else { continue }
            finite += 1
            minV = min(minV, value)
            maxV = max(maxV, value)
            sum += Double(value)
        }

        let mean = finite > 0 ? Float(sum / Double(finite)) : 0
        var variance: Double = 0
        for value in values where value.isFinite {
            let delta = Double(value - mean)
            variance += delta * delta
        }
        let std = finite > 1 ? Float(sqrt(variance / Double(finite - 1))) : 0

        return String(format: "min %.4f · max %.4f · mean %.4f · std %.4f · %d finite", minV, maxV, mean, std, finite)
    }

    static func samplePreview(_ samples: [Float], count: Int = 8) -> String {
        guard !samples.isEmpty else { return "[]" }
        let head = samples.prefix(count).map { String(format: "%.4f", $0) }
        return "[\(head.joined(separator: ", "))]"
    }

    static func diagnosis(
        sampleCount: Int,
        peak: Float,
        zeroCrossingRate: Float,
        phonemes: String?,
        enginePhonemes: String?,
        environment: [Result],
        modelHashValid: Bool?
    ) -> String {
        if environment.contains(where: { !$0.ok && $0.label != "Misaki G2P lexicon" }) {
            return "Environment issue — fix missing Kokoro config, voices assets, or MLX memory first."
        }

        if modelHashValid == false {
            return "Downloaded model SHA256 mismatch — re-download or compare with KokoroTestApp bundled model."
        }

        if sampleCount == 0 {
            return "Synthesis failed before audio — check steps above."
        }

        let engineEmpty = enginePhonemes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true

        if engineEmpty {
            return "G2P problem — engine phonemes empty. Misaki resources may not be loading."
        }

        if let standalone = normalizedPhonemes(phonemes),
           let engine = normalizedPhonemes(enginePhonemes),
           !standalone.isEmpty,
           !engine.isEmpty,
           standalone != engine {
            return "G2P mismatch between standalone Misaki and Kokoro engine — likely integration bug."
        }

        if zeroCrossingRate >= 0.22, peak > 0.02 {
            return "Synthesis runs but output is static (ZCR ≥ 0.22). Try a Release build and check warm-up ZCR in steps. Run KokoroTestApp on this phone: if TestApp speaks clearly, issue is OpenTranslate integration; if TestApp is also static, issue is model/device/MLX."
        }

        let looksLikeSpeech = sampleCount > 1_000 && peak > 0.02 && zeroCrossingRate < 0.22
        if looksLikeSpeech {
            return "Audio passes quality gate — neural voice should work."
        }

        return "Unexpected result — share the diagnostic report."
    }

    static func normalizedPhonemes(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.split(whereSeparator: \.isWhitespace).joined()
    }

    static let packageVersions: [String: String] = [
        "kokoro-ios": "1.0.10",
        "MisakiSwift": "1.0.5",
        "mlx-swift": "0.29.1",
        "MLXUtilsLibrary": "0.0.6",
    ]
}
