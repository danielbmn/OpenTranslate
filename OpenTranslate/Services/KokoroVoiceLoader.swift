import Foundation
import KokoroSwift
import MLX
import MLXUtilsLibrary
import ZIPFoundation

enum KokoroVoiceLoader {
    private static let voiceCacheLock = NSLock()
    private static let fullVoicesFileName = "voices-v1.0.bin"

    private static var kokoroStorageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kokoro", isDirectory: true)
    }

    private static var cachedVoicesURL: URL {
        kokoroStorageDirectory.appendingPathComponent(fullVoicesFileName)
    }

    static let fullVoicesDownloadURL = URL(
        string: "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin"
    )!

    /// Only one voice embedding is kept in memory at a time (~0.5 MB each vs ~30 MB for all 54).
    private static var cachedVoiceKey: String?
    private static var cachedVoiceEmbedding: MLXArray?

    static func resolvedVoicesURL() -> URL? {
        preferredVoicesArchiveURL()
    }

    static func invalidateCache() {
        voiceCacheLock.lock()
        cachedVoiceKey = nil
        cachedVoiceEmbedding = nil
        voiceCacheLock.unlock()
    }

    /// Prefer downloaded multilingual pack; fall back to bundled English-only archive.
    private static func preferredVoicesArchiveURL() -> URL? {
        if FileManager.default.fileExists(atPath: cachedVoicesURL.path) {
            return cachedVoicesURL
        }
        return Bundle.main.url(forResource: "voices", withExtension: "npz")
    }

    private static func isPackedArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "npz" || ext == "bin"
    }

    private static func openArchive(at archiveURL: URL) -> Archive? {
        guard isPackedArchive(archiveURL) else { return nil }
        return try? Archive(url: archiveURL, accessMode: .read, pathEncoding: nil)
    }

    private static func listVoiceKeys(in archiveURL: URL) -> [String] {
        guard let archive = openArchive(at: archiveURL) else {
            if archiveURL.pathExtension.lowercased() == "npy" {
                return [archiveURL.lastPathComponent]
            }
            return []
        }

        return archive
            .filter { $0.type == .file && $0.path.hasSuffix(".npy") }
            .map { ($0.path as NSString).lastPathComponent }
            .sorted()
    }

    private static func archiveContainsVoice(_ key: String, in archiveURL: URL) -> Bool {
        guard let archive = openArchive(at: archiveURL) else { return false }
        return archive.contains { entry in
            entry.type == .file && (entry.path as NSString).lastPathComponent == key
        }
    }

    private static func readVoice(named key: String, from archiveURL: URL) -> MLXArray? {
        if !isPackedArchive(archiveURL) {
            return NpyzReader.read(fileFromPath: archiveURL)?[key]
        }

        guard let archive = openArchive(at: archiveURL) else {
            return nil
        }

        for entry in archive where entry.type == .file {
            let entryName = (entry.path as NSString).lastPathComponent
            guard entryName == key else { continue }

            var fileData = Data()
            fileData.reserveCapacity(Int(entry.uncompressedSize))
            do {
                _ = try archive.extract(entry, skipCRC32: true) { chunk in
                    fileData.append(chunk)
                }
            } catch {
                NeuralVoiceLog.warn("extract \(key) failed: \(error.localizedDescription)")
                continue
            }

            guard let arrays = NpyzReader.read(data: fileData, isPacked: false, name: key),
                  let embedding = arrays[key]
            else {
                continue
            }
            NeuralVoiceLog.info("readVoice OK \(key) shape=\(embedding.shape)")
            return embedding
        }

        NeuralVoiceLog.warn("readVoice missing \(key) in \(archiveURL.lastPathComponent)")
        return nil
    }

    static func voiceEmbedding(for language: TargetLanguage) -> MLXArray? {
        guard let profile = KokoroLanguageSupport.profile(for: language) else { return nil }
        let key = profile.voiceStyleKey

        voiceCacheLock.lock()
        if cachedVoiceKey == key, let cachedVoiceEmbedding {
            voiceCacheLock.unlock()
            return cachedVoiceEmbedding
        }
        voiceCacheLock.unlock()

        guard let archiveURL = preferredVoicesArchiveURL(),
              let embedding = readVoice(named: key, from: archiveURL)
        else {
            return nil
        }

        voiceCacheLock.lock()
        cachedVoiceKey = key
        cachedVoiceEmbedding = embedding
        voiceCacheLock.unlock()
        return embedding
    }

    static func hasVoice(for language: TargetLanguage) -> Bool {
        guard let profile = KokoroLanguageSupport.profile(for: language) else { return false }
        let key = profile.voiceStyleKey

        voiceCacheLock.lock()
        let cached = cachedVoiceKey == key && cachedVoiceEmbedding != nil
        voiceCacheLock.unlock()
        if cached { return true }

        guard let archiveURL = preferredVoicesArchiveURL() else { return false }
        return archiveContainsVoice(key, in: archiveURL)
    }

    static func availableVoiceKeys() -> [String] {
        guard let archiveURL = preferredVoicesArchiveURL() else { return [] }
        return listVoiceKeys(in: archiveURL)
    }

    static func bundledHasMultilingualVoices() -> Bool {
        availableVoiceKeys().contains(where: { $0.hasPrefix("ef_") || $0.hasPrefix("jf_") || $0.hasPrefix("zf_") })
    }

    static func voiceReadiness(for language: TargetLanguage) -> VoiceReadiness {
        guard KokoroLanguageSupport.supportsNeuralVoice(language) else {
            return .unsupported
        }
        guard let profile = KokoroLanguageSupport.profile(for: language) else {
            return .unsupported
        }
        guard preferredVoicesArchiveURL() != nil else {
            return .needsDownload
        }
        guard hasVoice(for: language) else {
            return cachedVoicePackExists() ? .failedToLoad : .needsDownload
        }
        return .ready
    }

    private static func cachedVoicePackExists() -> Bool {
        FileManager.default.fileExists(atPath: cachedVoicesURL.path)
    }

    enum VoiceReadiness: Equatable {
        case ready
        case needsDownload
        case failedToLoad
        case unsupported

        var settingsLabel: String {
            switch self {
            case .ready:
                return "Voice ready"
            case .needsDownload:
                return "Voice pack will download on first use (~28 MB)"
            case .failedToLoad:
                return "Voice pack downloaded but failed to load — try deleting and re-downloading"
            case .unsupported:
                return "Neural voice not available for this language"
            }
        }
    }

    /// Ensures the voice embedding for `language` exists, downloading the full pack only when needed.
    static func ensureVoiceAssets(for language: TargetLanguage) async throws {
        if hasVoice(for: language) {
            NeuralVoiceLog.info("ensureVoiceAssets: already have voice for \(language.displayName)")
            return
        }

        guard KokoroLanguageSupport.profile(for: language) != nil else {
            NeuralVoiceLog.error("ensureVoiceAssets: no profile for \(language.displayName)")
            throw KokoroModelError.voiceAssetMissing
        }

        NeuralVoiceLog.info("ensureVoiceAssets: downloading full voice pack for \(language.displayName)")
        try await downloadFullVoicePack()
        invalidateCache()
        guard hasVoice(for: language) else {
            if cachedVoicePackExists() {
                NeuralVoiceLog.error("ensureVoiceAssets: voice pack unreadable for \(language.displayName)")
                throw KokoroModelError.voicePackUnreadable
            }
            NeuralVoiceLog.error("ensureVoiceAssets: voice missing after download for \(language.displayName)")
            throw KokoroModelError.voiceAssetMissing
        }
        NeuralVoiceLog.info("ensureVoiceAssets: ready for \(language.displayName)")
    }

    private static func downloadFullVoicePack() async throws {
        if FileManager.default.fileExists(atPath: cachedVoicesURL.path) { return }

        try FileManager.default.createDirectory(
            at: kokoroStorageDirectory,
            withIntermediateDirectories: true
        )

        var request = URLRequest(url: fullVoicesDownloadURL)
        request.setValue("OpenTranslate/1.0", forHTTPHeaderField: "User-Agent")
        let (tempURL, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200 ... 299).contains(http.statusCode) else {
            throw KokoroModelError.badResponse
        }

        let partURL = cachedVoicesURL.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: partURL)
        try FileManager.default.moveItem(at: tempURL, to: partURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: partURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 20_000_000 else {
            try? FileManager.default.removeItem(at: partURL)
            throw KokoroModelError.fileTooSmall(received: size)
        }

        if FileManager.default.fileExists(atPath: cachedVoicesURL.path) {
            try FileManager.default.removeItem(at: cachedVoicesURL)
        }
        try FileManager.default.moveItem(at: partURL, to: cachedVoicesURL)
        invalidateCache()
    }
}
