import Combine
import Foundation
import SwiftUI
@preconcurrency import Translation
import UIKit

@MainActor
final class TranscriptionViewModel: ObservableObject {
    @Published var sourceLanguage: TargetLanguage = .english
    @Published var targetLanguage: TargetLanguage = TargetLanguage.stored
    @Published var selectedModel: WhisperModelChoice = .largeTurbo
    @Published private(set) var isSourceLanguageManual = false
    @Published private(set) var isRecording = false
    @Published private(set) var confirmedTranslation = ""
    @Published private(set) var liveTranslation = ""
    @Published private(set) var translationConfiguration: TranslationSession.Configuration?
    /// Bumped when `.translationTask` must be recreated (SwiftUI does not always restart after config nil→set).
    @Published private(set) var translationSessionHostGeneration = 0
    @Published private(set) var isPreparingTranslation = false
    @Published private(set) var isTranslationReady = true
    @Published private(set) var translationPrepareError: String?
    @Published private(set) var languageStatuses: [TargetLanguage: LanguageAvailability.Status] = [:]
    @Published private(set) var sourcePairStatuses: [TargetLanguage: LanguageAvailability.Status] = [:]
    @Published private(set) var languageDownloadOnSource = false
    @Published private(set) var toastMessage: String?
    @Published private(set) var isTranslationTTSEnabled = false
    @Published private(set) var ttsPlayedEndIndex = 0
    @Published private(set) var conversationDirection = ConversationDirection.listeningDown
    @Published var ttsEngineChoice: TTSEngineChoice = .stored

    let kokoroTestHarness = KokoroTestHarness.shared

    private(set) var service: WhisperTranscriptionService
    private let translationSpeechRouter = TranslationSpeechRouter()
    private var ttsNewTextOnlyMode = false
    private var ttsQueuedEndIndex = 0
    private var memoryWarningObserver: NSObjectProtocol?
    private var whisperHeavyLoadPrepared = false
    private var cancellables = Set<AnyCancellable>()
    private var translationDebounceTask: Task<Void, Never>?
    private var prepareStartTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var isTranslationHostActive = false
    private var isExecutingTranslation = false
    private var translationPassEpoch = 0
    private var lastTranslatedInputSnapshot = ""
    private var translatedSegmentSources: [String] = []
    private var translatedSegmentTexts: [String] = []
    private var lastTranslationConfirmedLength = 0
    private var preparedLanguagePair: String?
    private var activePreparePairKey: String?
    private var pendingDownloadPairKey: String?
    private var detectedSourceLanguage: TargetLanguage?
    private var translationWorkContinuation: AsyncStream<Void>.Continuation?
    private var translationPassNeedsRerun = false
    private var translationPassRunning = false
    private var pendingTranslationPass = false
    private var translationRecoveryTask: Task<Void, Never>?
    private var translationRecoveryGeneration = 0
    private var isApplyingTranslationBatch = false
    private var languagePrepareInFlight = false
    private var reconcileGeneration = 0
    private var lastRefreshReconcileGeneration = -1
    private var translationNeedsProbe = false
    private var probeRecoveryAttempted = false
    private var stallWatchdogTask: Task<Void, Never>?
    private var stallRecoveryActive = false
    private var attachedTranslationPairKey: String?
    private var lastSuccessfullyProbedPairKey: String?
    private var translationRebindInFlight = false

    init(service: WhisperTranscriptionService = WhisperTranscriptionService()) {
        self.service = service
        self.selectedModel = service.selectedModel

        let serviceUpdates = Publishers.MergeMany(
            service.$phase.map { _ in () }.eraseToAnyPublisher(),
            service.$confirmedText.map { _ in () }.eraseToAnyPublisher(),
            service.$liveText.map { _ in () }.eraseToAnyPublisher(),
            service.$isModelInstalled.map { _ in () }.eraseToAnyPublisher(),
            service.$selectedModel.map { _ in () }.eraseToAnyPublisher()
        )
        serviceUpdates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleWhisperServiceUpdate()
            }
            .store(in: &cancellables)

        $selectedModel
            .dropFirst()
            .sink { [weak self] model in
                guard let self else { return }
                self.service.selectedModel = model
                self.service.prepareOnLaunch()
            }
            .store(in: &cancellables)

        $targetLanguage
            .dropFirst()
            .sink { [weak self] language in
                language.store()
                guard let self, allowsConcurrentNeuralEngines else { return }
                Task { await self.preloadNeuralVoiceWhenConcurrentSafe() }
            }
            .store(in: &cancellables)

        translationSpeechRouter.setEngineChoice(ttsEngineChoice)

        $ttsEngineChoice
            .dropFirst()
            .sink { [weak self] choice in
                guard let self else { return }
                self.translationSpeechRouter.setEngineChoice(choice)
                if choice == .neural {
                    Task { await self.preloadNeuralVoiceWhenConcurrentSafe() }
                }
            }
            .store(in: &cancellables)

        service.$liveTextRevision
            .dropFirst()
            .sink { [weak self] _ in
                self?.onTranscriptUpdated()
            }
            .store(in: &cancellables)

        translationSpeechRouter.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        translationSpeechRouter.onUtteranceFinished = { [weak self] endOffset in
            guard let self else { return }
            ttsPlayedEndIndex = max(ttsPlayedEndIndex, endOffset)
        }

        translationSpeechRouter.beforeMLXSpeak = { [weak self] in
            await self?.prepareBeforeNeuralSpeak()
        }

        translationSpeechRouter.isWhisperMemoryOccupied = { [weak self] in
            guard let self else { return false }
            if service.isBusy { return true }
            guard service.isReady || service.isTranscribing else { return false }
            return !service.runsOnNeuralEngine
        }

