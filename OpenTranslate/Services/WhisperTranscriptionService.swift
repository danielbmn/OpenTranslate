import CoreML
import Foundation
import UIKit
import WhisperKit

enum WhisperModelChoice: String, CaseIterable, Identifiable {
    case largeTurbo = "large-v3-v20240930_626MB"
    case base = "base"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .largeTurbo: return "Large v3 Turbo"
        case .base: return "Base"
        }
    }

    var sizeLabel: String {
        switch self {
        case .largeTurbo: return "~626 MB"
        case .base: return "~150 MB"
        }
    }

    func memoryNote(hasCompileCache: Bool) -> String {
        switch self {
        case .largeTurbo:
            if hasCompileCache {
                return "Best accuracy. Neural Engine compile cache is on this device."
            }
            return "Best accuracy. Keep ~3 GB free storage for first-time Neural Engine compile."
        case .base:
            if hasCompileCache {
                return "Lower accuracy fallback. Compiler cache is on this device."
            }
            return "Lower accuracy fallback if storage is tight."
        }
    }

    var memoryNote: String {
        memoryNote(hasCompileCache: false)
    }

    var folderSuffix: String { rawValue }
}

/// On-device streaming transcription using Whisper via WhisperKit.
@MainActor
final class WhisperTranscriptionService: ObservableObject {
    enum Phase: Equatable {
        case checkingModel
        case awaitingDownload
        case downloading(progress: Double, status: String)
        case loading(progress: Double, status: String)
        case ready
        case transcribing
        case error(String)
    }

    enum ModelSetupError: LocalizedError {
        case timeout
        case loadFailed
        case outOfMemory
        case insufficientStorage(required: Int64, available: Int64)

        var errorDescription: String? {
            switch self {
            case .timeout:
                return "Model preparation timed out. Clear compiler cache and try again."
            case .loadFailed:
                return "Failed to load model. Clear compiler cache or try the Base model."
            case .outOfMemory:
                return "Not enough memory. Close other apps, clear compiler cache, and free iPhone storage."
            case .insufficientStorage(let required, let available):
                return "Need \(ModelCacheCleaner.formattedByteCount(required)) free storage (only \(ModelCacheCleaner.formattedByteCount(available)) available). Free space in Settings → General → iPhone Storage."
            }
        }
    }

    @Published var selectedModel: WhisperModelChoice = .largeTurbo
    @Published private(set) var phase: Phase = .awaitingDownload
    @Published private(set) var confirmedText = ""
    @Published private(set) var liveText = ""
    @Published private(set) var bufferEnergy: [Float] = []
    @Published private(set) var isModelInstalled = false
    @Published private(set) var computeLabel = "Neural Engine"

    private static let liveTextDebounceNanoseconds: UInt64 = 300_000_000
    private static let liveEmptyHoldNanoseconds: UInt64 = 450_000_000

    private var whisperKit: WhisperKit?
    private var streamTranscriber: AudioStreamTranscriber?
    private var loadTask: Task<Void, Never>?
    private var liveDebounceTask: Task<Void, Never>?
    private var liveEmptyHoldTask: Task<Void, Never>?
    private var rawPendingText = ""
    private var memoryWarningObserver: NSObjectProtocol?

    private var lastEnergyPublish = Date.distantPast
    private var lastPublishedPeak: Float = 0

    var modelDisplayName: String { selectedModel.displayName }
    var modelSizeLabel: String { selectedModel.sizeLabel }
    var modelIdentifier: String { selectedModel.rawValue }

    init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    var fullTranscript: String {
        let pending = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        if pending.isEmpty { return confirmedText }
        let separator = confirmedText.isEmpty ? "" : " "
        return confirmedText + separator + pending
    }

    var progress: Double {
        switch phase {
        case .downloading(let progress, _), .loading(let progress, _):
            return progress
        case .ready, .transcribing:
            return 1.0
        default:
            return 0
        }
    }

