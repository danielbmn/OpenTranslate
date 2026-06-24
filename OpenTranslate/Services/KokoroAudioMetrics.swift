import AVFoundation
import Foundation
import KokoroSwift

enum KokoroAudioMetrics {
    struct Stats: Equatable {
        let peak: Float
        let rms: Float
        let nonZeroFraction: Float
        let zeroCrossingRate: Float
        let duration: Double
    }

    static func analyze(samples: [Float], sampleRate: Int) -> Stats {
        guard !samples.isEmpty else {
            return Stats(peak: 0, rms: 0, nonZeroFraction: 0, zeroCrossingRate: 0, duration: 0)
        }

        var peak: Float = 0
        var sumSquares: Double = 0
        var nonZero = 0
        var crossings = 0

        for index in samples.indices {
            let sample = samples[index]
            guard sample.isFinite else { continue }
            let magnitude = abs(sample)
            peak = max(peak, magnitude)
            sumSquares += Double(magnitude * magnitude)
            if magnitude > 0.0001 { nonZero += 1 }
            if index > 0 {
                let previous = samples[index - 1]
                if (previous >= 0) != (sample >= 0) {
                    crossings += 1
                }
            }
        }

        let rms = Float(sqrt(sumSquares / Double(samples.count)))
        let nonZeroFraction = Float(nonZero) / Float(samples.count)
        let zcr = samples.count > 1 ? Float(crossings) / Float(samples.count - 1) : 0
        let duration = Double(samples.count) / Double(sampleRate)
        return Stats(peak: peak, rms: rms, nonZeroFraction: nonZeroFraction, zeroCrossingRate: zcr, duration: duration)
    }

    static func preparedSamples(from raw: [Float]) -> [Float] {
        guard !raw.isEmpty else { return [] }

        var cleaned = raw.map { $0.isFinite ? $0 : Float(0) }
        let peak = cleaned.reduce(Float(0)) { max($0, abs($1)) }
        guard peak.isFinite, peak > 0 else { return [] }
        if peak > 1 {
            let scale = 0.98 / peak
            cleaned = cleaned.map { $0 * scale }
        }
        return cleaned
    }
}

enum KokoroWAVWriter {
    enum Error: LocalizedError {
        case cannotCreateFormat
        case cannotCreateBuffer
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .cannotCreateFormat: return "Could not create WAV audio format."
            case .cannotCreateBuffer: return "Could not create audio buffer."
            case .writeFailed(let detail): return "WAV write failed: \(detail)"
            }
        }
    }

    static func write(samples: [Float], sampleRate: Int, to url: URL) throws {
        let exportSamples = KokoroAudioMetrics.preparedSamples(from: samples)
        guard !exportSamples.isEmpty else {
            throw Error.writeFailed("No finite samples to export.")
        }

        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(sampleRate),
            channels: 1,
            interleaved: true
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(exportSamples.count)),
        let channel = buffer.int16ChannelData?[0]
        else {
            throw Error.cannotCreateFormat
        }

        buffer.frameLength = AVAudioFrameCount(exportSamples.count)
        for index in exportSamples.indices {
            let clamped = min(1, max(-1, exportSamples[index]))
            channel[index] = Int16(clamped * Float(Int16.max))
        }

        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        try file.write(from: buffer)

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw Error.writeFailed("File missing after write.")
        }
    }
}

enum KokoroVoice {
    /// First voice alphabetically in voices.npz — matches KokoroTestApp default.
    static let defaultStyleKey = "af_alloy.npy"
    static let defaultLanguage: Language = .enUS
}