        kokoroLoader.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        kokoroTestHarness.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleMemoryWarning()
            }
        }

        $confirmedTranslation
            .dropFirst()
            .sink { [weak self] translation in
                guard let self else { return }
                if translation.isEmpty {
                    if !translationSpeechRouter.isSpeaking {
                        resetTTSPlayedMarker()
                    }
                    return
                }
                handleConfirmedTranslationForTTS()
            }
            .store(in: &cancellables)

        service.prepareOnLaunch()
        service.willBeginHeavyLoad = { [weak self] in
            await self?.prepareMemoryForWhisperCompile()
        }
        service.onMemoryPressureDuringLoad = { [weak self] in
            await self?.softReclaimDuringWhisperCompile()
        }
    }

    var ttsSpeakingRange: NSRange? { translationSpeechRouter.speakingRange }

    var kokoroLoader: KokoroModelLoader { translationSpeechRouter.kokoroLoader }

    var kokoroNeuralQualityPassed: Bool {
        translationSpeechRouter.kokoroNeuralQualityPassed
    }

    var neuralVoiceIsLoaded: Bool {
        translationSpeechRouter.neuralVoiceIsLoaded
    }

    var neuralVoiceLastError: String? {
        translationSpeechRouter.lastConfigureError
    }

    /// Whether Whisper (ANE) and Kokoro (GPU) can run together for this session.
    private var allowsConcurrentNeuralEngines: Bool {
        ttsEngineChoice == .neural && service.runsOnNeuralEngine
    }

    /// Unloads Whisper only when it fell back to GPU and would contend with Kokoro.
    private func prepareBeforeNeuralSpeak() async {
        guard ttsEngineChoice == .neural else { return }
        if service.runsOnNeuralEngine {
            NeuralVoiceLog.info("concurrent speak — Whisper ANE + Kokoro GPU")
            MLXMemoryGate.prepareForKokoro()
            return
        }
        await releaseWhisperForNeuralPlayback()
    }

    /// Prepares Kokoro on GPU; unloads Whisper only if it is on the GPU fallback path.
    private func prepareMemoryForNeuralPlayback() async {
        NeuralVoiceLog.info(
            "prepareMemoryForNeuralPlayback START whisperReady=\(service.isReady) whisperBusy=\(service.isBusy) ane=\(service.runsOnNeuralEngine)"
        )

        if service.isBusy {
            NeuralVoiceLog.info("waiting for Whisper load before Kokoro")
            while service.isBusy {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        if service.runsOnNeuralEngine {
            NeuralVoiceLog.info("concurrent mode — Whisper on ANE, Kokoro on GPU")
            MLXMemoryGate.prepareForKokoro()
            return
        }

        translationSpeechRouter.stopMLXAndUnload()
        await releaseWhisperForNeuralPlayback()
        NeuralVoiceLog.logMemorySnapshot("after Kokoro GPU handoff prep")
    }

    private func releaseWhisperForNeuralPlayback() async {
        guard ttsEngineChoice == .neural else { return }
        guard !service.runsOnNeuralEngine else { return }
        await service.releaseForNeuralPlayback()
        MLXMemoryGate.prepareForKokoro()
    }

    private func preloadNeuralVoiceWhenConcurrentSafe() async {
        guard allowsConcurrentNeuralEngines else { return }
        guard KokoroModelLoader.validModelExists() else { return }
        guard service.isReady, !service.isBusy, !service.isTranscribing else { return }
        await translationSpeechRouter.preloadNeuralVoice(for: activeTranslationLanguage)
    }

    func downloadKokoroModel() {
        Task { await kokoroLoader.downloadModel() }
    }

    func forceRedownloadKokoroModel() {
        Task { await kokoroLoader.forceRedownload() }
    }

    func runKokoroTest(playAudio: Bool, forcePlay: Bool = false) async {
        guard !isRecording else { return }
        translationSpeechRouter.stopMLXAndUnload()
        await releaseWhisperForNeuralPlayback()
        await kokoroTestHarness.run(playAudio: playAudio, forcePlay: forcePlay)
        await prepareMemoryForNeuralPlayback()
    }

    func runKokoroBaselineTest(playAudio: Bool = false) async {
        guard !isRecording else { return }
        translationSpeechRouter.stopMLXAndUnload()
        await releaseWhisperForNeuralPlayback()
        await kokoroTestHarness.runBaseline(playAudio: playAudio)
        await prepareMemoryForNeuralPlayback()
    }

    func playKokoroTestAnyway() {
        kokoroTestHarness.playLastSampleAnyway()
    }

    private func prepareMemoryForWhisperCompile() async {
        guard !whisperHeavyLoadPrepared else { return }
        whisperHeavyLoadPrepared = true
        translationDebounceTask?.cancel()
        translationSpeechRouter.stopMLXAndUnload()
        MLXMemoryGate.apply(whisperActive: true)
        MLXMemoryGate.softMemoryPressure()
        ModelCacheCleaner.reclaimTransientCompileArtifacts()
        NeuralVoiceLog.warn("prepareMemoryForWhisperCompile — freed Kokoro for Whisper (keeping translation session)")
    }

    /// Memory warnings during Core ML compile — unload Kokoro if needed but never tear down translation.
    private func softReclaimDuringWhisperCompile() async {
        guard service.isBusy else { return }
        if translationSpeechRouter.neuralVoiceIsLoaded {
            translationSpeechRouter.handleMemoryWarning(allowUnload: !translationSpeechRouter.isSpeaking)
        }
        MLXMemoryGate.softMemoryPressure()
        ModelCacheCleaner.reclaimTransientCompileArtifacts()
        NeuralVoiceLog.warn("softReclaimDuringWhisperCompile — kept translation session during Whisper compile")
    }

    private func handleMemoryWarning() {
        guard !kokoroTestHarness.isRunning else { return }
        MLXMemoryGate.softMemoryPressure()
        ModelCacheCleaner.reclaimTransientCompileArtifacts()

        let whisperCompiling = service.isBusy
        if whisperCompiling {
            if translationSpeechRouter.neuralVoiceIsLoaded {
                translationSpeechRouter.handleMemoryWarning(
                    allowUnload: !translationSpeechRouter.isSpeaking
                )
            }
            NeuralVoiceLog.warn("handleMemoryWarning — reclaimed memory during Whisper compile/load (translation session kept)")
            return
        }

        let retainNeural = isTranslationTTSEnabled && ttsEngineChoice == .neural
        let wasLoaded = translationSpeechRouter.neuralVoiceIsLoaded
        translationSpeechRouter.handleMemoryWarning(allowUnload: !retainNeural)
        if !retainNeural, wasLoaded, !translationSpeechRouter.neuralVoiceIsLoaded {
            showToast("Neural voice paused — low memory")
        }
    }

    /// Spoken language used for translation pairing (auto-detected unless user overrides).
    var translationSourceLanguage: TargetLanguage {
        if isSourceLanguageManual {
            return sourceLanguage
        }
        return detectedSourceLanguage ?? sourceLanguage
    }

    var isListeningUp: Bool { conversationDirection == .listeningUp }

    /// Whisper listen language for the current conversation direction.
    var activeListenLanguage: TargetLanguage {
        isListeningUp ? targetLanguage : translationSourceLanguage
    }

    /// Translation output language and TTS language for the current direction.
    var activeTranslationLanguage: TargetLanguage {
        isListeningUp ? sourceLanguage : targetLanguage
    }

    /// Apple Translation session source for the active direction.
    var translationPairSourceLanguage: TargetLanguage {
        isListeningUp ? targetLanguage : translationSourceLanguage
    }

    /// Apple Translation session target for the active direction.
    var translationPairTargetLanguage: TargetLanguage {
        isListeningUp ? sourceLanguage : targetLanguage
    }

    private var translationPairIsSameLanguage: Bool {
        translationPairSourceLanguage == translationPairTargetLanguage
    }

    var sourcePickerLabel: String {
        if isListeningUp {
            return sourceRowTitle(for: sourceLanguage)
        }
        if isSourceLanguageManual {
            return sourceRowTitle(for: sourceLanguage)
        }
        if let detectedSourceLanguage {
            let base = "\(detectedSourceLanguage.menuTitle) (Auto)"
            switch sourcePairStatuses[detectedSourceLanguage] ?? .supported {
            case .supported:
                return "\(base) ↓"
            default:
                return base
            }
        }
        return "Auto-detect"
    }

    var currentPairStatus: LanguageAvailability.Status {
        if translationPairIsSameLanguage {
            return .installed
        }
        if isListeningUp {
            return languageStatuses[sourceLanguage]
                ?? sourcePairStatuses[targetLanguage]
                ?? .supported
        }
        if let status = languageStatuses[targetLanguage] {
            return status
        }
        return sourcePairStatuses[translationSourceLanguage] ?? .supported
    }

    func languageRowTitle(for language: TargetLanguage) -> String {
        let status = isListeningUp
            ? (sourcePairStatuses[language] ?? .supported)
            : (languageStatuses[language] ?? .supported)
        if isPreparingTranslation,
           language == targetLanguage,
           pendingDownloadPairKey == currentPairKey(for: language)
        {
            return "\(language.menuTitle) …"
        }
        return rowTitle(for: language, status: status)
    }

    func sourceRowTitle(for language: TargetLanguage) -> String {
        let status = isListeningUp
            ? (languageStatuses[language] ?? .supported)
            : (sourcePairStatuses[language] ?? .supported)
        if isPreparingTranslation,
           languageDownloadOnSource,
           language == (isListeningUp ? sourceLanguage : translationSourceLanguage),
           pendingDownloadPairKey == currentPairKey(for: isListeningUp ? sourceLanguage : targetLanguage)
        {
            return "\(language.menuTitle) …"
        }
        return rowTitle(for: language, status: status)
    }

    func showsLanguageDownloadIndicator(forSource: Bool) -> Bool {
        isLanguageDownloadActive && languageDownloadOnSource == forSource
    }

    private var isLanguageDownloadActive: Bool {
        pendingDownloadPairKey != nil
    }

    private func rowTitle(for language: TargetLanguage, status: LanguageAvailability.Status) -> String {
        switch status {
        case .installed:
            return language.menuTitle
        case .supported:
            return "\(language.menuTitle) ↓"
        case .unsupported:
            return "\(language.menuTitle) —"
        @unknown default:
            return language.menuTitle
        }
    }

    var isDownloadingLanguage: Bool {
        isLanguageDownloadActive
    }

    var targetPickerLabel: String {
        if isPreparingTranslation, pendingDownloadPairKey == currentPairKey() {
            return "\(targetLanguage.menuTitle) …"
        }
        return languageRowTitle(for: targetLanguage)
    }

    var translationEmptyTitle: String {
        "Translation"
    }

    var translationEmptyMessage: String {
        if !isSourceLanguageManual, detectedSourceLanguage == nil {
            return "Translated text appears here as you speak. Your spoken language is detected automatically."
        }
        return "Translated text appears here as you speak."
    }

    var phase: WhisperTranscriptionService.Phase { service.phase }
    var confirmedText: String { service.confirmedText }
    var liveText: String { service.liveText }
    var fullTranscript: String { service.fullTranscript }
    var fullTranslation: String {
        let pending = liveTranslation.trimmingCharacters(in: .whitespacesAndNewlines)
        if pending.isEmpty { return confirmedTranslation }
        let separator = confirmedTranslation.isEmpty ? "" : " "
        return confirmedTranslation + separator + pending
    }
    var bufferEnergy: [Float] { service.bufferEnergy }
    var progress: Double { service.progress }
    var statusMessage: String { service.statusMessage }
    var isModelInstalled: Bool { service.isModelInstalled }
    var needsModelSetup: Bool {
        if case .error = service.phase { return true }
        return !service.isModelInstalled
    }

    var modelDisplayName: String { service.modelDisplayName }
    var modelSizeLabel: String { service.modelSizeLabel }
    var modelIdentifier: String { service.modelIdentifier }
    var modelMemoryNote: String {
        selectedModel.memoryNote(hasCompileCache: ModelCacheCleaner.hasCompilationCache())
    }

    var showCompileStorageNote: Bool {
        !service.isModelInstalled
    }
    var computeLabel: String { service.computeLabel }

    var isLoading: Bool { service.isBusy }

    /// First-time Neural Engine compile — full-screen "Installing Translate AI" UI.
    var showFullVoiceModelPrepareScreen: Bool {
        guard service.isModelInstalled else { return false }
        guard !service.isReady else { return false }
        guard !service.expectsFastLoad else { return false }
        guard !hasFinishedInitialWhisperLoad else { return false }
        switch service.phase {
        case .checkingModel, .downloading, .loading, .awaitingDownload:
            return true
        default:
            return false
        }
    }

    /// Cached compile on device — splash until Whisper is ready, then main UI.
    var showLaunchSplashWhileLoading: Bool {
        guard service.isModelInstalled else { return false }
        guard service.expectsFastLoad else { return false }
        guard !hasFinishedInitialWhisperLoad else { return false }
        return !service.isReady
    }

    var launchSplashStatusMessage: String {
        service.isBusy ? service.statusMessage : "Loading Translate AI"
    }

    private var hasFinishedInitialWhisperLoad = false
    private var whisperWasReady = false

    @Published private(set) var isPreparingRecording = false
    var isCheckingModel: Bool { service.isChecking }
    var canRecord: Bool {
        guard service.isModelInstalled else { return false }
        if case .error = service.phase { return false }
        if service.isBusy { return false }
        if isPreparingRecording { return false }
        return service.isReady
    }

    private func handleWhisperServiceUpdate() {
        objectWillChange.send()

        if !service.isBusy {
            whisperHeavyLoadPrepared = false
        }

        let ready = service.isReady
        if ready, !isRecording {
            MLXMemoryGate.apply(whisperActive: false)
        }
        if ready, !whisperWasReady {
            if !hasFinishedInitialWhisperLoad {
                hasFinishedInitialWhisperLoad = true
            }
            Task {
                // Let ANE compile memory settle before loading Kokoro on GPU.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard service.isReady, !service.isBusy, !service.isTranscribing else { return }
                await preloadNeuralVoiceWhenConcurrentSafe()
            }
        }
        whisperWasReady = ready
    }

    func onAppear() {
        isTranslationHostActive = true
        translationDebug("onAppear")
        if service.isModelInstalled, !service.isReady, !service.isBusy {
            service.prepareOnLaunch()
        }
        Task {
            await waitForWhisperIfLoading()
            await refreshLanguageAvailability()
            translationDebug("onAppear reconcile sessionAttached")
            await reconcileTranslationSession(reason: .sessionAttached)
            translationDebugState("onAppear done")
        }
    }

    /// Avoid competing with Whisper compile/load for CPU and memory at launch.
    private func waitForWhisperIfLoading() async {
        guard service.isModelInstalled else { return }
        while service.isBusy {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func reloadWhisperIfNeeded() {
        guard service.isModelInstalled else { return }
        guard !service.isReady, !service.isBusy else { return }
        service.prepareOnLaunch()
    }

    func onDisappear() {
        translationDebug("onDisappear suspend session")
        disableTranslationTTS()
        translationRecoveryTask?.cancel()
        suspendTranslationSession()
    }

    private func suspendTranslationSession() {
        translationDebug("suspendTranslationSession")
        isTranslationHostActive = false
        isExecutingTranslation = false
        translationPassEpoch += 1
        translationDebounceTask?.cancel()
        translationDebounceTask = nil
        translationPassNeedsRerun = false
        pendingTranslationPass = false
        releaseAttachedTranslationSession()
    }

    /// Lets a SwiftUI `Menu` finish dismissing before heavy `@Published` updates (avoids context-menu warnings).
    private func deferMenuDismissal() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    func toggleConversationDirection() {
        Task { @MainActor in
            translationDebug("toggleConversationDirection START")
            translationRebindInFlight = true

            if isRecording {
                translationDebug("toggle stopping recording first")
                await stop()
            }
            translationDebounceTask?.cancel()
            translationDebounceTask = nil

            if !isListeningUp {
                if !isSourceLanguageManual, let detected = detectedSourceLanguage {
                    sourceLanguage = detected
                }
                isSourceLanguageManual = true
            }

            swapConversationContentForDirectionFlip()
            conversationDirection = isListeningUp ? .listeningDown : .listeningUp

            preparedLanguagePair = nil
            cancelPendingPrepare()
            cancelActiveLanguagePrepare()
            endLanguageDownloadIndicator()
            isPreparingTranslation = false
            activePreparePairKey = nil
            translationPrepareError = nil

            await refreshLanguageAvailability()
            translationDebug("toggle reconcile directionFlip")
            await reconcileTranslationSession(reason: .directionFlip)

            translationRebindInFlight = false

            let hasTranscript = !confirmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !service.effectiveLiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if hasTranscript || pendingTranslationPass {
                translationDebug("toggle post-reconcile refresh immediate")
                requestTranslationRefresh(immediate: true)
            }

            translationDebugState("toggleConversationDirection END")
        }
    }

    /// Keeps each pane's visible text in place while swapping listen vs translate roles.
    private func swapConversationContentForDirectionFlip() {
        let transcriptConfirmed = confirmedText
        let transcriptLive = liveText
        let translationConfirmed = confirmedTranslation
        let translationLive = liveTranslation

        service.replaceTranscript(confirmed: translationConfirmed, live: translationLive)
        confirmedTranslation = transcriptConfirmed
        liveTranslation = transcriptLive

        translatedSegmentSources = []
        translatedSegmentTexts = []
        lastTranslationConfirmedLength = 0
        lastTranslatedInputSnapshot = ""
    }

    func selectSourceLanguage(_ language: TargetLanguage?) {
        Task { @MainActor in
            await deferMenuDismissal()
            if let language {
                isSourceLanguageManual = true
                sourceLanguage = language
                language.storeSource()
            } else {
                isSourceLanguageManual = false
            }

            if isRecording {
                await stop()
            }
            cancelPendingPrepare()
            cancelActiveLanguagePrepare()
            endLanguageDownloadIndicator()
            isPreparingTranslation = false
            activePreparePairKey = nil
            translationPrepareError = nil
            await refreshLanguageAvailability()
            await reconcileTranslationSession(
                reason: .sourceLanguageChange,
                clearTranslation: !isRecording
            )
        }
    }

    func selectTargetLanguage(_ language: TargetLanguage) {
        Task { @MainActor in
            await deferMenuDismissal()
            disableTranslationTTS(resetPlayedIndex: true)
            translationDebounceTask?.cancel()
            translationDebounceTask = nil

            if language != targetLanguage {
                targetLanguage = language
                language.store()
            }

            await handleTargetLanguageSelection(language)
            refreshSourcePairStatusesInBackground(for: language)
        }
    }

    private func handleTargetLanguageSelection(_ language: TargetLanguage) async {
        let pairSource = isListeningUp ? language : translationSourceLanguage
        let pairTarget = isListeningUp ? sourceLanguage : language
        let status = await TranslationLanguageService.pairStatus(from: pairSource, to: pairTarget)
        cachePairStatus(status, source: pairSource, target: pairTarget)

        let pairKey = currentPairKey(for: language)
        if pendingDownloadPairKey == pairKey, status == .supported {
            translationPrepareError = nil
            beginLanguagePrepare(for: language, triggeredFromSource: false, force: true)
            return
        }

        cancelPendingPrepare()
        translationDebounceTask?.cancel()
        activePreparePairKey = nil
        isPreparingTranslation = false
        translationPrepareError = nil

        await reconcileTranslationSession(
            reason: .targetLanguageChange,
            clearTranslation: !isRecording
        )
    }

    private func cancelPendingPrepare() {
        prepareStartTask?.cancel()
        prepareStartTask = nil
    }

    private func scheduleLanguagePrepare(for language: TargetLanguage, triggeredFromSource: Bool) {
        cancelPendingPrepare()
        prepareStartTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            beginLanguagePrepare(for: language, triggeredFromSource: triggeredFromSource)
        }
    }

    func downloadModel() {
        service.downloadAndLoadModel()
    }

    func cancelModelSetup() {
        service.cancelSetup()
    }

    func clearCompilerCache() {
        service.clearCompilationCache()
    }

    func toggleRecording() async {
        if isRecording {
            await stop()
        } else {
            await start()
        }
    }

    func start() async {
        guard !isRecording, service.isModelInstalled else { return }
        if case .error = service.phase { return }

        translationDebounceTask?.cancel()
        translationDebounceTask = nil
        translationSpeechRouter.stop()
        translationPassEpoch += 1

        isPreparingRecording = true
        defer { isPreparingRecording = false }

        await prepareMemoryForWhisperCompile()

        let concurrentNeuralRecording =
            isTranslationTTSEnabled
            && allowsConcurrentNeuralEngines
            && AudioRouteHelper.isHeadphonesConnected

        if translationSpeechRouter.neuralVoiceIsLoaded, !concurrentNeuralRecording {
            translationSpeechRouter.stopMLXAndUnload()
            MLXMemoryGate.softMemoryPressure()
        }

        guard await service.ensureLoadedForRecording() else { return }
        guard service.isReady else { return }

        confirmedTranslation = ""
        liveTranslation = ""
        resetTranslationProgress()
        resetTTSPlayedMarker()

        if isTranslationTTSEnabled {
            ttsNewTextOnlyMode = true
        }

        translationSpeechRouter.useSystemOnly = !concurrentNeuralRecording
        translationSpeechRouter.handleRecordingStateChanged(isRecording: true)

        isRecording = true
        translationDebug("start attach session recording=true")
        await ensureTranslationSessionActive(forceRebind: translationWorkContinuation == nil)
        translationDebugState("start after ensureTranslationSessionActive")
        let whisperLanguage: String? = if isListeningUp {
            targetLanguage.rawValue
        } else if isSourceLanguageManual {
            sourceLanguage.rawValue
        } else {
            nil
        }
        await service.startTranscription(language: whisperLanguage)
        if case .error = service.phase {
            isRecording = false
            translationSpeechRouter.useSystemOnly = false
            translationSpeechRouter.handleRecordingStateChanged(isRecording: false)
            await syncTranslationConfiguration(forceRebind: false)
        } else if !service.isTranscribing {
            isRecording = false
            translationSpeechRouter.useSystemOnly = false
            translationSpeechRouter.handleRecordingStateChanged(isRecording: false)
            await syncTranslationConfiguration(forceRebind: false)
        }
    }

    func stop() async {
        guard isRecording else { return }
        isRecording = false
        translationSpeechRouter.useSystemOnly = false
        translationSpeechRouter.handleRecordingStateChanged(isRecording: false)
        await service.stopTranscription()
        updateDetectedSourceIfNeeded()
        translationDebounceTask?.cancel()
        translationDebounceTask = nil
        await reconcileTranslationSession(reason: .recordingStopped)
    }

    func clear() {
        disableTranslationTTS(resetPlayedIndex: true)
        service.resetTranscript()
        confirmedTranslation = ""
        liveTranslation = ""
        resetTranslationProgress()
        preparedLanguagePair = nil
        releaseAttachedTranslationSession()
        isTranslationReady = true
        translationPrepareError = nil
        activePreparePairKey = nil
        isPreparingTranslation = false
        pendingDownloadPairKey = nil
        isSourceLanguageManual = false
        detectedSourceLanguage = nil
        sourceLanguage = .english
        cancelPendingPrepare()
        cancelActiveLanguagePrepare()
        endLanguageDownloadIndicator()
    }

    func toggleTranslationTTS() {
        if isTranslationTTSEnabled {
            disableTranslationTTS()
        } else {
            Task { await enableTranslationTTS() }
        }
    }

    private func enableTranslationTTS() async {
        NeuralVoiceLog.info(
            "enableTranslationTTS START engine=\(ttsEngineChoice.rawValue) language=\(activeTranslationLanguage.displayName) mlxLoaded=\(translationSpeechRouter.neuralVoiceIsLoaded) whisperReady=\(service.isReady) whisperBusy=\(service.isBusy)"
        )

        if ttsEngineChoice == .neural, !KokoroLanguageSupport.supportsNeuralVoice(activeTranslationLanguage) {
            NeuralVoiceLog.warn("neural not supported for \(activeTranslationLanguage.displayName)")
            showToast("Neural voice isn't available for \(activeTranslationLanguage.displayName). Using system voice.")
        }

        kokoroLoader.refreshInstalledState()
        if ttsEngineChoice == .neural, !KokoroModelLoader.validModelExists() {
            NeuralVoiceLog.error("neural model not installed")
            showToast("Download the neural voice model in Settings first.")
            return
        }

        if ttsEngineChoice == .neural {
            if isRecording, !AudioRouteHelper.isHeadphonesConnected {
                NeuralVoiceLog.info("enableTranslationTTS: stopping recording before neural load")
                await stop()
            }

            let recordingWithHeadphones = isRecording && AudioRouteHelper.isHeadphonesConnected
            if recordingWithHeadphones {
                if service.runsOnNeuralEngine {
                    NeuralVoiceLog.info("enableTranslationTTS: concurrent ANE+GPU (headphones + recording)")
                    guard await translationSpeechRouter.ensureNeuralVoiceReady(
                        for: activeTranslationLanguage,
                        activateAudioSession: false
                    ) else {
                        let detail = translationSpeechRouter.lastConfigureError
                            ?? "Check Settings or try again."
                        showToast("Neural voice isn't ready. \(detail)")
                        return
                    }
                } else {
                    NeuralVoiceLog.info("enableTranslationTTS: GPU Whisper — Apple TTS during recording")
                }
            } else {
                NeuralVoiceLog.info("enableTranslationTTS: prepareMemoryForNeuralPlayback")
                await prepareMemoryForNeuralPlayback()

                let activateSession = !isRecording
                NeuralVoiceLog.info("enableTranslationTTS: ensureNeuralVoiceReady activateSession=\(activateSession)")
                guard await translationSpeechRouter.ensureNeuralVoiceReady(
                    for: activeTranslationLanguage,
                    activateAudioSession: activateSession
                ) else {
                    let detail = translationSpeechRouter.lastConfigureError
                        ?? "Check Settings or try again."
                    NeuralVoiceLog.dumpState(
                        context: "enableTranslationTTS neural failed",
                        language: activeTranslationLanguage,
                        ttsEngine: ttsEngineChoice,
                        useSystemOnly: translationSpeechRouter.useSystemOnly,
                        mlxLoaded: translationSpeechRouter.neuralVoiceIsLoaded,
                        lastError: translationSpeechRouter.lastConfigureError
                    )
                    showToast("Neural voice isn't ready. \(detail)")
                    return
                }
            }
        } else {
            NeuralVoiceLog.info("enableTranslationTTS: configure Apple TTS")
            guard await translationSpeechRouter.configure(for: activeTranslationLanguage) else {
                showToast("Download a premium voice in Settings → Accessibility → Spoken Content → Voices")
                return
            }
        }

        NeuralVoiceLog.info("enableTranslationTTS: engine ready")

        if isRecording, !AudioRouteHelper.isHeadphonesConnected {
            await stop()
        }

        isTranslationTTSEnabled = true

        if isRecording, AudioRouteHelper.isHeadphonesConnected {
            ttsNewTextOnlyMode = true
            if allowsConcurrentNeuralEngines, translationSpeechRouter.neuralVoiceIsLoaded {
                translationSpeechRouter.useSystemOnly = false
            }
        } else {
            ttsNewTextOnlyMode = false
            NeuralVoiceLog.info("enableTranslationTTS: queueUnreadConfirmedSpeech")
            queueUnreadConfirmedSpeech()
        }

        NeuralVoiceLog.info("enableTranslationTTS DONE")
    }

    private func resetTTSPlayedMarker() {
        ttsPlayedEndIndex = 0
        ttsQueuedEndIndex = 0
    }

    private func disableTranslationTTS(resetPlayedIndex: Bool = false) {
        isTranslationTTSEnabled = false
        ttsNewTextOnlyMode = false
        translationSpeechRouter.stop()
        translationSpeechRouter.stopMLXAndUnload()
        if resetPlayedIndex {
            resetTTSPlayedMarker()
        } else {
            ttsQueuedEndIndex = ttsPlayedEndIndex
        }
        reloadWhisperIfNeeded()
    }

    private var confirmedTranslationUTF16Length: Int {
        (confirmedTranslation as NSString).length
    }

    private func queueUnreadConfirmedSpeech() {
        NeuralVoiceLog.info(
            "queueUnreadConfirmedSpeech enabled=\(isTranslationTTSEnabled) len=\(confirmedTranslationUTF16Length) played=\(ttsPlayedEndIndex) queued=\(ttsQueuedEndIndex)"
        )
        let totalLength = confirmedTranslationUTF16Length
        if totalLength < ttsPlayedEndIndex {
            ttsPlayedEndIndex = totalLength
        }
        ttsQueuedEndIndex = max(ttsQueuedEndIndex, ttsPlayedEndIndex)

        guard ttsQueuedEndIndex < totalLength else { return }

        let unread = (confirmedTranslation as NSString).substring(from: ttsQueuedEndIndex)
        guard !unread.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        translationSpeechRouter.speakSentences(
            from: unread,
            startingAt: ttsQueuedEndIndex,
            language: activeTranslationLanguage
        )
        ttsQueuedEndIndex = totalLength
    }

    private func handleConfirmedTranslationForTTS() {
        guard isTranslationTTSEnabled else { return }
        guard !isPreparingRecording else { return }
        guard !isApplyingTranslationBatch else { return }
        if isRecording, !ttsNewTextOnlyMode { return }

        let totalLength = confirmedTranslationUTF16Length
        ttsQueuedEndIndex = max(ttsQueuedEndIndex, ttsPlayedEndIndex)
        guard ttsQueuedEndIndex < totalLength else { return }

        queueUnreadConfirmedSpeech()
    }

    func refreshLanguageAvailability() async {
        if isListeningUp {
            languageStatuses = await TranslationLanguageService.statuses(from: targetLanguage.localeLanguage)
            sourcePairStatuses = await TranslationLanguageService.allPairStatuses(to: sourceLanguage)
        } else {
            languageStatuses = await TranslationLanguageService.statuses(
                from: translationSourceLanguage.localeLanguage
            )
            sourcePairStatuses = await TranslationLanguageService.allPairStatuses(to: targetLanguage)
        }
    }

    /// Refreshes source→target arrows without blocking the language menu dismiss animation.
    private func refreshSourcePairStatusesInBackground(for target: TargetLanguage) {
        Task {
            if isListeningUp {
                let outputLanguage = sourceLanguage
                let statuses = await TranslationLanguageService.allPairStatuses(to: outputLanguage)
                guard !Task.isCancelled, outputLanguage == sourceLanguage else { return }
                sourcePairStatuses = statuses
            } else {
                let statuses = await TranslationLanguageService.allPairStatuses(to: target)
                guard !Task.isCancelled, target == targetLanguage else { return }
                sourcePairStatuses = statuses
            }
        }
    }

    private func ensureCurrentPairReady(triggeredFromSource: Bool = false) async {
        let reason: TranslationReconcileReason = triggeredFromSource ? .sourceLanguageChange : .targetLanguageChange
        await reconcileTranslationSession(reason: reason, clearTranslation: !isRecording)
    }

    func onTranscriptUpdated() {
        if translationRebindInFlight {
            translationDebug("onTranscriptUpdated SKIP rebindInFlight")
            return
        }
        updateDetectedSourceIfNeeded()
        guard isTranslationReady, !isPreparingTranslation else {
            translationDebug("onTranscriptUpdated SKIP ready=\(isTranslationReady) preparing=\(isPreparingTranslation)")
            return
        }
        let trimmedConfirmed = confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLive = service.effectiveLiveText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedConfirmed.isEmpty || !trimmedLive.isEmpty else {
            translationDebug("onTranscriptUpdated SKIP empty input")
            return
        }
        let confirmedGrew = confirmedText.count > lastTranslationConfirmedLength
        lastTranslationConfirmedLength = confirmedText.count
        translationDebug("onTranscriptUpdated schedule immediate=\(confirmedGrew) confirmed=\(confirmedText.count) live=\(service.effectiveLiveText.count)")
        scheduleTranslationPass(immediate: confirmedGrew)
        if confirmedGrew {
            scheduleStallWatchdogCheck()
        }
    }

    private func updateDetectedSourceIfNeeded() {
        guard !isSourceLanguageManual else { return }

        let sample = confirmedText.isEmpty ? liveText : confirmedText
        guard let locale = LanguageDetector.localeLanguage(for: sample),
              let detected = TargetLanguage.matching(locale) else {
            return
        }

        guard detected != detectedSourceLanguage else { return }

        detectedSourceLanguage = detected
        sourceLanguage = detected

        Task {
            await refreshLanguageAvailability()
            if preparedLanguagePair != currentPairKey() {
                await reconcileTranslationSession(reason: .sourceLanguageChange)
            }
        }
    }

    private func scheduleTranslationPass(immediate: Bool = false) {
        guard isTranslationHostActive else {
            translationDebug("schedulePass SKIP hostInactive immediate=\(immediate)")
            return
        }
        guard !translationRebindInFlight else {
            pendingTranslationPass = true
            translationDebug("schedulePass DEFER rebindInFlight → pendingTranslationPass=true immediate=\(immediate)")
            return
        }
        guard isTranslationReady, !isPreparingTranslation else {
            translationDebug("schedulePass SKIP ready=\(isTranslationReady) preparing=\(isPreparingTranslation) immediate=\(immediate)")
            return
        }

        guard translationWorkContinuation != nil else {
            pendingTranslationPass = true
            translationDebug("schedulePass DEFER no continuation → pendingTranslationPass=true immediate=\(immediate)")
            return
        }

        translationDebounceTask?.cancel()
        let delayNanoseconds: UInt64 = if immediate {
            0
        } else if isRecording {
            450_000_000
        } else {
            300_000_000
        }

        translationDebug("schedulePass ENQUEUE delayMs=\(delayNanoseconds / 1_000_000) immediate=\(immediate)")

        translationDebounceTask = Task {
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled else {
                translationDebug("schedulePass debounce CANCELLED")
                return
            }
            translationDebug("schedulePass YIELD to continuation")
            translationWorkContinuation?.yield(())
        }
    }

    /// Runs inside `.translationTask` only — session is valid for the lifetime of this call.
    private func runSingleTranslationPass(session: TranslationSession) async {
        if translationPassRunning {
            translationPassNeedsRerun = true
            translationDebug("runSinglePass DEFER passRunning → needsRerun")
            return
        }

        translationPassRunning = true
        defer {
            translationPassRunning = false
            if translationPassNeedsRerun {
                translationPassNeedsRerun = false
                translationDebug("runSinglePass scheduling rerun")
                scheduleTranslationPass(immediate: false)
            }
        }

        guard !Task.isCancelled else {
            translationDebug("runSinglePass SKIP cancelled")
            return
        }
        guard isTranslationHostActive, isTranslationReady, !isPreparingTranslation else {
            translationDebug("runSinglePass SKIP host=\(isTranslationHostActive) ready=\(isTranslationReady) preparing=\(isPreparingTranslation)")
            return
        }
        guard !translationRebindInFlight else {
            translationDebug("runSinglePass SKIP rebindInFlight")
            return
        }

        let snapshot = translationInputSnapshot()
        guard snapshot != lastTranslatedInputSnapshot else {
            translationDebug("runSinglePass SKIP unchanged snapshot len=\(snapshot.count)")
            return
        }

        translationDebug("runSinglePass START snapLen=\(snapshot.count) lastSnapLen=\(lastTranslatedInputSnapshot.count)")
        await performTranslationWork(session: session)
        translationDebug("runSinglePass END confirmedTranslation=\(confirmedTranslation.count)ch liveTranslation=\(liveTranslation.count)ch")
    }

    private func translationInputSnapshot() -> String {
        confirmedText + "\u{1f}" + service.effectiveLiveText
    }

    private func scheduleTranslationRefresh() {
        scheduleTranslationPass(immediate: false)
    }

    private func requestTranslationRefresh(immediate: Bool = false) {
        translationDebug("requestTranslationRefresh immediate=\(immediate)")
        if immediate {
            lastTranslatedInputSnapshot = ""
            lastRefreshReconcileGeneration = reconcileGeneration
        }
        scheduleTranslationPass(immediate: immediate)
    }

    private func recoverTranslationSession(after error: Error) {
        guard isTranslationHostActive else { return }
        guard isTranslationReady, !isPreparingTranslation else { return }

        print("[Translation] error: \(error.localizedDescription)")

        translationRecoveryTask?.cancel()
        translationRecoveryGeneration += 1
        let recoveryGeneration = translationRecoveryGeneration

        translationRecoveryTask = Task {
            if isTranslationDaemonError(error) {
                showToast("Translation paused — reconnecting…")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            } else {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard !Task.isCancelled, recoveryGeneration == translationRecoveryGeneration else { return }
            guard isTranslationHostActive else { return }
            if translationWorkContinuation != nil {
                translationDebug("recover retry on live continuation")
                scheduleTranslationPass(immediate: true)
                return
            }
            translationDebug("recover reconcile stallRecovery")
            await reconcileTranslationSession(reason: .stallRecovery)
        }
    }

    private func isTranslationDaemonError(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        return text.contains("translationd")
            || text.contains("interrupted")
            || text.contains("connection")
            || text.contains("exited")
            || text.contains("crashed")
    }

    func runTranslationSession(session: TranslationSession) async {
        translationDebug("runTranslationSession ENTER")
        translationDebugState("runTranslationSession enter")
        guard isTranslationHostActive else {
            translationDebug("runTranslationSession EXIT hostInactive")
            return
        }
        guard translationConfiguration != nil else {
            translationDebug("runTranslationSession EXIT configNil")
            return
        }

        if !isTranslationReady {
            translationDebug("runTranslationSession runLanguagePrepare")
            await runLanguagePrepare(session: session)
            guard isTranslationHostActive, isTranslationReady else {
                translationDebug("runTranslationSession EXIT after prepare not ready")
                return
            }
        }

        if translationNeedsProbe {
            let pairKey = currentPairKey()
            translationDebug("runTranslationSession probe pairKey=\(pairKey) lastProbed=\(lastSuccessfullyProbedPairKey ?? "nil")")
            if lastSuccessfullyProbedPairKey == pairKey {
                translationNeedsProbe = false
                translationDebug("runTranslationSession probe SKIP cached pair")
            } else {
                let verified = await verifyTranslationSession(session)
                translationNeedsProbe = false
                translationDebug("runTranslationSession probe result=\(verified)")
                if verified {
                    lastSuccessfullyProbedPairKey = pairKey
                } else if !probeRecoveryAttempted, !translationRebindInFlight {
                    probeRecoveryAttempted = true
                    translationDebug("runTranslationSession probe FAIL → stallRecovery reconcile")
                    await reconcileTranslationSession(reason: .stallRecovery)
                    return
                } else if !verified, !translationRebindInFlight {
                    isTranslationReady = false
                    translationPrepareError = "Translation unavailable. Tap Try Again."
                    translationDebug("runTranslationSession probe FAIL → translation unavailable")
                    return
                } else {
                    translationDebug("runTranslationSession probe FAIL during rebind → continue to stream")
                }
            }
        }

        let (stream, continuation) = AsyncStream<Void>.makeStream()
        translationWorkContinuation = continuation
        translationDebug("runTranslationSession stream BOUND hadPending=\(pendingTranslationPass)")
        defer {
            translationDebug("runTranslationSession stream TEARDOWN")
            continuation.finish()
            translationWorkContinuation = nil
            translationPassRunning = false
        }

        let hadPendingPass = pendingTranslationPass
        pendingTranslationPass = false

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                let needsInitial = hadPendingPass || self.lastTranslatedInputSnapshot != self.translationInputSnapshot()
                self.translationDebug("runTranslationSession consumer START needsInitial=\(needsInitial) hadPending=\(hadPendingPass)")
                if needsInitial {
                    await self.runSingleTranslationPass(session: session)
                }
                for await _ in stream {
                    guard !Task.isCancelled else {
                        self.translationDebug("runTranslationSession consumer CANCELLED")
                        return
                    }
                    self.translationDebug("runTranslationSession consumer YIELD received")
                    await self.runSingleTranslationPass(session: session)
                }
                self.translationDebug("runTranslationSession consumer END stream finished")
            }

            group.addTask {
                try? await Task.sleep(for: .seconds(86400 * 7))
            }

            await group.next()
            group.cancelAll()
        }
        translationDebug("runTranslationSession EXIT")
    }

    func runLanguagePrepare(session: TranslationSession) async {
        guard isTranslationHostActive else { return }
        guard translationConfiguration != nil else { return }
        guard !isTranslationReady else { return }
        guard !languagePrepareInFlight else { return }

        let pairKey = currentPairKey()
        guard activePreparePairKey == pairKey || pendingDownloadPairKey == pairKey else { return }

        languagePrepareInFlight = true
        activePreparePairKey = pairKey
        isPreparingTranslation = true
        translationPrepareError = nil
        translationDebounceTask?.cancel()

        defer {
            languagePrepareInFlight = false
        }

        do {
            try await session.prepareTranslation()
            await reconcileTranslationSession(reason: .downloadComplete)
        } catch {
            isPreparingTranslation = false
            activePreparePairKey = nil
            endLanguageDownloadIndicator()

            let pairSource = translationPairSourceLanguage
            let pairTarget = translationPairTargetLanguage
            let status = await TranslationLanguageService.pairStatus(from: pairSource, to: pairTarget)
            cachePairStatus(status, source: pairSource, target: pairTarget)

            if status == .installed {
                await reconcileTranslationSession(reason: .downloadComplete)
            } else if isUserCancelledDownload(error) {
                translationPrepareError = nil
                isTranslationReady = false
                translationConfiguration = nil
            } else {
                isTranslationReady = false
                translationConfiguration = nil
                translationPrepareError = "Download interrupted. Tap Try Again."
            }
        }
    }

    private func performTranslationWork(session: TranslationSession) async {
        guard isTranslationHostActive else {
            translationDebug("performWork SKIP hostInactive")
            return
        }
        guard isTranslationReady, !isPreparingTranslation else {
            translationDebug("performWork SKIP ready=\(isTranslationReady) preparing=\(isPreparingTranslation)")
            return
        }
        guard !Task.isCancelled else {
            translationDebug("performWork SKIP cancelled")
            return
        }

        let epoch = translationPassEpoch
        func isStale() -> Bool {
            epoch != translationPassEpoch || Task.isCancelled || !isTranslationHostActive
        }

        isExecutingTranslation = true
        defer { isExecutingTranslation = false }
        isApplyingTranslationBatch = true
        defer {
            isApplyingTranslationBatch = false
            if isTranslationTTSEnabled {
                handleConfirmedTranslationForTTS()
            }
        }

        let confirmed = confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let live = service.effectiveLiveText

        guard !confirmed.isEmpty || !live.isEmpty else {
            translationDebug("performWork SKIP empty input")
            confirmedTranslation = ""
            liveTranslation = ""
            resetTranslationProgress()
            lastTranslatedInputSnapshot = ""
            return
        }

        if translationPairIsSameLanguage {
            translationDebug("performWork passthrough same language")
            confirmedTranslation = confirmed
            liveTranslation = live
            translatedSegmentSources = TTSSentenceSplitter.segments(in: confirmed, baseOffset: 0).map(\.text)
            translatedSegmentTexts = translatedSegmentSources
            lastTranslatedInputSnapshot = translationInputSnapshot()
            return
        }

        translationDebug("performWork translate confirmed=\(confirmed.count)ch live=\(live.count)ch segments pending")

        do {
            let segments = TTSSentenceSplitter.segments(in: confirmed, baseOffset: 0)
            pruneStaleTranslations(for: segments)

            if live.isEmpty {
                liveTranslation = ""
            } else {
                guard !isStale() else {
                    translationDebug("performWork STALE before live translate")
                    return
                }
                translationDebug("performWork translating live len=\(live.count)")
                liveTranslation = try await session.translate(live).targetText
                translationDebug("performWork live result len=\(liveTranslation.count)")
                guard !isStale() else {
                    translationDebug("performWork STALE after live translate")
                    return
                }
            }

            while translatedSegmentTexts.count < segments.count {
                guard !isStale() else {
                    translationDebug("performWork STALE during segments idx=\(translatedSegmentTexts.count)")
                    return
                }
                let index = translatedSegmentTexts.count
                let segment = segments[index]
                translationDebug("performWork segment \(index + 1)/\(segments.count) len=\(segment.text.count)")
                let translated = try await session.translate(segment.text).targetText
                guard !isStale() else {
                    translationDebug("performWork STALE after segment \(index)")
                    return
                }

                let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                translatedSegmentSources.append(segment.text)
                translatedSegmentTexts.append(trimmed)
                confirmedTranslation = translatedSegmentTexts.joined(separator: " ")
            }

            lastTranslatedInputSnapshot = translationInputSnapshot()
            translationDebug("performWork OK confirmedTranslation=\(confirmedTranslation.count)ch")
        } catch {
            translationDebug("performWork ERROR \(error.localizedDescription)")
            guard !Task.isCancelled else { return }
            guard isTranslationReady, !isPreparingTranslation else { return }
            if isSessionInvalidatedError(error) {
                translationDebug("performWork ERROR session invalidated — no recovery")
                return
            }
            recoverTranslationSession(after: error)
        }
    }

    private func resetTranslationProgress() {
        translatedSegmentSources = []
        translatedSegmentTexts = []
        lastTranslationConfirmedLength = 0
        lastTranslatedInputSnapshot = ""
    }

    private func pruneStaleTranslations(for segments: [TTSSentenceSplitter.Segment]) {
        let sources = segments.map(\.text)
        var matchCount = 0
        while matchCount < translatedSegmentSources.count,
              matchCount < sources.count,
              translatedSegmentSources[matchCount] == sources[matchCount] {
            matchCount += 1
        }

        guard matchCount < translatedSegmentSources.count else { return }

        translatedSegmentSources = Array(translatedSegmentSources.prefix(matchCount))
        translatedSegmentTexts = Array(translatedSegmentTexts.prefix(matchCount))
        confirmedTranslation = translatedSegmentTexts.joined(separator: " ")
    }

    func retryLanguageDownload() {
        translationPrepareError = nil
        Task {
            await reconcileTranslationSession(reason: .downloadComplete)
        }
    }

    private func cancelActiveLanguagePrepare() {
        languagePrepareInFlight = false
        activePreparePairKey = nil
    }

    func reconcileTranslationSession(
        reason: TranslationReconcileReason,
        clearTranslation: Bool = false
    ) async {
        translationDebug("reconcile START reason=\(reason) clear=\(clearTranslation)")
        guard isTranslationHostActive else {
            translationDebug("reconcile SKIP hostInactive")
            return
        }

        translationDebounceTask?.cancel()
        translationPrepareError = nil

        if translationPairIsSameLanguage {
            translationDebug("reconcile same language pair — release session")
            let pairKey = currentPairKey()
            preparedLanguagePair = pairKey
            isTranslationReady = true
            isPreparingTranslation = false
            activePreparePairKey = nil
            releaseAttachedTranslationSession()
            if clearTranslation {
                confirmedTranslation = ""
                liveTranslation = ""
            }
            resetTranslationProgress()
            return
        }

        let pairSource = translationPairSourceLanguage
        let pairTarget = translationPairTargetLanguage
        let status = await TranslationLanguageService.pairStatus(from: pairSource, to: pairTarget)
        cachePairStatus(status, source: pairSource, target: pairTarget)

        let desiredPairKey = currentPairKey()
        let pairChanged = preparedLanguagePair != desiredPairKey
        translationDebug("reconcile pair \(pairSource.rawValue)->\(pairTarget.rawValue) status=\(status) pairChanged=\(pairChanged) key=\(desiredPairKey)")

        switch status {
        case .unsupported:
            cancelActiveLanguagePrepare()
            endLanguageDownloadIndicator()
            isTranslationReady = false
            isPreparingTranslation = false
            preparedLanguagePair = nil
            translationConfiguration = nil
            translationPrepareError =
                "\(translationPairTargetLanguage.displayName) isn't supported for translation on this device."
        case .supported:
            cancelActiveLanguagePrepare()
            isTranslationReady = false
            isPreparingTranslation = false
            preparedLanguagePair = nil
            if clearTranslation, !isRecording {
                confirmedTranslation = ""
                liveTranslation = ""
                resetTranslationProgress()
            }
            let triggeredFromSource = reason == .sourceLanguageChange
            let prepareLanguage = isListeningUp && triggeredFromSource ? sourceLanguage : targetLanguage
            if reason == .downloadComplete {
                beginLanguagePrepare(
                    for: prepareLanguage,
                    triggeredFromSource: languageDownloadOnSource,
                    force: true
                )
            } else {
                scheduleLanguagePrepare(for: prepareLanguage, triggeredFromSource: triggeredFromSource)
            }
        case .installed:
            cancelActiveLanguagePrepare()
            endLanguageDownloadIndicator()
            await activateInstalledTranslationPair(
                desiredPairKey: desiredPairKey,
                pairChanged: pairChanged,
                clearTranslation: clearTranslation,
                reason: reason
            )
        @unknown default:
            translationDebug("reconcile unknown status")
            isTranslationReady = false
            isPreparingTranslation = false
            preparedLanguagePair = nil
            translationConfiguration = nil
        }
        translationDebugState("reconcile END reason=\(reason)")
    }

    private func activateInstalledTranslationPair(
        desiredPairKey: String,
        pairChanged: Bool,
        clearTranslation: Bool,
        reason: TranslationReconcileReason
    ) async {
        translationDebug("activateInstalled reason=\(reason) pairChanged=\(pairChanged) forceRebind key=\(desiredPairKey)")
        if clearTranslation, !isRecording {
            confirmedTranslation = ""
            liveTranslation = ""
        }

        let forceRebind = pairChanged
            || reason == .directionFlip
            || reason == .targetLanguageChange
            || reason == .sourceLanguageChange
            || reason == .downloadComplete
            || reason == .stallRecovery

        if forceRebind {
            resetTranslationProgress()
            lastTranslatedInputSnapshot = ""
        }

        if reason == .directionFlip {
            translationNeedsProbe = false
            lastSuccessfullyProbedPairKey = desiredPairKey
            probeRecoveryAttempted = false
        } else if pairChanged || reason == .downloadComplete {
            lastSuccessfullyProbedPairKey = nil
            translationNeedsProbe = true
            probeRecoveryAttempted = false
        }

        preparedLanguagePair = desiredPairKey
        isTranslationReady = true
        isPreparingTranslation = false
        activePreparePairKey = nil
        translationPrepareError = nil

        reconcileGeneration += 1
        translationPassEpoch += 1

        if shouldKeepTranslationSessionAlive() {
            await syncTranslationConfiguration(forceRebind: forceRebind)
        } else {
            translationDebug("activateInstalled skip attach at idle key=\(desiredPairKey)")
            if translationConfiguration != nil || translationWorkContinuation != nil {
                await tearDownTranslationSessionForRebind()
            } else {
                translationDebindTaskCleanup()
            }
            attachedTranslationPairKey = desiredPairKey
        }
        translationDebugState("activateInstalled after sync")

        if reason == .downloadComplete {
            showToast("Download complete")
        }

        if reason != .directionFlip {
            let hasTranscript = !confirmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !service.effectiveLiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if hasTranscript || reason != .sessionAttached {
                requestTranslationRefresh(immediate: true)
            }
        }
    }

    private func verifyTranslationSession(_ session: TranslationSession) async -> Bool {
        guard !translationPairIsSameLanguage else {
            translationDebug("probe SKIP same language")
            return true
        }

        let sample = confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let live = service.effectiveLiveText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty || !live.isEmpty else {
            translationDebug("probe SKIP empty transcript")
            return true
        }

        let sampleText = sample.isEmpty ? live : sample
        if let locale = LanguageDetector.localeLanguage(for: sampleText),
           let detected = TargetLanguage.matching(locale),
           detected != translationPairSourceLanguage {
            translationDebug("probe SKIP language mismatch detected=\(detected.rawValue) expectedSource=\(translationPairSourceLanguage.rawValue)")
            return true
        }

        let probeText: String
        if sample.count >= 2 {
            probeText = String(sample.prefix(12))
        } else {
            probeText = sample.isEmpty ? live : sample
        }

        translationDebug("probe translate \"\(probeText.prefix(20))\" pair=\(translationPairSourceLanguage.rawValue)->\(translationPairTargetLanguage.rawValue)")

        do {
            _ = try await session.translate(probeText).targetText
            translationDebug("probe OK")
            return true
        } catch {
            translationDebug("probe FAIL \(error.localizedDescription)")
            print("[Translation] probe failed: \(error.localizedDescription)")
            return false
        }
    }

    private func scheduleStallWatchdogCheck() {
        guard isRecording, isTranslationReady, !isPreparingTranslation else { return }

        stallWatchdogTask?.cancel()
        let snapshotAtSchedule = translationInputSnapshot()
        guard !snapshotAtSchedule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let generationAtSchedule = reconcileGeneration
        stallWatchdogTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            guard isRecording, isTranslationReady, !isPreparingTranslation else { return }
            guard !stallRecoveryActive else { return }
            guard reconcileGeneration == generationAtSchedule else { return }

            let currentSnapshot = translationInputSnapshot()
            guard currentSnapshot == snapshotAtSchedule else { return }
            guard lastTranslatedInputSnapshot != currentSnapshot else { return }

            stallRecoveryActive = true
            await reconcileTranslationSession(reason: .stallRecovery)
            stallRecoveryActive = false
        }
    }

    private func preparePairSource(
        for language: TargetLanguage,
        triggeredFromSource: Bool
    ) -> TargetLanguage {
        if isListeningUp {
            return triggeredFromSource ? targetLanguage : language
        }
        return translationSourceLanguage
    }

    private func preparePairTarget(
        for language: TargetLanguage,
        triggeredFromSource: Bool
    ) -> TargetLanguage {
        if isListeningUp {
            return triggeredFromSource ? language : sourceLanguage
        }
        return language
    }

    private func languagePrepareConfiguration(
        for language: TargetLanguage,
        triggeredFromSource: Bool
    ) -> TranslationSession.Configuration {
        if isListeningUp {
            if triggeredFromSource {
                return TranslationSession.Configuration(
                    source: targetLanguage.localeLanguage,
                    target: language.localeLanguage
                )
            }
            return TranslationSession.Configuration(
                source: language.localeLanguage,
                target: sourceLanguage.localeLanguage
            )
        }
        return TranslationSession.Configuration(
            source: translationSourceLanguage.localeLanguage,
            target: language.localeLanguage
        )
    }

    private func beginLanguagePrepare(for language: TargetLanguage, triggeredFromSource: Bool, force: Bool = false) {
        translationDebounceTask?.cancel()
        translationPrepareError = nil

        let config = languagePrepareConfiguration(for: language, triggeredFromSource: triggeredFromSource)
        let prepareSource = preparePairSource(for: language, triggeredFromSource: triggeredFromSource)
        let prepareTarget = preparePairTarget(for: language, triggeredFromSource: triggeredFromSource)
        if prepareSource == prepareTarget {
            confirmedTranslation = ""
            liveTranslation = ""
            resetTranslationProgress()
            preparedLanguagePair = currentPairKey(for: language)
            isTranslationReady = true
            isPreparingTranslation = false
            activePreparePairKey = nil
            releaseAttachedTranslationSession()
            cancelActiveLanguagePrepare()
            endLanguageDownloadIndicator()
            return
        }

        let pairKey = currentPairKey(for: language)
        if pendingDownloadPairKey == pairKey, !force {
            return
        }
        if isPreparingTranslation, activePreparePairKey == pairKey, !force {
            return
        }

        if !isRecording {
            confirmedTranslation = ""
            liveTranslation = ""
            resetTranslationProgress()
        }
        preparedLanguagePair = nil
        translationDebounceTask?.cancel()

        isTranslationReady = false
        isPreparingTranslation = true
        activePreparePairKey = pairKey
        pendingDownloadPairKey = pairKey
        languageDownloadOnSource = triggeredFromSource

        attachedTranslationPairKey = pairKey
        translationSessionHostGeneration += 1
        translationConfiguration = config
    }

    private func isUserCancelledDownload(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == CocoaError.userCancelled.rawValue {
            return true
        }
        if nsError.domain == "TranslationErrorDomain", nsError.code == 16 {
            return true
        }
        return false
    }

    private func showToast(_ message: String) {
        toastMessage = message
        toastDismissTask?.cancel()
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            toastMessage = nil
        }
    }

    private func endLanguageDownloadIndicator() {
        pendingDownloadPairKey = nil
    }

    private func activeTranslationConfiguration() -> TranslationSession.Configuration {
        TranslationSession.Configuration(
            source: translationPairSourceLanguage.localeLanguage,
            target: translationPairTargetLanguage.localeLanguage
        )
    }

    private func shouldKeepTranslationSessionAlive() -> Bool {
        if !isTranslationHostActive { return false }
        if isPreparingTranslation { return true }
        if isRecording { return true }
        if translationPairIsSameLanguage { return false }

        let hasTranscript = !confirmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !service.effectiveLiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasTranscript { return true }

        let hasTranslation = !confirmedTranslation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !liveTranslation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let alive = hasTranslation
        if !alive {
            translationDebug("shouldKeepSessionAlive=false (idle empty)")
        }
        return alive
    }

    private func releaseAttachedTranslationSession() {
        translationDebug("releaseAttachedTranslationSession")
        translationDebindTaskCleanup()
        translationWorkContinuation?.finish()
        translationWorkContinuation = nil
        attachedTranslationPairKey = nil
        translationConfiguration = nil
    }

    private func isSessionInvalidatedError(_ error: Error) -> Bool {
        let text = error.localizedDescription.lowercased()
        return text.contains("disappeared")
            || text.contains("has already been cancelled")
            || text.contains("not supported")
    }

    /// Waits for in-flight translation, clears config, and lets SwiftUI tear down `.translationTask`.
    private func tearDownTranslationSessionForRebind() async {
        translationDebug("tearDownForRebind START")
        translationDebindTaskCleanup()
        translationPassEpoch += 1
        translationWorkContinuation?.finish()
        translationWorkContinuation = nil

        for _ in 0 ..< 120 {
            if !translationPassRunning && !isExecutingTranslation { break }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        attachedTranslationPairKey = nil
        translationConfiguration = nil

        await Task.yield()
        try? await Task.sleep(nanoseconds: 150_000_000)
        translationDebug("tearDownForRebind END passRunning=\(translationPassRunning) executing=\(isExecutingTranslation)")
    }

    private func translationDebindTaskCleanup() {
        translationDebounceTask?.cancel()
        translationDebounceTask = nil
        translationRecoveryTask?.cancel()
        stallWatchdogTask?.cancel()
    }

    private func syncTranslationConfiguration(forceRebind: Bool) async {
        translationDebug("syncConfig START forceRebind=\(forceRebind)")
        guard shouldKeepTranslationSessionAlive() else {
            translationDebug("syncConfig RELEASE (should not keep alive)")
            if translationConfiguration != nil || translationWorkContinuation != nil {
                translationPassEpoch += 1
            }
            releaseAttachedTranslationSession()
            return
        }

        let pairKey = currentPairKey()
        if !forceRebind,
           attachedTranslationPairKey == pairKey,
           translationConfiguration != nil,
           translationWorkContinuation != nil {
            translationDebug("syncConfig SKIP unchanged key=\(pairKey) continuation live")
            return
        }

        if translationConfiguration != nil || translationWorkContinuation != nil {
            translationDebug("syncConfig tearDown existing before attach key=\(pairKey) config=\(translationConfiguration != nil) continuation=\(translationWorkContinuation != nil)")
            await tearDownTranslationSessionForRebind()
        } else {
            translationDebug("syncConfig fast path cleanup key=\(pairKey)")
            translationDebindTaskCleanup()
            translationPassEpoch += 1
        }

        attachedTranslationPairKey = pairKey
        translationSessionHostGeneration += 1
        translationConfiguration = activeTranslationConfiguration()
        translationDebug("syncConfig ATTACHED key=\(pairKey) configSet=true hostGen=\(translationSessionHostGeneration)")
    }

    private func ensureTranslationSessionActive(forceRebind: Bool = false) async {
        translationDebug("ensureTranslationSessionActive forceRebind=\(forceRebind)")
        guard isTranslationHostActive else {
            translationDebug("ensureTranslationSessionActive SKIP hostInactive")
            return
        }
        guard isTranslationReady, !isPreparingTranslation else {
            translationDebug("ensureTranslationSessionActive SKIP ready=\(isTranslationReady) preparing=\(isPreparingTranslation)")
            return
        }
        await syncTranslationConfiguration(forceRebind: forceRebind)
        await waitForTranslationStreamIfNeeded()
    }

    /// Waits briefly for `.translationTask` to bind the work stream; restarts session if it never appears.
    private func waitForTranslationStreamIfNeeded() async {
        guard shouldKeepTranslationSessionAlive() else { return }
        guard translationWorkContinuation == nil else { return }

        for _ in 0 ..< 24 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if translationWorkContinuation != nil { return }
        }

        translationDebug("waitForTranslationStream RESTART — continuation never bound")
        await tearDownTranslationSessionForRebind()
        attachedTranslationPairKey = nil
        translationSessionHostGeneration += 1
        await syncTranslationConfiguration(forceRebind: true)
        await waitForTranslationStreamAfterHostRestart()
    }

    /// Gives SwiftUI one frame plus a short delay after host `.id` changes before checking the stream.
    private func waitForTranslationStreamAfterHostRestart() async {
        guard shouldKeepTranslationSessionAlive() else { return }
        guard translationWorkContinuation == nil else { return }

        for _ in 0 ..< 40 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if translationWorkContinuation != nil {
                translationDebug("waitForTranslationStreamAfterHostRestart bound")
                flushPendingTranslationPassIfNeeded()
                return
            }
        }
        translationDebug("waitForTranslationStreamAfterHostRestart still no continuation")
    }

    private func flushPendingTranslationPassIfNeeded() {
        guard pendingTranslationPass else { return }
        guard translationWorkContinuation != nil else { return }
        translationDebug("flushPendingTranslationPass")
        requestTranslationRefresh(immediate: true)
    }

    private func cachePairStatus(
        _ status: LanguageAvailability.Status,
        source: TargetLanguage,
        target: TargetLanguage
    ) {
        if isListeningUp {
            languageStatuses[target] = status
            sourcePairStatuses[source] = status
        } else {
            languageStatuses[target] = status
            sourcePairStatuses[source] = status
        }
    }

    private func currentPairKey(for language: TargetLanguage? = nil) -> String {
        let pairSource: TargetLanguage
        let pairTarget: TargetLanguage
        if let language {
            if isListeningUp {
                pairSource = language
                pairTarget = sourceLanguage
            } else {
                pairSource = translationSourceLanguage
                pairTarget = language
            }
        } else {
            pairSource = translationPairSourceLanguage
            pairTarget = translationPairTargetLanguage
        }
        return languagePairKey(
            source: pairSource.localeLanguage,
            target: pairTarget.localeLanguage
        )
    }

    private func languagePairKey(source: Locale.Language, target: Locale.Language) -> String {
        "\(source.maximalIdentifier)->\(target.maximalIdentifier)"
    }

    private func translationDebug(_ message: String, function: String = #function) {
        TranslationDebug.log(message, function: function)
    }

    private func translationDebugState(_ context: String) {
        let snap = translationInputSnapshot()
        let preview = snap
            .prefix(48)
            .replacingOccurrences(of: "\u{1f}", with: "|")
            .replacingOccurrences(of: "\n", with: " ")
        TranslationDebug.logState(
            context,
            direction: isListeningUp ? "up" : "down",
            recording: isRecording,
            rebindInFlight: translationRebindInFlight,
            pairSource: translationPairSourceLanguage.rawValue,
            pairTarget: translationPairTargetLanguage.rawValue,
            pairKey: currentPairKey(),
            attachedKey: attachedTranslationPairKey,
            preparedKey: preparedLanguagePair,
            isReady: isTranslationReady,
            isPreparing: isPreparingTranslation,
            needsProbe: translationNeedsProbe,
            hasConfig: translationConfiguration != nil,
            hasContinuation: translationWorkContinuation != nil,
            pendingPass: pendingTranslationPass,
            passRunning: translationPassRunning,
            executing: isExecutingTranslation,
            epoch: translationPassEpoch,
            reconcileGen: reconcileGeneration,
            hostActive: isTranslationHostActive,
            sameLanguage: translationPairIsSameLanguage,
            confirmedChars: confirmedText.count,
            liveChars: service.effectiveLiveText.count,
            snapshotChars: snap.count,
            lastSnapshotChars: lastTranslatedInputSnapshot.count,
            snapshotPreview: String(preview),
            error: translationPrepareError
        )
    }
}