    var statusMessage: String {
        switch phase {
        case .checkingModel:
            return "Checking for local model…"
        case .awaitingDownload:
            return isModelInstalled ? "Model on device — tap Load to prepare" : "Model not on device — tap Download"
        case .downloading(_, let status), .loading(_, let status):
            return status
        case .ready:
            return "Ready"
        case .transcribing:
            return "Listening…"
        case .error(let message):
            return message
        }
    }

    var isBusy: Bool {
        switch phase {
        case .downloading, .loading:
            return true
        default:
            return false
        }
    }

    var isChecking: Bool {
        if case .checkingModel = phase { return true }
        return false
    }

    var isReady: Bool {
        if case .ready = phase { return true }
        if case .transcribing = phase { return true }
        return false
    }

    func refreshModelStatus() {
        guard loadTask == nil else { return }
        guard !isReady else { return }

        phase = .checkingModel
        isModelInstalled = Self.localModelFolder(for: selectedModel) != nil
        phase = .awaitingDownload
    }

    func prepareOnLaunch() {
        refreshModelStatus()
        autoLoadModelIfInstalled()
    }

    private func autoLoadModelIfInstalled() {
        guard isModelInstalled else { return }
        guard loadTask == nil, !isReady, !isBusy else { return }
        if case .error = phase { return }
        downloadAndLoadModel()
    }

    func clearCompilationCache() {
        let freed = ModelCacheCleaner.clearCompilationCaches()
        if freed > 0, case .error = phase {
            phase = .awaitingDownload
        }
    }

