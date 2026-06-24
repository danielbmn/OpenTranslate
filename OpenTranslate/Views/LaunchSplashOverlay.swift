import SwiftUI

/// Full-screen launch UI while Whisper loads from cache on repeat launches.
struct LaunchSplashOverlay: View {
    let progress: Double
    let statusMessage: String
    var slowLoadMessage: String?

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            Image(systemName: "character.bubble.fill")
                .font(.system(size: 64))
                .foregroundStyle(Color.accentColor)
                .symbolRenderingMode(.hierarchical)

            Text("Open Translate")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 12) {
                ProgressView(value: max(progress, 0.02), total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)

                HStack(alignment: .firstTextBaseline) {
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(Int(progress * 100))%")
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 8)

            if let slowLoadMessage {
                Text(slowLoadMessage)
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                    .transition(.opacity)
            }

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .animation(.easeInOut(duration: 0.3), value: slowLoadMessage)
    }
}
