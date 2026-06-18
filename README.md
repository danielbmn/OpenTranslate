# OpenTranslate

On-device, near real-time speech-to-text for iPhone using **OpenAI Whisper Large v3 Turbo** via [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift). All inference runs locally on the **Apple Neural Engine** — no cloud, no API keys.

## Requirements

- iPhone 13 or later recommended (A15+ Neural Engine)
- iOS 18.0+
- Xcode 16.0+
- ~1.6 GB free storage for the Core ML model (downloaded on first launch)

## Quick Start

1. Open `OpenTranslate.xcodeproj` in Xcode.
2. Select your development team in **Signing & Capabilities**.
3. Build and run on a **physical device** (Neural Engine is not available in Simulator).
4. On first launch, WhisperKit downloads `large-v3-v20240930_626MB` (~626 MB compressed Large v3 Turbo).
5. Tap the microphone button to start real-time transcription.

To regenerate the Xcode project after editing `project.yml`:

```bash
./bin/xcodegen/bin/xcodegen generate
```

## Architecture

### Model

Uses WhisperKit's **`large-v3-v20240930_626MB`** — the Core ML conversion of **Whisper Large v3 Turbo**, optimized for iPhone. Argmax recommends this variant for iOS: near-large-v3 accuracy at ~5× throughput vs full large-v3, with stateful decoder KV-cache on the Neural Engine.

### Streaming pipeline

The app uses WhisperKit's `AudioStreamTranscriber`, which implements industry-standard streaming ASR:

| Technique | Purpose |
|-----------|---------|
| **VAD gating** | Skip inference on silent buffers; saves battery and reduces hallucinations |
| **1 s minimum buffer** | Accumulate enough audio before each decode pass |
| **Segment confirmation (n=2)** | Keep 2 trailing segments unconfirmed to prevent UI flicker |
| **`clipTimestamps`** | Only decode audio after the last confirmed segment end |
| **Compression-ratio early stop** | Detect repetitive token loops (hallucination guard) |
| **Logprob threshold** | Reject low-confidence decode paths |
| **VAD chunking strategy** | Split long audio at speech boundaries for batch/file mode |
| **Prefix token cache** | Maintain decoder context across streaming windows |

### Neural Engine optimization

```swift
ModelComputeOptions(
    melCompute: .cpuAndGPU,
    audioEncoderCompute: .cpuAndNeuralEngine,
    textDecoderCompute: .cpuAndNeuralEngine
)
```

- **Prewarm** enabled to specialize Core ML models for your device chip on first load
- **4 concurrent workers** on iOS (WhisperKit default for non-macOS)
- Stateful Core ML text decoder with in-place KV-cache (45% decoder latency reduction per Argmax benchmarks)

### UI

- **Confirmed text** (solid) vs **live hypothesis** (dimmed) — mirrors production streaming UX
- Live waveform from VAD energy buffer
- Language picker (auto-detect or fixed language)
- Copy / clear controls

## Project structure

```
OpenTranslate/
├── OpenTranslate/
│   ├── OpenTranslateApp.swift
│   ├── Services/WhisperTranscriptionService.swift
│   ├── ViewModels/TranscriptionViewModel.swift
│   └── Views/
│       ├── ContentView.swift
│       └── WaveformView.swift
├── project.yml
└── OpenTranslate.xcodeproj
```

## Notes

- **Simulator**: Core ML falls back to CPU-only; use a real device for Neural Engine performance.
- **First launch**: Model download requires network; transcription is fully offline afterward.
- **Privacy**: Microphone audio never leaves the device.

## License

App code: MIT. WhisperKit: MIT. Whisper model: OpenAI license.
