import AVFoundation
import Foundation
import KokoroSwift

/// Playback path aligned with mlalma/KokoroTestApp (AVAudioEngine + 24 kHz float PCM).
@MainActor
final class KokoroPlayback {
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let sampleRate = Double(KokoroTTS.Constants.samplingRate)
    private var isConnected = false

    init() {
        audioEngine.attach(playerNode)
    }

    func stop() {
        playerNode.stop()
        if audioEngine.isRunning {
            audioEngine.stop()
        }
    }

    func activateSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            NeuralVoiceLog.audioSession("setCategory(playback)", error: nil)
        } catch {
            NeuralVoiceLog.audioSession("setCategory(playback)", error: error)
        }
        do {
            try session.setActive(true)
            NeuralVoiceLog.audioSession("setActive(true)", error: nil)
        } catch {
            NeuralVoiceLog.audioSession("setActive(true)", error: error)
        }
    }

    func play(samples: [Float], completion: @escaping @Sendable () -> Void) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        if !isConnected {
            audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
            isConnected = true
        }

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(samples.count)
        ),
        let destination = buffer.floatChannelData?[0]
        else {
            throw KokoroModelError.voiceAssetMissing
        }

        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            let byteCount = source.count * MemoryLayout<Float>.stride
            UnsafeMutableRawPointer(destination).copyMemory(
                from: UnsafeRawPointer(base),
                byteCount: byteCount
            )
        }

        activateSession()
        if !audioEngine.isRunning {
            try audioEngine.start()
        }

        playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts) { @Sendable [weak self] in
            Task { @MainActor in
                completion()
            }
        }
        playerNode.play()
    }
}
