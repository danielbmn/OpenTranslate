import SwiftUI

struct ModelSetupView: View {
    @Binding var selectedModel: WhisperModelChoice
    let modelName: String
    let modelIdentifier: String
    let modelSize: String
    let memoryNote: String
    let showCompileStorageNote: Bool
    let isInstalled: Bool
    let isChecking: Bool
    let isBusy: Bool
    let progress: Double
    let statusMessage: String
    let onDownload: () -> Void
    let onCancel: () -> Void
    let onClearCache: () -> Void

    private var actionTitle: String {
        if isBusy {
            return "Working…"
        }
        return isInstalled ? "Load Model" : "Download Model"
    }

    private var actionIcon: String {
        if isBusy {
            return "hourglass"
        }
        return isInstalled ? "play.circle.fill" : "arrow.down.circle.fill"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Local Model", systemImage: "internaldrive.fill")
                .font(.headline)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                Text("Model")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Picker("Model", selection: $selectedModel) {
                    ForEach(WhisperModelChoice.allCases) { model in
                        Text("\(model.displayName) (\(model.sizeLabel))").tag(model)
                    }
                }
                .pickerStyle(.menu)
                .disabled(isBusy)

                Text(memoryNote)
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(modelName)
                    .font(.title2.bold())

                HStack(spacing: 8) {
                    Text(modelIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(modelSize)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    if isChecking {
                        ProgressView()
                            .controlSize(.small)
                        Text("Checking for local model…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: isInstalled ? "checkmark.circle.fill" : "icloud.and.arrow.down")
                            .foregroundStyle(isInstalled ? .green : .orange)
                        Text(isInstalled ? "On device" : "Not downloaded")
                            .font(.subheadline)
                            .foregroundStyle(isInstalled ? .green : .secondary)
                    }
                }
            }

            if isBusy {
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView(value: max(progress, 0.02), total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)

                    HStack {
                        Text(statusMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(progress * 100))%")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Button("Cancel", role: .cancel, action: onCancel)
                        .font(.subheadline)
                }
            } else if !isChecking {
                Text(statusMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button(action: onDownload) {
                Label(actionTitle, systemImage: actionIcon)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isBusy || isChecking)

            Button("Clear Compiler Cache", action: onClearCache)
                .font(.subheadline)
                .disabled(isBusy)

            if showCompileStorageNote {
                Text("Uses Apple Neural Engine when available (GPU fallback). Keep ~3 GB free storage for first compile.")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            } else {
                Text("Uses Apple Neural Engine when available (GPU fallback).")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(20)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

#Preview {
    ModelSetupView(
        selectedModel: .constant(.largeTurbo),
        modelName: "Large v3 Turbo",
        modelIdentifier: "large-v3-v20240930_626MB",
        modelSize: "~626 MB",
        memoryNote: WhisperModelChoice.largeTurbo.memoryNote,
        showCompileStorageNote: true,
        isInstalled: false,
        isChecking: false,
        isBusy: false,
        progress: 0,
        statusMessage: "Model not on device — tap Download",
        onDownload: {},
        onCancel: {},
        onClearCache: {}
    )
    .padding()
}
