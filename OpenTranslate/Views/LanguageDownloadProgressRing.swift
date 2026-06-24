import SwiftUI

/// Indeterminate indicator — Apple does not expose translation pack download progress.
struct LanguageDownloadProgressRing: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
            .frame(width: 22, height: 22)
            .accessibilityLabel("Downloading language pack")
    }
}

#Preview {
    LanguageDownloadProgressRing()
        .padding()
}
