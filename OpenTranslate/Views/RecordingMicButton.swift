import SwiftUI

/// Microphone / stop control with a smooth neon glow that tracks live input level while recording.
struct RecordingMicButton: View {
    @ObservedObject var audioService: WhisperTranscriptionService
    let isRecording: Bool
    let isEnabled: Bool
    let buttonColor: Color
    let action: () -> Void

    private let buttonDiameter: CGFloat = 60

    @State private var targetLevel: CGFloat = 0
    @State private var displayLevel: CGFloat = 0

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(buttonColor)
                    .frame(width: buttonDiameter, height: buttonDiameter)
                    .shadow(
                        color: isRecording ? buttonColor.opacity(0.35 + 0.45 * glowLevel) : .clear,
                        radius: isRecording ? 4 + 18 * glowLevel : 0
                    )

                Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
            }
            .frame(width: 64, height: 64)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .overlay {
            if isRecording {
                glowLayers(level: glowLevel, color: buttonColor)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: audioService.bufferEnergy) { _, samples in
            guard isRecording else { return }
            updateTargetLevel(from: samples)
        }
        .onChange(of: isRecording) { _, recording in
            if !recording {
                targetLevel = 0
                displayLevel = 0
            }
        }
        .task(id: isRecording) {
            guard isRecording else { return }
            while !Task.isCancelled {
                tickSmoothing()
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private var glowLevel: CGFloat {
        guard isRecording else { return 0 }
        return max(0.06, displayLevel)
    }

    @ViewBuilder
    private func glowLayers(level: CGFloat, color: Color) -> some View {
        let spread = 8 + 32 * level

        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        color.opacity(0.55 * level),
                        color.opacity(0.18 * level),
                        color.opacity(0)
                    ],
                    center: .center,
                    startRadius: buttonDiameter * 0.15,
                    endRadius: buttonDiameter * 0.45 + spread
                )
            )
            .frame(width: buttonDiameter + spread * 2, height: buttonDiameter + spread * 2)
            .blur(radius: 8 + 12 * level)

        Circle()
            .stroke(color.opacity(0.25 + 0.55 * level), lineWidth: 1 + 2 * level)
            .frame(width: buttonDiameter + spread * 0.5, height: buttonDiameter + spread * 0.5)
            .blur(radius: 2 + 5 * level)
    }

    private func updateTargetLevel(from samples: [Float]) {
        let peak = samples.last ?? samples.max() ?? 0
        targetLevel = CGFloat(min(1, max(0, peak * 2.2)))
    }

    private func tickSmoothing() {
        let coefficient: CGFloat = targetLevel > displayLevel ? 0.42 : 0.14
        displayLevel += (targetLevel - displayLevel) * coefficient

        if targetLevel < 0.02 {
            targetLevel = 0
        }
        if displayLevel < 0.005, targetLevel == 0 {
            displayLevel = 0
        }
    }
}

#Preview {
    RecordingMicButton(
        audioService: WhisperTranscriptionService(),
        isRecording: true,
        isEnabled: true,
        buttonColor: .accentColor,
        action: {}
    )
}
