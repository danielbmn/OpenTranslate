import Combine
import Foundation
import SwiftUI
import Translation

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
    @Published private(set) var isPreparingTranslation = false
    @Published private(set) var isTranslationReady = true
    @Published private(set) var translationPrepareError: String?
    @Published private(set) var languageStatuses: [TargetLanguage: LanguageAvailability.Status] = [:]
    @Published private(set) var sourcePairStatuses: [TargetLanguage: LanguageAvailability.Status] = [:]
    @Published private(set) var languageDownloadOnSource = false
    @Published private(set) var downloadProgressValue: Double = 0
    @Published private(set) var toastMessage: String?
    @Published private(set) var isTranslationTTSEnabled = false
    @Published private(set) var ttsPlayedEndIndex = 0

    private(set) var service: WhisperTranscriptionService
    private let speechService = SpeechSynthesisService()
    private var ttsNewTextOnlyMode = false
    private var ttsQueuedEndIndex = 0
    private var cancellables = Set<AnyCancellable>()
    private var translationDebounceTask: Task<Void, Never>?
    private var downloadPollTask: Task<Void, Never>?
    private var downloadProgressTask: Task<Void, Never>?
    private var prepareStartTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var translationHeartbeatTask: Task<Void, Never>?
    private var preparedLanguagePair: String?
    private var activePreparePairKey: String?
    private var pendingDownloadPairKey: String?
    private var detectedSourceLanguage: TargetLanguage?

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
                self?.objectWillChange.send()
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
            .sink { language in
                language.store()
            }
            .store(in: &cancellables)

        speechService.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        speechService.onUtteranceFinished = { [weak self] endOffset in
            guard let self else { return }
            ttsPlayedEndIndex = max(ttsPlayedEndIndex, endOffset)
        }

        $confirmedTranslation
            .dropFirst()
            .sink { [weak self] translation in
                guard let self else { return }
                if translation.isEmpty {
                    resetTTSPlayedMarker()
                }
                handleConfirmedTranslationForTTS()
            }
            .store(in: &cancellables)

        service.prepareOnLaunch()
    }

    var ttsSpeakingRange: NSRange? { speechService.speakingRange }

    /// Spoken language used for translation pairing (auto-detected unless user overrides).
    var translationSourceLanguage: TargetLanguage {
        if isSourceLanguageManual {
            return sourceLanguage
        }
        return detectedSourceLanguage ?? sourceLanguage
    }

    var sourcePickerLabel: String {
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
        if translationSourceLanguage == targetLanguage {
            return .installed
        }
        if let status = languageStatuses[targetLanguage] {
            return status
        }
        return sourcePairStatuses[translationSourceLanguage] ?? .supported
    }

    func sourceRowTitle(for language: TargetLanguage) -> String {
        rowTitle(for: language, status: sourcePairStatuses[language] ?? .supported)
    }

    func languageRowTitle(for language: TargetLanguage) -> String {
        rowTitle(for: language, status: languageStatuses[language] ?? .supported)
    }

    func languageDownloadProgress(forSource: Bool) -> Double? {
        guard isLanguageDownloadActive, languageDownloadOnSource == forSource else { return nil }
        return downloadProgressValue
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

    var isPreparingVoiceModel: Bool {
        switch service.phase {
        case .checkingModel, .downloading, .loading:
            return true
        default:
            return false
        }
    }

    var isDownloadingLanguage: Bool {
        isLanguageDownloadActive
    }

    var targetPickerLabel: String {
        languageRowTitle(for: targetLanguage)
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
        !ModelCacheCleaner.hasCompilationCache()
    }
    var computeLabel: String { service.computeLabel }

    var isLoading: Bool { service.isBusy }
    var isCheckingModel: Bool { service.isChecking }
    var canRecord: Bool {
        service.isReady && !isLoading && {
            if case .error = service.phase { return false }
            return true
        }()
    }

    func onAppear() {
        service.prepareOnLaunch()
        Task { await refreshLanguageAvailability() }
    }

    func selectSourceLanguage(_ language: TargetLanguage?) {
        if let language {
            isSourceLanguageManual = true
            sourceLanguage = language
            language.storeSource()
        } else {
            isSourceLanguageManual = false
        }

        Task {
            if isRecording {
                await stop()
            }
            cancelPendingPrepare()
            stopDownloadStatusPolling()
            stopDownloadProgressEstimation()
            isPreparingTranslation = false
            activePreparePairKey = nil
            translationPrepareError = nil
            await refreshLanguageAvailability()
            await ensureCurrentPairReady(triggeredFromSource: true)
        }
    }

    func selectTargetLanguage(_ language: TargetLanguage) {
        disableTranslationTTS(resetPlayedIndex: true)

        if language != targetLanguage {
            targetLanguage = language
            language.store()
        }

        Task {
            await handleTargetLanguageSelection(language)
        }
    }

    private func handleTargetLanguageSelection(_ language: TargetLanguage) async {
        let status = await TranslationLanguageService.pairStatus(from: translationSourceLanguage, to: language)
        if languageStatuses[language] != status {
            languageStatuses[language] = status
        }
        if sourcePairStatuses[translationSourceLanguage] != status {
            sourcePairStatuses[translationSourceLanguage] = status
        }

        let pairKey = currentPairKey(for: language)
        if pendingDownloadPairKey == pairKey, status == .supported {
            translationPrepareError = nil
            beginLanguagePrepare(for: language, triggeredFromSource: false, force: true)
            return
        }

        cancelPendingPrepare()
        translationDebounceTask?.cancel()
        activePreparePairKey = nil
        translationPrepareError = nil

        if preparedLanguagePair == pairKey, isTranslationReady {
            applyTargetLanguage(language, clearTranslation: !isRecording)
            return
        }

        switch status {
        case .installed:
            stopDownloadStatusPolling()
            stopDownloadProgressEstimation()
            isPreparingTranslation = false
            pendingDownloadPairKey = nil
            applyTargetLanguage(language, clearTranslation: !isRecording)
            scheduleTranslationRefresh()
        case .supported:
            applyTargetLanguage(language, clearTranslation: !isRecording)
            scheduleLanguagePrepare(for: language, triggeredFromSource: false)
        case .unsupported:
            stopDownloadStatusPolling()
            stopDownloadProgressEstimation()
            pendingDownloadPairKey = nil
            applyTargetLanguage(language, clearTranslation: !isRecording)
            translationPrepareError = "\(language.displayName) isn't supported for translation on this device."
        @unknown default:
            applyTargetLanguage(language, clearTranslation: !isRecording)
        }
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
        guard !isRecording, canRecord else { return }

        confirmedTranslation = ""
        liveTranslation = ""
        resetTTSPlayedMarker()

        if isTranslationTTSEnabled, !ttsNewTextOnlyMode {
            if AudioRouteHelper.isHeadphonesConnected {
                speechService.stop()
                ttsNewTextOnlyMode = true
            } else {
                disableTranslationTTS()
            }
        }

        isRecording = true
        let whisperLanguage = isSourceLanguageManual ? sourceLanguage.rawValue : nil
        await service.startTranscription(language: whisperLanguage)
        if case .error = service.phase {
            isRecording = false
            stopTranslationHeartbeat()
        } else {
            startTranslationHeartbeat()
        }
    }

    func stop() async {
        guard isRecording else { return }
        isRecording = false
        stopTranslationHeartbeat()
        await service.stopTranscription()
        updateDetectedSourceIfNeeded()
        scheduleTranslationRefresh()
    }

    func clear() {
        disableTranslationTTS(resetPlayedIndex: true)
        service.resetTranscript()
        confirmedTranslation = ""
        liveTranslation = ""
        preparedLanguagePair = nil
        translationConfiguration = nil
        isTranslationReady = true
        translationPrepareError = nil
        activePreparePairKey = nil
        isPreparingTranslation = false
        pendingDownloadPairKey = nil
        isSourceLanguageManual = false
        detectedSourceLanguage = nil
        sourceLanguage = .english
        cancelPendingPrepare()
        stopDownloadStatusPolling()
        stopDownloadProgressEstimation()
        stopTranslationHeartbeat()
    }

    func onDisappear() {
        disableTranslationTTS()
    }

    func toggleTranslationTTS() {
        if isTranslationTTSEnabled {
            disableTranslationTTS()
        } else {
            Task { await enableTranslationTTS() }
        }
    }

    private func enableTranslationTTS() async {
        guard speechService.configure(languageCandidates: targetLanguage.speechSynthesisLanguageCandidates) else {
            showToast("Voice not available for \(targetLanguage.displayName)")
            return
        }

        if isRecording, !AudioRouteHelper.isHeadphonesConnected {
            await stop()
        }

        isTranslationTTSEnabled = true

        if isRecording, AudioRouteHelper.isHeadphonesConnected {
            ttsNewTextOnlyMode = true
        } else {
            ttsNewTextOnlyMode = false
            queueUnreadConfirmedSpeech()
        }
    }

    private func resetTTSPlayedMarker() {
        ttsPlayedEndIndex = 0
        ttsQueuedEndIndex = 0
    }

    private func disableTranslationTTS(resetPlayedIndex: Bool = false) {
        isTranslationTTSEnabled = false
        ttsNewTextOnlyMode = false
        speechService.stop()
        if resetPlayedIndex {
            resetTTSPlayedMarker()
        } else {
            ttsQueuedEndIndex = ttsPlayedEndIndex
        }
    }

    private var confirmedTranslationUTF16Length: Int {
        (confirmedTranslation as NSString).length
    }

    private func queueUnreadConfirmedSpeech() {
        let totalLength = confirmedTranslationUTF16Length
        if totalLength < ttsPlayedEndIndex {
            ttsPlayedEndIndex = totalLength
        }
        ttsQueuedEndIndex = max(ttsQueuedEndIndex, ttsPlayedEndIndex)

        guard ttsQueuedEndIndex < totalLength else { return }

        let unread = (confirmedTranslation as NSString).substring(from: ttsQueuedEndIndex)
        guard !unread.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        speechService.speakSentences(from: unread, startingAt: ttsQueuedEndIndex)
        ttsQueuedEndIndex = totalLength
    }

    private func handleConfirmedTranslationForTTS() {
        guard isTranslationTTSEnabled else { return }
        queueUnreadConfirmedSpeech()
    }

    func refreshLanguageAvailability() async {
        let source = translationSourceLanguage
        languageStatuses = await TranslationLanguageService.statuses(from: source.localeLanguage)
        sourcePairStatuses = await TranslationLanguageService.allPairStatuses(to: targetLanguage)
        syncTranslationReadinessForCurrentTarget()
        if isTranslationReady {
            scheduleTranslationRefresh()
        }
    }

    private func ensureCurrentPairReady(triggeredFromSource: Bool = false) async {
        guard translationSourceLanguage != targetLanguage else {
            syncTranslationReadinessForCurrentTarget()
            return
        }

        let status = await TranslationLanguageService.pairStatus(from: translationSourceLanguage, to: targetLanguage)
        languageStatuses[targetLanguage] = status
        sourcePairStatuses[translationSourceLanguage] = status

        let pairKey = currentPairKey()
        if preparedLanguagePair == pairKey, isTranslationReady {
            return
        }

        switch status {
        case .installed:
            applyTargetLanguage(targetLanguage, clearTranslation: !isRecording)
            scheduleTranslationRefresh()
        case .supported:
            applyTargetLanguage(targetLanguage, clearTranslation: !isRecording)
            scheduleLanguagePrepare(for: targetLanguage, triggeredFromSource: triggeredFromSource)
        case .unsupported:
            applyTargetLanguage(targetLanguage, clearTranslation: !isRecording)
            translationPrepareError = "\(targetLanguage.displayName) isn't supported for translation on this device."
        @unknown default:
            applyTargetLanguage(targetLanguage, clearTranslation: !isRecording)
        }
    }

    func onTranscriptUpdated() {
        updateDetectedSourceIfNeeded()
        guard isTranslationReady, !isPreparingTranslation else { return }
        scheduleTranslationRefresh()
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
                syncTranslationReadinessForCurrentTarget()
                if isTranslationReady {
                    scheduleTranslationRefresh()
                }
            }
        }
    }

    func scheduleTranslationRefresh() {
        guard isTranslationReady, !isPreparingTranslation else { return }
        translationDebounceTask?.cancel()
        let delayNanoseconds: UInt64 = isRecording ? 350_000_000 : 500_000_000
        translationDebounceTask = Task {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            requestTranslationRefresh()
        }
    }

    func requestTranslationRefresh() {
        guard isTranslationReady, !isPreparingTranslation else { return }
        guard translationSourceLanguage != targetLanguage else { return }

        if translationConfiguration == nil {
            refreshTranslationConfiguration()
            return
        }

        guard var config = translationConfiguration else { return }
        config.invalidate()
        translationConfiguration = config
    }

    private func recoverTranslationSession() {
        guard isTranslationReady, !isPreparingTranslation else { return }
        guard translationSourceLanguage != targetLanguage else { return }

        let config = TranslationSession.Configuration(
            source: prepareSourceLanguage,
            target: targetLanguage.localeLanguage
        )
        translationConfiguration = nil
        translationConfiguration = config
    }

    private func startTranslationHeartbeat() {
        stopTranslationHeartbeat()
        translationHeartbeatTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard isRecording, isTranslationReady, !isPreparingTranslation else { continue }
                guard !confirmedText.isEmpty || !liveText.isEmpty else { continue }
                requestTranslationRefresh()
            }
        }
    }

    private func stopTranslationHeartbeat() {
        translationHeartbeatTask?.cancel()
        translationHeartbeatTask = nil
    }

    func runTranslationSession(session: TranslationSession) async {
        guard translationConfiguration != nil else { return }

        if !isTranslationReady {
            await runLanguagePrepare(session: session)
            guard isTranslationReady else { return }
            await performTranslation(session: session)
            return
        }

        await performTranslation(session: session)
    }

    func runLanguagePrepare(session: TranslationSession) async {
        guard translationConfiguration != nil else { return }
        guard !isTranslationReady else { return }

        let pairKey = currentPairKey()
        activePreparePairKey = pairKey
        isPreparingTranslation = true
        translationPrepareError = nil
        translationDebounceTask?.cancel()

        do {
            try await session.prepareTranslation()
            isPreparingTranslation = false
            await completeLanguageDownload(for: targetLanguage)
        } catch {
            isPreparingTranslation = false
            let status = await TranslationLanguageService.pairStatus(from: translationSourceLanguage, to: targetLanguage)
            languageStatuses[targetLanguage] = status
            sourcePairStatuses[translationSourceLanguage] = status

            if status == .installed {
                await completeLanguageDownload(for: targetLanguage)
            } else if isUserCancelledDownload(error) || status == .supported {
                translationPrepareError = nil
                continueBackgroundDownload(for: targetLanguage)
            } else {
                pendingDownloadPairKey = nil
                isTranslationReady = false
                activePreparePairKey = nil
                translationPrepareError = "Download failed. Tap Try Again or pick another language."
                stopDownloadStatusPolling()
                stopDownloadProgressEstimation()
            }
        }
    }

    func performTranslation(session: TranslationSession) async {
        guard isTranslationReady, !isPreparingTranslation else { return }

        let confirmed = confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let live = liveText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !confirmed.isEmpty || !live.isEmpty else {
            confirmedTranslation = ""
            liveTranslation = ""
            return
        }

        if translationSourceLanguage == targetLanguage {
            confirmedTranslation = confirmed
            liveTranslation = live
            return
        }

        do {
            if confirmed.isEmpty {
                confirmedTranslation = ""
            } else {
                confirmedTranslation = try await session.translate(confirmed).targetText
            }

            if live.isEmpty {
                liveTranslation = ""
            } else {
                liveTranslation = try await session.translate(live).targetText
            }
        } catch {
            guard isTranslationReady, !isPreparingTranslation else { return }
            recoverTranslationSession()
        }
    }

    func retryLanguageDownload() {
        translationPrepareError = nil
        Task {
            let status = await TranslationLanguageService.pairStatus(from: translationSourceLanguage, to: targetLanguage)
            languageStatuses[targetLanguage] = status
            sourcePairStatuses[translationSourceLanguage] = status
            if status == .installed {
                await completeLanguageDownload(for: targetLanguage)
            } else {
                beginLanguagePrepare(for: targetLanguage, triggeredFromSource: languageDownloadOnSource)
            }
        }
    }

    private var prepareSourceLanguage: Locale.Language {
        translationSourceLanguage.localeLanguage
    }

    private func completeLanguageDownload(for language: TargetLanguage) async {
        guard language == targetLanguage else { return }

        let pairKey = currentPairKey(for: language)
        let verified = await TranslationLanguageService.pairStatus(from: translationSourceLanguage, to: language)
        languageStatuses[language] = verified
        sourcePairStatuses[translationSourceLanguage] = verified

        guard verified == .installed else {
            if verified == .supported {
                translationPrepareError = nil
                continueBackgroundDownload(for: language)
                return
            }
            isTranslationReady = false
            preparedLanguagePair = nil
            translationPrepareError = "Download incomplete. Tap Try Again to restart."
            isPreparingTranslation = false
            stopDownloadStatusPolling()
            stopDownloadProgressEstimation()
            pendingDownloadPairKey = nil
            return
        }

        preparedLanguagePair = pairKey
        isTranslationReady = true
        translationPrepareError = nil
        isPreparingTranslation = false
        activePreparePairKey = nil
        stopDownloadStatusPolling()
        refreshTranslationConfiguration()
        scheduleTranslationRefresh()
        showToast("Download complete")
        finishDownloadProgressEstimation()
    }

    private func startDownloadStatusPolling(for language: TargetLanguage) {
        stopDownloadStatusPolling()
        downloadPollTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            while !Task.isCancelled {
                guard pendingDownloadPairKey == currentPairKey(for: language), language == targetLanguage else { return }

                let status = await TranslationLanguageService.pairStatus(from: translationSourceLanguage, to: language)
                guard !Task.isCancelled else { return }

                if languageStatuses[language] != status {
                    languageStatuses[language] = status
                }
                if sourcePairStatuses[translationSourceLanguage] != status {
                    sourcePairStatuses[translationSourceLanguage] = status
                }

                if status == .installed {
                    await completeLanguageDownload(for: language)
                    return
                }

                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func stopDownloadStatusPolling() {
        downloadPollTask?.cancel()
        downloadPollTask = nil
    }

    private func syncTranslationReadinessForCurrentTarget() {
        let pairKey = currentPairKey()
        if translationSourceLanguage == targetLanguage {
            isTranslationReady = true
            preparedLanguagePair = pairKey
            translationPrepareError = nil
            refreshTranslationConfiguration()
            return
        }

        let status = currentPairStatus
        switch status {
        case .installed:
            isTranslationReady = true
            preparedLanguagePair = pairKey
            translationPrepareError = nil
            refreshTranslationConfiguration()
        case .supported:
            isTranslationReady = false
            preparedLanguagePair = nil
            translationConfiguration = nil
            translationPrepareError = nil
        case .unsupported:
            isTranslationReady = false
            preparedLanguagePair = nil
            translationConfiguration = nil
            translationPrepareError = "\(targetLanguage.displayName) isn't supported for translation on this device."
        @unknown default:
            isTranslationReady = false
            preparedLanguagePair = nil
            translationConfiguration = nil
        }
    }

    private func applyTargetLanguage(_ language: TargetLanguage, clearTranslation: Bool = true) {
        translationDebounceTask?.cancel()
        translationPrepareError = nil
        if clearTranslation {
            confirmedTranslation = ""
            liveTranslation = ""
        }

        if translationSourceLanguage == language {
            isTranslationReady = true
            isPreparingTranslation = false
            activePreparePairKey = nil
            preparedLanguagePair = currentPairKey(for: language)
            translationConfiguration = nil
            return
        }

        let status = languageStatuses[language] ?? .supported
        switch status {
        case .installed:
            isTranslationReady = true
            preparedLanguagePair = currentPairKey(for: language)
            refreshTranslationConfiguration()
            scheduleTranslationRefresh()
        case .supported, .unsupported:
            isTranslationReady = false
            preparedLanguagePair = nil
            translationConfiguration = nil
        @unknown default:
            isTranslationReady = false
            preparedLanguagePair = nil
            translationConfiguration = nil
        }
    }

    private func beginLanguagePrepare(for language: TargetLanguage, triggeredFromSource: Bool, force: Bool = false) {
        translationDebounceTask?.cancel()
        translationPrepareError = nil

        if translationSourceLanguage == language {
            confirmedTranslation = ""
            liveTranslation = ""
            preparedLanguagePair = currentPairKey(for: language)
            isTranslationReady = true
            isPreparingTranslation = false
            activePreparePairKey = nil
            translationConfiguration = nil
            stopDownloadStatusPolling()
            stopDownloadProgressEstimation()
            return
        }

        let pairKey = currentPairKey(for: language)
        if pendingDownloadPairKey == pairKey, !force {
            return
        }

        if !isRecording {
            confirmedTranslation = ""
            liveTranslation = ""
        }
        preparedLanguagePair = nil
        translationDebounceTask?.cancel()

        isTranslationReady = false
        isPreparingTranslation = true
        activePreparePairKey = pairKey
        pendingDownloadPairKey = pairKey
        languageDownloadOnSource = triggeredFromSource
        startDownloadProgressEstimation()

        translationConfiguration = TranslationSession.Configuration(
            source: prepareSourceLanguage,
            target: language.localeLanguage
        )
        startDownloadStatusPolling(for: language)
    }

    private func continueBackgroundDownload(for language: TargetLanguage) {
        let pairKey = currentPairKey(for: language)
        pendingDownloadPairKey = pairKey
        activePreparePairKey = pairKey
        isTranslationReady = false
        translationPrepareError = nil
        translationConfiguration = nil

        if downloadProgressTask == nil {
            startDownloadProgressEstimation()
        }
        startDownloadStatusPolling(for: language)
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

    private func startDownloadProgressEstimation() {
        downloadProgressTask?.cancel()
        downloadProgressValue = max(downloadProgressValue, 0.05)
        let startedAt = Date()
        downloadProgressTask = Task {
            while !Task.isCancelled {
                guard isLanguageDownloadActive else { return }
                let elapsed = Date().timeIntervalSince(startedAt)
                // Apple does not expose translation download progress; advance smoothly until install completes.
                downloadProgressValue = min(0.92, 1 - exp(-elapsed / 50))
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func finishDownloadProgressEstimation() {
        downloadProgressTask?.cancel()
        downloadProgressTask = nil
        downloadProgressValue = 1
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            downloadProgressValue = 0
            pendingDownloadPairKey = nil
        }
    }

    private func stopDownloadProgressEstimation() {
        downloadProgressTask?.cancel()
        downloadProgressTask = nil
        downloadProgressValue = 0
        pendingDownloadPairKey = nil
    }

    private func refreshTranslationConfiguration() {
        guard isTranslationReady, !isPreparingTranslation else {
            translationConfiguration = nil
            return
        }

        guard translationSourceLanguage != targetLanguage else {
            translationConfiguration = nil
            return
        }

        translationConfiguration = TranslationSession.Configuration(
            source: prepareSourceLanguage,
            target: targetLanguage.localeLanguage
        )
    }

    private func currentPairKey(for language: TargetLanguage? = nil) -> String {
        let target = language ?? targetLanguage
        return languagePairKey(source: prepareSourceLanguage, target: target.localeLanguage)
    }

    private func languagePairKey(source: Locale.Language, target: Locale.Language) -> String {
        "\(source.maximalIdentifier)->\(target.maximalIdentifier)"
    }
}
