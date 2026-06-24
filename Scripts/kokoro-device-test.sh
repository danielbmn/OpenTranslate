#!/usr/bin/env bash
# Build Open Translate for a connected iPhone and print Kokoro test instructions.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DEVICE_NAME="${1:-Daniel Phone}"
CONFIGURATION="${CONFIGURATION:-Debug}"

echo "Building for device: $DEVICE_NAME ($CONFIGURATION)"
xcodebuild \
  -scheme OpenTranslate \
  -destination "platform=iOS,name=${DEVICE_NAME}" \
  -configuration "$CONFIGURATION" \
  build

cat <<EOF

Build succeeded ($CONFIGURATION).

Kokoro / MLX requires a physical iPhone (not the simulator).

Cold-start test (no Whisper loaded):
1. Fresh install or force-quit the app
2. Open Settings → Translation Speech → Neural voice
3. Download model if needed (SHA256 verified on download)
4. Tap "Synthesize only" BEFORE ever starting recording
5. Check ZCR < 0.22 (green) and phoneme line in diagnostics

Playback / export:
- "Speak test phrase" plays only when ZCR passes (speech-quality gate)
- "Play anyway" hears static/noise when ZCR fails
- "Share WAV" AirDrops kokoro-diagnostic.wav

Release build (recommended for MLX performance):
  CONFIGURATION=Release ./Scripts/kokoro-device-test.sh "${DEVICE_NAME}"

Gold reference:
  ./Scripts/kokoro-testapp-baseline.sh "${DEVICE_NAME}"

Simulator note: xcodebuild for simulator may fail codesigning SPM resource bundles.
That is expected; use a real device for Kokoro.

EOF
