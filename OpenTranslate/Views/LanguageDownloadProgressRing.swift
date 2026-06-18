import SwiftUI

struct LanguageDownloadProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.22), lineWidth: 2)

            Circle()
                .trim(from: 0, to: min(1, max(0, progress)))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: progress)

            Text("\(Int(min(100, max(0, progress * 100))))")
                .font(.system(size: 8, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(width: 22, height: 22)
        .accessibilityLabel("Downloading, \(Int(progress * 100)) percent")
    }
}

#Preview {
    LanguageDownloadProgressRing(progress: 0.42)
        .padding()
}
