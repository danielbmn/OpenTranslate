import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: TranscriptionViewModel
    @Binding var textSizeStep: AppTextSizeStep
    @Environment(\.dismiss) private var dismiss
    @State private var shareItem: ShareableURL?

    var body: some View {
        NavigationStack {
            Form {
                textSizeSection
                translationSpeechSection
                debugSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: viewModel.ttsEngineChoice) { _, choice in
                choice.store()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
                .ignoresSafeArea()
        }
    }

    private var textSizeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    Text("A")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)

                    Slider(
                        value: Binding(
                            get: { Double(textSizeStep.rawValue) },
                            set: { textSizeStep = AppTextSizeStep(rawValue: Int($0.rounded())) ?? .medium }
                        ),
                        in: 0 ... Double(AppTextSizeStep.allCases.count - 1),
                        step: 1
                    )
                    .tint(.accentColor)

                    Text("A")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28)
                }

                Text("Sample transcript and translation text appear at this size.")
                    .font(textSizeStep.bodyFont)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Text Size")
        }
    }

    private var translationSpeechSection: some View {
        Section {
            Picker("Voice engine", selection: $viewModel.ttsEngineChoice) {
                ForEach(TTSEngineChoice.allCases) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }

            if viewModel.ttsEngineChoice == .neural {
                neuralModelSection
            }
        } header: {
            Text("Translation Speech")
        } footer: {
            if viewModel.ttsEngineChoice == .system {
                Text("Install voices under Settings → Accessibility → Spoken Content → Voices.")
            }
        }
        .onAppear {
            _ = KokoroModelLoader.consolidateExistingInstall()
            viewModel.kokoroLoader.refreshInstalledState()
        }
    }

    @ViewBuilder
    private var voiceReadinessRow: some View {
        switch KokoroVoiceLoader.voiceReadiness(for: viewModel.targetLanguage) {
        case .ready:
            Label(
                "Voice ready for \(viewModel.targetLanguage.displayName)",
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
        case .needsDownload:
            Label(
                "Voice for \(viewModel.targetLanguage.displayName) downloads on first use (~28 MB)",
                systemImage: "arrow.down.circle"
            )
            .foregroundStyle(.secondary)
        case .failedToLoad:
            Label(
                "Voice pack failed to load for \(viewModel.targetLanguage.displayName)",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(.orange)
        case .unsupported:
            Label(
                "Neural voice unavailable for \(viewModel.targetLanguage.displayName)",
                systemImage: "xmark.circle"
            )
            .foregroundStyle(.secondary)
        }
    }

    private var neuralModelSection: some View {
        Group {
            if viewModel.kokoroLoader.isInstalled {
                Label("Model ready", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Label("Model not downloaded", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }

            voiceReadinessRow

            if viewModel.neuralVoiceIsLoaded {
                Label("Engine loaded in memory", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if viewModel.ttsEngineChoice == .neural, viewModel.kokoroLoader.isInstalled {
                Label("Engine not loaded — tap speaker to load", systemImage: "circle")
                    .foregroundStyle(.secondary)
            }

            if let error = viewModel.neuralVoiceLastError,
               viewModel.ttsEngineChoice == .neural,
               !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if viewModel.kokoroLoader.isDownloading {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: max(viewModel.kokoroLoader.progress, 0.02))
                    Text(downloadProgressLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if !viewModel.kokoroLoader.isInstalled {
                Button("Download Neural Voice Model (~327 MB)") {
                    viewModel.downloadKokoroModel()
                }
            }

            if let error = viewModel.kokoroLoader.errorMessage, !viewModel.kokoroLoader.isDownloading {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var downloadProgressLabel: String {
        let status = viewModel.kokoroLoader.downloadStatus
        if !status.isEmpty { return status }
        let percent = Int(viewModel.kokoroLoader.progress * 100)
        return percent > 0 ? "Downloading… \(percent)%" : "Downloading…"
    }

    private var debugSection: some View {
        Section {
            NavigationLink {
                DebugSettingsView(viewModel: viewModel, shareItem: $shareItem)
            } label: {
                Label("Debug", systemImage: "ladybug")
            }
        }
    }
}

#Preview {
    SettingsView(viewModel: TranscriptionViewModel(), textSizeStep: .constant(.medium))
}
