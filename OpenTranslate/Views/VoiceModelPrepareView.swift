import SwiftUI

/// Full-screen blocking UI for first-time install (no compiler cache on device).
struct VoiceModelPrepareView: View {
    let progress: Double
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(Color.accentColor)
                .symbolRenderingMode(.hierarchical)

            Text("Installing Translate AI")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 12) {
                ProgressView(value: max(progress, 0.02), total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)

                HStack(alignment: .firstTextBaseline) {
                    Text("Installing Translate AI")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(Int(progress * 100))%")
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 8)

            Text("First install can take a few minutes. Keep the app open and plugged in if possible.")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button("Cancel", role: .cancel, action: onCancel)
                .font(.subheadline)

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}