    func downloadAndLoadModel() {
        guard loadTask == nil else { return }
        guard !isReady else { return }

        loadTask = Task {
            do {
                try Self.validateStorage(for: selectedModel)

                let modelAlreadyOnDevice = Self.localModelFolder(for: selectedModel) != nil
                let hasCachedCompile = ModelCacheCleaner.hasCompilationCache()

                if modelAlreadyOnDevice, hasCachedCompile {
                    setLoading(progress: 0.05, status: "Using existing compiler cache")
                } else {
                    setLoading(progress: 0.02, status: "Clearing compiler cache…")
                    let freed = ModelCacheCleaner.clearCompilationCaches()
                    if freed > 0 {
                        setLoading(
                            progress: 0.05,
                            status: "Freed \(ModelCacheCleaner.formattedByteCount(freed)) of compiler cache"
                        )
                    }
                }

                let modelFolder: URL
                let loadProgressRange: ClosedRange<Double>
                if let local = Self.localModelFolder(for: selectedModel) {
                    modelFolder = local
                    isModelInstalled = true
                    setLoading(progress: 0.08, status: "Found local model")
                    loadProgressRange = 0.08 ... 0.96
                } else {
                    setDownloading(progress: 0.02, status: "Starting download…")
                    modelFolder = try await WhisperKit.download(
                        variant: selectedModel.rawValue,
                        progressCallback: { [weak self] progress in
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                let mapped = 0.02 + progress.fractionCompleted * 0.36
                                let percent = Int(mapped * 100)
                                self.setDownloading(
                                    progress: mapped,
                                    status: "Downloading… \(percent)%"
                                )
                            }
                        }
                    )
                    isModelInstalled = true
                    setLoading(progress: 0.38, status: "Download complete — preparing model…")
                    loadProgressRange = 0.38 ... 0.96
                }

                try Task.checkCancellation()

                let kit = try await loadModelLowMemory(
                    modelFolder: modelFolder,
                    progressRange: loadProgressRange
                )
                whisperKit = kit
                await finishLoadingProgress()
                phase = .ready
            } catch is CancellationError {
                phase = .awaitingDownload
            } catch {
                ModelCacheCleaner.clearCompilationCaches()
                phase = .error(friendlyErrorMessage(for: error))
            }
            loadTask = nil
        }
    }

    /// GPU avoids ANE/BNNS compiler caches that fail on iOS 26 beta (iPhone 17).
    private func loadModelLowMemory(
        modelFolder: URL,
        progressRange: ClosedRange<Double>
    ) async throws -> WhisperKit {
        let profiles = Self.computeProfiles()
        var lastError: Error?
        let hasCachedCompile = ModelCacheCleaner.hasCompilationCache()
        let prewarmUpper = progressRange.lowerBound + (progressRange.upperBound - progressRange.lowerBound) * 0.48

        for (index, profile) in profiles.enumerated() {
            try Task.checkCancellation()

            computeLabel = profile.label
            setLoading(
                progress: progressRange.lowerBound,
                status: "Loading on \(profile.label) (\(index + 1)/\(profiles.count))…"
            )

            if index > 0 {
                ModelCacheCleaner.clearCompilationCaches()
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }

            var kit: WhisperKit?

            do {
                let config = WhisperKitConfig(
                    model: selectedModel.rawValue,
                    modelFolder: modelFolder.path,
                    computeOptions: profile.options,
                    verbose: false,
                    logLevel: .error,
                    prewarm: false,
                    load: false,
                    download: false
                )

                kit = try await withTimeout(seconds: 600) {
                    try await WhisperKit(config)
                }

                let reportProgress: @MainActor (Double, String) -> Void = { [weak self] progress, status in
                    self?.setLoading(progress: progress, status: status)
                }

                if hasCachedCompile {
                    try await WhisperModelLoader.runPhase(
                        modelFolder: modelFolder,
                        progressRange: progressRange,
                        status: "Loading \(selectedModel.displayName) on \(profile.label)…",
                        trackCompileCache: false,
                        reportProgress: reportProgress
                    ) {
                        try await kit!.loadModels()
                    }
                } else {
                    try await WhisperModelLoader.runPhase(
                        modelFolder: modelFolder,
                        progressRange: progressRange.lowerBound ... prewarmUpper,
                        status: "Compiling \(selectedModel.displayName) on \(profile.label)…",
                        trackCompileCache: true,
                        reportProgress: reportProgress
                    ) {
                        try await kit!.prewarmModels()
                    }
                    try await WhisperModelLoader.runPhase(
                        modelFolder: modelFolder,
                        progressRange: prewarmUpper ... progressRange.upperBound,
                        status: "Loading \(selectedModel.displayName) on \(profile.label)…",
                        trackCompileCache: false,
                        reportProgress: reportProgress
                    ) {
                        try await kit!.loadModels()
                    }
                }

                return kit!
            } catch {
                await kit?.unloadModels()
                kit = nil
                ModelCacheCleaner.clearCompilationCaches()
                lastError = error
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }

        if let lastError {
            throw lastError
        }
        throw ModelSetupError.loadFailed
    }

    private struct ComputeProfile {
        let label: String
        let options: ModelComputeOptions
    }

    private static func computeProfiles() -> [ComputeProfile] {
        [neuralEngineProfile, gpuProfile]
    }

    private static let neuralEngineProfile = ComputeProfile(
        label: "Neural Engine",
        options: ModelComputeOptions(
            melCompute: .cpuOnly,
            audioEncoderCompute: .cpuAndNeuralEngine,
            textDecoderCompute: .cpuAndNeuralEngine
        )
    )

    private static let gpuProfile = ComputeProfile(
        label: "GPU",
        options: ModelComputeOptions(
            melCompute: .cpuOnly,
            audioEncoderCompute: .cpuAndGPU,
            textDecoderCompute: .cpuAndGPU
        )
    )

    func cancelSetup() {
        loadTask?.cancel()
        loadTask = nil
        Task {
            await whisperKit?.unloadModels()
        }
        if !isReady {
            phase = .awaitingDownload
        }
    }

    private func handleMemoryWarning() {
        guard isBusy else { return }
        ModelCacheCleaner.clearCompilationCaches()
        cancelSetup()
        phase = .error(ModelSetupError.outOfMemory.localizedDescription)
    }

    private static func validateStorage(for model: WhisperModelChoice) throws {
        let modelOnDevice = localModelFolder(for: model) != nil
        let hasCachedCompile = ModelCacheCleaner.hasCompilationCache()
        if modelOnDevice, hasCachedCompile {
            return
        }

        let required: Int64 = switch model {
        case .largeTurbo: 3_000_000_000
        case .base: 800_000_000
        }

        guard let available = ModelCacheCleaner.availableImportantStorageBytes() else { return }
        guard available >= required else {
            throw ModelSetupError.insufficientStorage(required: required, available: available)
        }
    }

    private func friendlyErrorMessage(for error: Error) -> String {
        if let setup = error as? ModelSetupError {
            return setup.localizedDescription
        }

        let text = String(describing: error).lowercased()
        if text.contains("no space left on device") {
            return "Compiler cache is full. Tap Clear Compiler Cache and free iPhone storage in Settings, then try again."
        }
        if text.contains("bnns") || text.contains("milcompilerforane") || text.contains("e5rt") {
            return "Neural Engine compile failed — cache was cleared. Free storage and try again, or switch to Base."
        }
        return error.localizedDescription
    }

    func startTranscription(language: String?) async {
        guard let kit = whisperKit, isReady else { return }

        confirmedText = ""
        clearLiveTextState()
        bufferEnergy = []

        let options = Self.makeDecodingOptions(language: language)

        let transcriber = AudioStreamTranscriber(
            audioEncoder: kit.audioEncoder,
            featureExtractor: kit.featureExtractor,
            segmentSeeker: kit.segmentSeeker,
            textDecoder: kit.textDecoder,
            tokenizer: kit.tokenizer!,
            audioProcessor: kit.audioProcessor,
            decodingOptions: options,
            requiredSegmentsForConfirmation: 1,
            silenceThreshold: 0.28,
            compressionCheckWindow: 60,
            useVAD: true
        ) { [weak self] _, newState in
            Task { @MainActor [weak self] in
                self?.applyStreamState(newState)
            }
        }

        streamTranscriber = transcriber
        phase = .transcribing

        do {
            try await transcriber.startStreamTranscription()
        } catch {
            phase = .error(error.localizedDescription)
            streamTranscriber = nil
        }
    }

    func stopTranscription() async {
        guard let transcriber = streamTranscriber else { return }
        await transcriber.stopStreamTranscription()
        streamTranscriber = nil
        finalizeTranscriptOnStop()
        phase = .ready
    }

    func resetTranscript() {
        confirmedText = ""
        clearLiveTextState()
    }

    private func setDownloading(progress: Double, status: String) {
        phase = .downloading(progress: clamped(progress), status: status)
    }

    private func setLoading(progress: Double, status: String) {
        phase = .loading(progress: clamped(progress), status: status)
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private func finishLoadingProgress() async {
        setLoading(progress: 1.0, status: "Ready")
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    private func withTimeout<T>(seconds: TimeInterval, operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw ModelSetupError.timeout
            }

            guard let result = try await group.next() else {
                throw ModelSetupError.timeout
            }
            group.cancelAll()
            return result
        }
    }

    private func applyStreamState(_ state: AudioStreamTranscriber.State) {
        let peak = state.bufferEnergy.last ?? state.bufferEnergy.max() ?? 0
        let now = Date()
        if now.timeIntervalSince(lastEnergyPublish) >= 0.1 || abs(peak - lastPublishedPeak) > 0.04 {
            bufferEnergy = state.bufferEnergy
            lastEnergyPublish = now
            lastPublishedPeak = peak
        }

        let whisperConfirmed = whisperConfirmedText(from: state)
        let previousConfirmedLength = confirmedText.count
        if whisperConfirmed != confirmedText {
            confirmedText = whisperConfirmed
        }
        let confirmedJustGrew = confirmedText.count > previousConfirmedLength

        let fullTail = fullTailText(from: state)
        let live = suffixAfterConfirmed(confirmed: confirmedText, tail: fullTail)
        scheduleLiveTextUpdate(live, confirmedJustGrew: confirmedJustGrew)
    }

    private func whisperConfirmedText(from state: AudioStreamTranscriber.State) -> String {
        state.confirmedSegments
            .map(\.text)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fullTailText(from state: AudioStreamTranscriber.State) -> String {
        var parts = state.unconfirmedSegments
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let inProgress = state.currentText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !inProgress.isEmpty, inProgress != "Waiting for speech..." {
            parts.append(inProgress)
        }

        return parts.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Gray text = tail of Whisper's hypothesis not yet in confirmed segments.
    private func suffixAfterConfirmed(confirmed: String, tail: String) -> String {
        let confirmed = confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return "" }
        guard !confirmed.isEmpty else { return tail }
        if confirmed.hasSuffix(tail) { return "" }

        let confirmedWords = confirmed.split(separator: " ").map(String.init)
        let tailWords = tail.split(separator: " ").map(String.init)
        guard !confirmedWords.isEmpty, !tailWords.isEmpty else { return tail }

        var overlap = 0
        let maxOverlap = min(confirmedWords.count, tailWords.count)
        for index in 1...maxOverlap {
            let confirmedSuffix = confirmedWords.suffix(index).joined(separator: " ")
            let tailPrefix = tailWords.prefix(index).joined(separator: " ")
            if confirmedSuffix.caseInsensitiveCompare(tailPrefix) == .orderedSame {
                overlap = index
            }
        }

        if overlap > 0 {
            return tailWords.dropFirst(overlap).joined(separator: " ")
        }
        return tail
    }

    private func finalizeTranscriptOnStop() {
        flushPendingLiveText()
        let pending = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pending.isEmpty else {
            clearLiveTextState()
            return
        }

        if !confirmedText.hasSuffix(pending) {
            if confirmedText.isEmpty {
                confirmedText = pending
            } else {
                confirmedText += " " + pending
            }
        }
        clearLiveTextState()
    }

    private func clearLiveTextState() {
        liveDebounceTask?.cancel()
        liveDebounceTask = nil
        liveEmptyHoldTask?.cancel()
        liveEmptyHoldTask = nil
        rawPendingText = ""
        liveText = ""
    }

    private func flushPendingLiveText() {
        liveDebounceTask?.cancel()
        liveDebounceTask = nil
        if !rawPendingText.isEmpty {
            liveText = rawPendingText
        }
        rawPendingText = ""
    }

    private func scheduleLiveTextUpdate(_ pending: String, confirmedJustGrew: Bool = false) {
        liveEmptyHoldTask?.cancel()
        liveEmptyHoldTask = nil

        if confirmedJustGrew, pending.isEmpty {
            clearLiveTextState()
            return
        }

        if pending.isEmpty {
            rawPendingText = ""
            liveDebounceTask?.cancel()
            liveDebounceTask = nil
            liveEmptyHoldTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.liveEmptyHoldNanoseconds)
                guard !Task.isCancelled, let self else { return }
                guard self.rawPendingText.isEmpty else { return }
                self.liveText = ""
            }
            return
        }

        guard pending != rawPendingText else { return }
        rawPendingText = pending
        liveDebounceTask?.cancel()
        liveDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.liveTextDebounceNanoseconds)
            guard !Task.isCancelled, let self, self.rawPendingText == pending else { return }
            self.liveText = pending
        }
    }

    private static func localModelFolder(for model: WhisperModelChoice) -> URL? {
        for folder in candidateModelFolders(for: model) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                continue
            }

            if let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
               contents.contains(where: { $0.hasSuffix(".mlmodelc") || $0.hasSuffix(".mlpackage") }) {
                return folder
            }
        }
        return nil
    }

    private static func candidateModelFolders(for model: WhisperModelChoice) -> [URL] {
        var roots: [URL] = []
        if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(documents.appending(path: "huggingface/models/argmaxinc/whisperkit-coreml"))
        }
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            roots.append(caches.appending(path: "huggingface/models/argmaxinc/whisperkit-coreml"))
        }

        let folderName = "openai_whisper-\(model.folderSuffix)"
        return roots.map { $0.appending(path: folderName) }
    }

    private static func makeDecodingOptions(language: String?) -> DecodingOptions {
        DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: language,
            temperature: 0.0,
            temperatureIncrementOnFallback: 0.2,
            temperatureFallbackCount: 3,
            usePrefillPrompt: true,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false,
            windowClipTime: 1.0,
            suppressBlank: true,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1.0,
            firstTokenLogProbThreshold: -1.5,
            noSpeechThreshold: 0.6,
            concurrentWorkerCount: 1,
            chunkingStrategy: .vad
        )
    }
}
