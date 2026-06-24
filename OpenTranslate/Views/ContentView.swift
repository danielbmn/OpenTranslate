import SwiftUI
import Translation
import UIKit

struct ContentView: View {
    @StateObject private var viewModel = TranscriptionViewModel()
    @State private var showSettings = false
    @State private var textSizeStep = AppTextSizeStep.stored()

    var body: some View {
        let hideAppChrome = viewModel.showFullVoiceModelPrepareScreen || viewModel.showLaunchSplashWhileLoading

        NavigationStack {
            Group {
                if viewModel.needsModelSetup {
                    modelSetupArea
                } else if viewModel.showFullVoiceModelPrepareScreen {
                    VoiceModelPrepareView(
                        progress: viewModel.progress,
                        onCancel: { viewModel.cancelModelSetup() }
                    )
                } else if viewModel.showLaunchSplashWhileLoading {
                    LaunchSplashOverlay(
                        progress: viewModel.progress,
                        statusMessage: viewModel.launchSplashStatusMessage
                    )
                } else {
                    VStack(spacing: 0) {
                        splitTranscriptArea
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .navigationTitle(hideAppChrome ? "" : "Open Translate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !hideAppChrome {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                }
            }
            .toolbar(hideAppChrome ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showSettings) {
                SettingsView(viewModel: viewModel, textSizeStep: $textSizeStep)
            }
            .onChange(of: textSizeStep) { _, step in
                step.store()
            }
            .overlay(alignment: .bottom) {
                if let toast = viewModel.toastMessage {
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThickMaterial, in: Capsule())
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: viewModel.toastMessage)
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = true
                viewModel.onAppear()
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                viewModel.onDisappear()
            }
            .background {
                TranslationTaskHost(
                    configuration: viewModel.translationConfiguration,
                    onSession: { session in
                        await viewModel.runTranslationSession(session: session)
                    }
                )
                .id(viewModel.translationSessionHostGeneration)
            }
        }
    }

    private var modelSetupArea: some View {
        ScrollView {
            VStack(spacing: 16) {
                ModelSetupView(
                    selectedModel: $viewModel.selectedModel,
                    modelName: viewModel.modelDisplayName,
                    modelIdentifier: viewModel.modelIdentifier,
                    modelSize: viewModel.modelSizeLabel,
                    memoryNote: viewModel.modelMemoryNote,
                    showCompileStorageNote: viewModel.showCompileStorageNote,
                    isInstalled: viewModel.isModelInstalled,
                    isChecking: viewModel.isCheckingModel,
                    isBusy: viewModel.isLoading,
                    progress: viewModel.progress,
                    statusMessage: viewModel.statusMessage,
                    onDownload: { viewModel.downloadModel() },
                    onCancel: { viewModel.cancelModelSetup() },
                    onClearCache: { viewModel.clearCompilerCache() }
                )

                if case .error(let message) = viewModel.phase {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if case .error(let message) = viewModel.phase {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
        }
    }

    private var splitTranscriptArea: some View {
        VStack(spacing: 0) {
            TranscriptPanel(
                title: viewModel.isListeningUp ? "You" : "Them",
                systemImage: viewModel.isListeningUp ? "character.bubble" : "waveform",
                confirmed: viewModel.isListeningUp ? viewModel.confirmedTranslation : viewModel.confirmedText,
                live: viewModel.isListeningUp ? viewModel.liveTranslation : viewModel.liveText,
                isEmpty: viewModel.isListeningUp
                    ? viewModel.fullTranslation.isEmpty && viewModel.translationPrepareError == nil
                    : viewModel.fullTranscript.isEmpty,
                emptyTitle: viewModel.isListeningUp ? viewModel.translationEmptyTitle : "Real-time transcription",
                emptyMessage: viewModel.isListeningUp
                    ? viewModel.translationEmptyMessage
                    : "Tap the microphone to start. Speech stays on your iPhone — nothing is sent to the cloud.",
                scrollID: "top-pane",
                textSizeStep: textSizeStep,
                playedEndIndex: viewModel.isListeningUp ? viewModel.ttsPlayedEndIndex : 0,
                speakingRange: viewModel.isListeningUp ? viewModel.ttsSpeakingRange : nil,
                overlayMessage: viewModel.isListeningUp ? viewModel.translationPrepareError : nil,
                overlayActionTitle: viewModel.isListeningUp && viewModel.translationPrepareError != nil ? "Try Again" : nil,
                overlayAction: viewModel.isListeningUp && viewModel.translationPrepareError != nil
                    ? { viewModel.retryLanguageDownload() }
                    : nil
            ) {
                SourceLanguagePicker(viewModel: viewModel)
            }
            .frame(maxHeight: .infinity)

            centerControlStrip

            TranscriptPanel(
                title: viewModel.isListeningUp ? "Them" : "You",
                systemImage: viewModel.isListeningUp ? "waveform" : "character.bubble",
                confirmed: viewModel.isListeningUp ? viewModel.confirmedText : viewModel.confirmedTranslation,
                live: viewModel.isListeningUp ? viewModel.liveText : viewModel.liveTranslation,
                isEmpty: viewModel.isListeningUp
                    ? viewModel.fullTranscript.isEmpty
                    : viewModel.fullTranslation.isEmpty && viewModel.translationPrepareError == nil,
                emptyTitle: viewModel.isListeningUp ? "Real-time transcription" : viewModel.translationEmptyTitle,
                emptyMessage: viewModel.isListeningUp
                    ? "Tap the microphone to start. Speech stays on your iPhone — nothing is sent to the cloud."
                    : viewModel.translationEmptyMessage,
                scrollID: "bottom-pane",
                textSizeStep: textSizeStep,
                playedEndIndex: viewModel.isListeningUp ? 0 : viewModel.ttsPlayedEndIndex,
                speakingRange: viewModel.isListeningUp ? nil : viewModel.ttsSpeakingRange,
                overlayMessage: viewModel.isListeningUp ? nil : viewModel.translationPrepareError,
                overlayActionTitle: !viewModel.isListeningUp && viewModel.translationPrepareError != nil ? "Try Again" : nil,
                overlayAction: !viewModel.isListeningUp && viewModel.translationPrepareError != nil
                    ? { viewModel.retryLanguageDownload() }
                    : nil
            ) {
                TargetLanguagePicker(viewModel: viewModel)
            }
            .frame(maxHeight: .infinity)
            .background(Color(.secondarySystemBackground).opacity(0.35))
        }
        .padding(.top, -6)
    }

    private var centerControlStrip: some View {
        VStack(spacing: 0) {
            Divider()
            statusBanner
            controls
                .padding(.vertical, 6)
            Divider()
        }
        .background(Color(.systemBackground))
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                viewModel.clear()
            } label: {
                Image(systemName: "trash")
                    .font(.body)
                    .frame(width: 40, height: 40)
            }
            .disabled(viewModel.fullTranscript.isEmpty || viewModel.needsModelSetup || viewModel.isLoading)

            Spacer(minLength: 0)

            RecordingMicButton(
                audioService: viewModel.service,
                isRecording: viewModel.isRecording,
                isEnabled: viewModel.canRecord || viewModel.isRecording,
                buttonColor: micButtonColor,
                action: { Task { await viewModel.toggleRecording() } }
            )
            .accessibilityLabel(viewModel.isRecording ? "Stop transcription" : "Start transcription")

            Button {
                viewModel.toggleConversationDirection()
            } label: {
                Image(systemName: viewModel.isListeningUp ? "arrow.up" : "arrow.down")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.white, in: Circle())
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            }
            .accessibilityLabel(
                viewModel.isListeningUp ? "Listen to bottom language" : "Listen to top language"
            )

            Spacer(minLength: 0)

            Button {
                UIPasteboard.general.string = viewModel.fullTranslation
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.body)
                    .frame(width: 40, height: 40)
            }
            .disabled(
                viewModel.fullTranslation.isEmpty || viewModel.needsModelSetup || viewModel.isLoading
            )

            Button {
                viewModel.toggleTranslationTTS()
            } label: {
                Image(systemName: viewModel.isTranslationTTSEnabled ? "speaker.wave.2.fill" : "speaker.wave.2")
                    .font(.body)
                    .foregroundStyle(viewModel.isTranslationTTSEnabled ? Color.accentColor : Color.primary)
                    .frame(width: 40, height: 40)
            }
            .disabled(
                (!viewModel.isTranslationTTSEnabled
                    && viewModel.confirmedTranslation.isEmpty
                    && !AudioRouteHelper.isHeadphonesConnected)
                || viewModel.needsModelSetup
                || viewModel.isLoading
            )
            .accessibilityLabel(
                viewModel.isTranslationTTSEnabled ? "Stop reading translations" : "Read translations aloud"
            )
        }
        .padding(.horizontal, 20)
    }

    private var micButtonColor: Color {
        if viewModel.canRecord || viewModel.isRecording { return .accentColor }
        return Color(.systemGray3)
    }
}

private struct TargetLanguagePicker: View {
    @ObservedObject var viewModel: TranscriptionViewModel

