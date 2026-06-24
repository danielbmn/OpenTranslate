import Foundation
import WhisperKit

enum WhisperModelLoader {
    struct Component: Sendable {
        let name: String
        let url: URL
        let weight: Int64
    }

    static func components(in modelFolder: URL) -> [Component] {
        let names = [
            "MelSpectrogram",
            "TextDecoderContextPrefill",
            "TextDecoder",
            "AudioEncoder",
        ]

        return names.compactMap { name in
            let url = ModelUtilities.detectModelURL(inFolder: modelFolder, named: name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let weight = directoryByteCount(at: url)
            guard weight > 0 else { return nil }
            return Component(name: name, url: url, weight: weight)
        }
    }

    static func totalByteCount(in modelFolder: URL) -> Int64 {
        components(in: modelFolder).reduce(0) { $0 + $1.weight }
    }

    /// Runs a load phase while advancing progress from compile-cache growth and conservative time creep.
    @MainActor
    static func runPhase(
        modelFolder: URL,
        progressRange: ClosedRange<Double>,
        status: String,
        trackCompileCache: Bool = false,
        reportProgress: @escaping @MainActor (Double, String) -> Void,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        let totalBytes = totalByteCount(in: modelFolder)
        let span = progressRange.upperBound - progressRange.lowerBound
        let creepCap = progressRange.lowerBound + span * 0.88
        let baselineCacheBytes = trackCompileCache ? ModelCacheCleaner.compilationCacheByteCount() : 0
        let expectedCompileBytes = max(Int64(Double(totalBytes) * 3.5), 400_000_000)
        let timeConstant = max(
            trackCompileCache ? 45.0 : 18.0,
            Double(totalBytes) / (trackCompileCache ? 3_500_000.0 : 10_000_000.0)
        )

        let creepTask = Task { @MainActor in
            let start = Date()
            var lastReclaim = start
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                let timeFraction = (1 - exp(-elapsed / timeConstant)) * 0.88

                if trackCompileCache, Date().timeIntervalSince(lastReclaim) >= 5 {
                    ModelCacheCleaner.reclaimTransientCompileArtifacts()
                    lastReclaim = Date()
                }

                var fraction = timeFraction
                if trackCompileCache {
                    let cacheDelta = ModelCacheCleaner.compilationCacheByteCount() - baselineCacheBytes
                    if cacheDelta > 0, expectedCompileBytes > 0 {
                        let cacheFraction = min(0.88, Double(cacheDelta) / Double(expectedCompileBytes))
                        fraction = max(fraction, cacheFraction)
                    }
                }

                reportProgress(min(creepCap, progressRange.lowerBound + span * fraction), status)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }

        try await operation()
        creepTask.cancel()
        reportProgress(progressRange.upperBound, status)
    }

    private static func directoryByteCount(at url: URL) -> Int64 {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}
