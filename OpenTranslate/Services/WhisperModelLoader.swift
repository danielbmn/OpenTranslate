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

    /// Runs a load phase while advancing progress based on on-disk model size.
    static func runPhase(
        modelFolder: URL,
        progressRange: ClosedRange<Double>,
        status: String,
        reportProgress: @escaping @MainActor (Double, String) -> Void,
        operation: () async throws -> Void
    ) async throws {
        let totalBytes = totalByteCount(in: modelFolder)
        let timeConstant = max(12.0, Double(totalBytes) / 8_000_000.0)
        let span = progressRange.upperBound - progressRange.lowerBound

        let creepTask = Task { @MainActor in
            let start = Date()
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                let fraction = (1 - exp(-elapsed / timeConstant)) * 0.98
                reportProgress(progressRange.lowerBound + span * fraction, status)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }

        try await operation()
        creepTask.cancel()
        await reportProgress(progressRange.upperBound, status)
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