    var body: some View {
        Menu {
            ForEach(TargetLanguage.allCases) { language in
                Button {
                    viewModel.selectTargetLanguage(language)
                } label: {
                    LanguageMenuRow(
                        title: viewModel.languageRowTitle(for: language),
                        isSelected: language == viewModel.targetLanguage
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(viewModel.targetPickerLabel)
                if viewModel.showsLanguageDownloadIndicator(forSource: false) {
                    LanguageDownloadProgressRing()
                }
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
        }
        .menuOrder(.fixed)
        .menuActionDismissBehavior(.automatic)
    }
}

private struct SourceLanguagePicker: View {
    @ObservedObject var viewModel: TranscriptionViewModel

    var body: some View {
        Menu {
            if !viewModel.isListeningUp {
                Button {
                    viewModel.selectSourceLanguage(nil)
                } label: {
                    LanguageMenuRow(
                        title: "Auto-detect",
                        isSelected: !viewModel.isSourceLanguageManual
                    )
                }
            }

            ForEach(TargetLanguage.allCases) { language in
                Button {
                    viewModel.selectSourceLanguage(language)
                } label: {
                    LanguageMenuRow(
                        title: viewModel.sourceRowTitle(for: language),
                        isSelected: viewModel.isSourceLanguageManual && viewModel.sourceLanguage == language
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(viewModel.sourcePickerLabel)
                if viewModel.showsLanguageDownloadIndicator(forSource: true) {
                    LanguageDownloadProgressRing()
                }
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
        }
        .menuOrder(.fixed)
        .menuActionDismissBehavior(.automatic)
    }
}

private struct LanguageMenuRow: View {
    let title: String
    let isSelected: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
            }
        }
    }
}

private struct TranscriptPanel<LanguageMenu: View>: View {
    let title: String
    let systemImage: String
    let confirmed: String
    let live: String
    let isEmpty: Bool
    let emptyTitle: String
    let emptyMessage: String
    let scrollID: String
    var textSizeStep: AppTextSizeStep = .medium
    var playedEndIndex: Int = 0
    var speakingRange: NSRange? = nil
    var overlayMessage: String? = nil
    var overlayActionTitle: String? = nil
    var overlayAction: (() -> Void)? = nil
    @ViewBuilder let languageMenu: () -> LanguageMenu

    private var fullText: String {
        let pending = live.trimmingCharacters(in: .whitespacesAndNewlines)
        if pending.isEmpty { return confirmed }
        let separator = confirmed.isEmpty ? "" : " "
        return confirmed + separator + pending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                languageMenu()
                    .layoutPriority(1)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)

            ZStack(alignment: .topLeading) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(emptyTitle)
                                        .font(textSizeStep.emptyTitleFont)
                                    Text(emptyMessage)
                                        .font(textSizeStep.emptyMessageFont)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.top, 8)
                            } else {
                                TranscriptTextView(
                                    confirmed: confirmed,
                                    live: live,
                                    textSizeStep: textSizeStep,
                                    playedEndIndex: playedEndIndex,
                                    speakingRange: speakingRange
                                )
                                    .id(scrollID)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: fullText) { _, _ in
                        guard !isEmpty else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(scrollID, anchor: .bottom)
                        }
                    }
                }

