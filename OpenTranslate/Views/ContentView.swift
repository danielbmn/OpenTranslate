import SwiftUI
import Translation
import UIKit

struct ContentView: View {
    @StateObject private var viewModel = TranscriptionViewModel()
    @State private var showSettings = false
    @State private var textSizeStep = AppTextSizeStep.stored()

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.needsModelSetup {
                    modelSetupArea
                } else if viewModel.isPreparingVoiceModel {
                    voiceModelLoadingScreen
                } else {
                    VStack(spacing: 0) {
                        splitTranscriptArea
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        bottomPanel
                    }
                }
            }
            .navigationTitle("Open Translate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showSettings) {
                SettingsView(textSizeStep: $textSizeStep)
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
                        .padding(.bottom, 80)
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
            .translationTask(viewModel.translationConfiguration) { session in
                await viewModel.runTranslationSession(session: session)
            }
            .onChange(of: viewModel.confirmedText) { _, _ in
                viewModel.onTranscriptUpdated()
            }
            .onChange(of: viewModel.liveText) { _, _ in
                viewModel.onTranscriptUpdated()
            }
        }
    }

    private var voiceModelLoadingScreen: some View {
        VStack(spacing: 20) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text("Installing Speech Ai")
                .font(.title2.weight(.semibold))
            Text("\(Int(viewModel.progress * 100))%")
                .font(.title.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .padding()
                .background(Color.red.opacity(0.08))
        }
    }

    private var splitTranscriptArea: some View {
        VStack(spacing: 0) {
            TranscriptPanel(
                title: "Original",
                systemImage: "waveform",
                confirmed: viewModel.confirmedText,
                live: viewModel.liveText,
                isEmpty: viewModel.fullTranscript.isEmpty,
                emptyTitle: "Real-time transcription",
                emptyMessage: "Tap the microphone to start. Speech stays on your iPhone — nothing is sent to the cloud.",
                scrollID: "transcript",
                textSizeStep: textSizeStep
            ) {
                SourceLanguagePicker(viewModel: viewModel)
            }
            .frame(maxHeight: .infinity)

            Divider()

            TranscriptPanel(
                title: "Translation",
                systemImage: "character.bubble",
                confirmed: viewModel.confirmedTranslation,
                live: viewModel.liveTranslation,
                isEmpty: viewModel.fullTranslation.isEmpty && viewModel.translationPrepareError == nil,
                emptyTitle: viewModel.translationEmptyTitle,
                emptyMessage: viewModel.translationEmptyMessage,
                scrollID: "translation",
                textSizeStep: textSizeStep,
                playedEndIndex: viewModel.ttsPlayedEndIndex,
                speakingRange: viewModel.ttsSpeakingRange,
                overlayMessage: viewModel.translationPrepareError,
                overlayActionTitle: viewModel.translationPrepareError == nil ? nil : "Try Again",
                overlayAction: viewModel.translationPrepareError == nil ? nil : { viewModel.retryLanguageDownload() }
            ) {
                TargetLanguagePicker(viewModel: viewModel)
            }
            .frame(maxHeight: .infinity)
            .background(Color(.secondarySystemBackground).opacity(0.35))
        }
        .padding(.top, -6)
    }

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            statusBanner
            controls
        }
        .frame(height: 68, alignment: .bottom)
        .background(Color(.systemBackground))
    }

    private var controls: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Button {
                    viewModel.clear()
                } label: {
                    Image(systemName: "trash")
                        .font(.body)
                        .frame(width: 40, height: 40)
                }
                .disabled(viewModel.fullTranscript.isEmpty || viewModel.needsModelSetup || viewModel.isLoading)
            }
            .frame(maxWidth: .infinity)
            .padding(.trailing, 32)

            RecordingMicButton(
                audioService: viewModel.service,
                isRecording: viewModel.isRecording,
                isEnabled: viewModel.canRecord || viewModel.isRecording,
                buttonColor: micButtonColor,
                action: { Task { await viewModel.toggleRecording() } }
            )
            .accessibilityLabel(viewModel.isRecording ? "Stop transcription" : "Start transcription")

            HStack(spacing: 16) {
                Button {
                    let text = viewModel.fullTranslation.isEmpty ? viewModel.fullTranscript : viewModel.fullTranslation
                    UIPasteboard.general.string = text
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.body)
                        .frame(width: 40, height: 40)
                }
                .disabled(
                    (viewModel.fullTranscript.isEmpty && viewModel.fullTranslation.isEmpty)
                        || viewModel.needsModelSetup
                        || viewModel.isLoading
                )
                .padding(.leading, 32)

                Spacer(minLength: 0)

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
            .frame(maxWidth: .infinity)
            .padding(.trailing, 8)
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
                    Text(viewModel.languageRowTitle(for: language))
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(viewModel.targetPickerLabel)
                if let progress = viewModel.languageDownloadProgress(forSource: false) {
                    LanguageDownloadProgressRing(progress: progress)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
        }
        .menuOrder(.fixed)
    }
}

private struct SourceLanguagePicker: View {
    @ObservedObject var viewModel: TranscriptionViewModel

    var body: some View {
        Menu {
            Button {
                viewModel.selectSourceLanguage(nil)
            } label: {
                Text("Auto-detect")
            }

            ForEach(TargetLanguage.allCases) { language in
                Button {
                    viewModel.selectSourceLanguage(language)
                } label: {
                    Text(viewModel.sourceRowTitle(for: language))
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(viewModel.sourcePickerLabel)
                if let progress = viewModel.languageDownloadProgress(forSource: true) {
                    LanguageDownloadProgressRing(progress: progress)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
        }
        .menuOrder(.fixed)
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
            livePart.foregroundColor = .secondary
            livePart.inlinePresentationIntent = .emphasized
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
            part.foregroundColor = .primary

            let isPlayed = start < playedEnd
            let isSpeaking = speakStart >= 0 && start >= speakStart && end <= speakEnd
            if isSpeaking {
                part.backgroundColor = Color.accentColor.opacity(0.45)
            } else if isPlayed {
                part.backgroundColor = Color.accentColor.opacity(0.22)
            }
            result += part
        }
        return result
    }
}

#Preview {
    ContentView()
}
