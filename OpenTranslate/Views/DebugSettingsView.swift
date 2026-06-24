import SwiftUI

struct DebugSettingsView: View {
    @ObservedObject var viewModel: TranscriptionViewModel
    @Binding var shareItem: ShareableURL?

    private var harness: KokoroTestHarness { viewModel.kokoroTestHarness }

    var body: some View {
        Form {
            kokoroTestSection
            kokoroModelDebugSection
        }
        .navigationTitle("Debug")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var kokoroTestSection: some View {
        Section {
            HStack(spacing: 12) {
                Button("Run test") {
                    Task { await viewModel.runKokoroTest(playAudio: false) }
                }
                .disabled(harness.isRunning || viewModel.kokoroLoader.isDownloading)

                Button("Run test + play") {
                    Task { await viewModel.runKokoroTest(playAudio: true) }
                }
                .disabled(harness.isRunning || viewModel.kokoroLoader.isDownloading)
            }

            Button("Run baseline phrase (Hello world)") {
                Task { await viewModel.runKokoroBaselineTest(playAudio: false) }
            }
            .disabled(harness.isRunning || viewModel.kokoroLoader.isDownloading)
            .font(.caption)

            HStack(spacing: 12) {
                Button("Play anyway") {
                    viewModel.playKokoroTestAnyway()
                }
                .disabled(harness.lastSamples.isEmpty || harness.isRunning)

                Button("Share WAV") {
                    if let url = harness.shareWAVURL ?? harness.report?.wavURL {
                        shareItem = ShareableURL(url: url)
                    }
                }
                .disabled(harness.shareWAVURL == nil && harness.report?.wavURL == nil)

                Button("Share report") {
                    if let url = harness.shareReportURL {
                        shareItem = ShareableURL(url: url)
                    }
                }
                .disabled(harness.shareReportURL == nil)
            }

            if harness.isRunning {
                ProgressView("Running Kokoro test…")
            }

            if let report = harness.report {
                kokoroReportView(report)
            }
        } header: {
            Text("Kokoro Test")
        } footer: {
            if viewModel.kokoroLoader.isInstalled, !viewModel.kokoroNeuralQualityPassed {
                Text("ZCR ≥ 0.22 = static. Share report + WAV, then run KokoroTestApp on this phone (Scripts/kokoro-testapp-baseline.sh) to compare.")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var kokoroModelDebugSection: some View {
        Section {
            if viewModel.kokoroLoader.installedByteCount > 0 {
                Text(
                    ByteCountFormatter.string(
                        fromByteCount: viewModel.kokoroLoader.installedByteCount,
                        countStyle: .file
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let path = viewModel.kokoroLoader.resolvedModelPath.nilIfEmpty {
                Text(path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Button("Force re-download model") {
                viewModel.forceRedownloadKokoroModel()
            }
            .disabled(viewModel.kokoroLoader.isDownloading)

            if let error = viewModel.kokoroLoader.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Neural Voice Model")
        } footer: {
            Text("Developer tools for Kokoro diagnostics. Not required for normal use.")
        }
    }

    @ViewBuilder
    private func kokoroReportView(_ report: KokoroTestReport) -> some View {
        Text(report.diagnosis)
            .font(.caption)
            .foregroundStyle(report.looksLikeSpeech ? .green : .orange)
            .textSelection(.enabled)

        Text(report.summary)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

        ForEach(report.detailLines, id: \.self) { line in
            Text(line)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }

        if let failure = report.failureReason {
            Text(failure)
                .font(.caption)
                .foregroundStyle(.orange)
        }

        VStack(alignment: .leading, spacing: 2) {
            Text("Steps")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(Array(report.steps.enumerated()), id: \.offset) { index, line in
                Text("\(index + 1). \(line)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }

        if let modelPath = report.modelPath {
            Text("Model: \(modelPath)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }

        if let wavURL = report.wavURL {
            Text("WAV: \(wavURL.path)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