                if let overlayMessage {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(overlayMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let overlayActionTitle, let overlayAction {
                            Button(overlayActionTitle, action: overlayAction)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial)
                }
            }
        }
    }
}

struct TranscriptTextView: View {
    let confirmed: String
    let live: String
    var textSizeStep: AppTextSizeStep = .medium
    var playedEndIndex: Int = 0
    var speakingRange: NSRange? = nil

    var body: some View {
        Text(attributedTranscript)
            .font(textSizeStep.bodyFont)
            .textSelection(.enabled)
            .lineSpacing(4)
    }

    private var attributedTranscript: AttributedString {
        var result = AttributedString()
        if !confirmed.isEmpty {
            result += confirmedAttributedString
        }
        if !live.isEmpty {
            if !confirmed.isEmpty {
                result += AttributedString(" ")
            }
            var livePart = AttributedString(live)
            var liveAttributes = AttributeContainer()
            liveAttributes.foregroundColor = .secondary
            liveAttributes.inlinePresentationIntent = .emphasized
            livePart.mergeAttributes(liveAttributes)
            result += livePart
        }
        return result
    }

    private var confirmedAttributedString: AttributedString {
        let nsConfirmed = confirmed as NSString
        let length = nsConfirmed.length
        guard length > 0 else { return AttributedString() }

        let playedEnd = min(max(0, playedEndIndex), length)
        let speakStart = speakingRange?.location ?? -1
        let speakEnd = speakingRange.map { NSMaxRange($0) } ?? -1

        var bounds = Set([0, playedEnd, length])
        if let range = speakingRange,
           range.location >= 0,
           NSMaxRange(range) <= length {
            bounds.insert(range.location)
            bounds.insert(NSMaxRange(range))
        }

        var result = AttributedString()
        let sortedBounds = bounds.sorted()
        for index in sortedBounds.indices.dropLast() {
            let start = sortedBounds[index]
            let end = sortedBounds[index + 1]
            guard end > start else { continue }

            let range = NSRange(location: start, length: end - start)
            var part = AttributedString(nsConfirmed.substring(with: range))
            var attributes = AttributeContainer()
            attributes.foregroundColor = .primary

            let isPlayed = start < playedEnd
            let isSpeaking = speakStart >= 0 && start >= speakStart && end <= speakEnd
            if isSpeaking {
                attributes.backgroundColor = Color.accentColor.opacity(0.45)
            } else if isPlayed {
                attributes.backgroundColor = Color.accentColor.opacity(0.22)
            }
            part.mergeAttributes(attributes)
            result += part
        }
        return result
    }
}

#Preview {
    ContentView()
}

/// Keeps `.translationTask` attached to a stable zero-size view so the session
/// is not tied to swapping main content (model setup / loading / transcript).
private struct TranslationTaskHost: View {
    let configuration: TranslationSession.Configuration?
    let onSession: (TranslationSession) async -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .translationTask(configuration) { session in
                let configLabel = configuration == nil ? "nil" : "set"
                TranslationDebug.log("translationTask session callback fired config=\(configLabel)")
                await onSession(session)
                TranslationDebug.log("translationTask session callback finished")
            }
            .onChange(of: configuration != nil) { _, hasConfig in
                TranslationDebug.log("translationTask config presence changed hasConfig=\(hasConfig)")
            }
    }
}
