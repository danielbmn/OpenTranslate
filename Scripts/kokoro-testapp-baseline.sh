#!/usr/bin/env bash
# Clone KokoroTestApp and build for the same iPhone to compare synthesis vs OpenTranslate.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEVICE_NAME="${1:-Daniel Phone}"
TESTAPP_DIR="${ROOT}/../KokoroTestApp"
CONFIGURATION="${CONFIGURATION:-Release}"
VOICES_SRC="${ROOT}/OpenTranslate/Resources/voices.npz"
MODEL_SRC="${KOKORO_MODEL_SRC:-}"
TEAM_ID="${DEVELOPMENT_TEAM:-LT5XZ5278F}"

echo "KokoroTestApp baseline — device: $DEVICE_NAME · configuration: $CONFIGURATION"

if [ ! -d "$TESTAPP_DIR" ]; then
  echo "Cloning KokoroTestApp into $(dirname "$TESTAPP_DIR")..."
  git clone --depth 1 https://github.com/mlalma/KokoroTestApp.git "$TESTAPP_DIR"
fi

RES_DIR="$TESTAPP_DIR/Resources"
mkdir -p "$RES_DIR"

if [ -f "$VOICES_SRC" ]; then
  echo "Copying OpenTranslate voices.npz into TestApp Resources..."
  cp "$VOICES_SRC" "$RES_DIR/voices.npz"
fi

# TestApp repo ships an LFS pointer; copy the real model from OpenTranslate install or env.
if [ -z "$MODEL_SRC" ]; then
  for candidate in \
    "$HOME/Library/Application Support/Kokoro/kokoro-v1_0.safetensors" \
    "$HOME/Library/Developer/CoreSimulator/Devices"/*/data/Containers/Data/Application/*/Library/Application\ Support/Kokoro/kokoro-v1_0.safetensors; do
    if [ -f "$candidate" ] && [ "$(stat -f%z "$candidate" 2>/dev/null || stat -c%s "$candidate")" -gt 100000000 ]; then
      MODEL_SRC="$candidate"
      break
    fi
  done
fi

MODEL_DEST="$RES_DIR/kokoro-v1_0.safetensors"
if [ -n "$MODEL_SRC" ] && [ -f "$MODEL_SRC" ]; then
  echo "Copying Kokoro model ($(du -h "$MODEL_SRC" | cut -f1)) into TestApp Resources..."
  cp "$MODEL_SRC" "$MODEL_DEST"
elif [ ! -s "$MODEL_DEST" ] || [ "$(wc -c < "$MODEL_DEST" | tr -d ' ')" -lt 1000000 ]; then
  echo "Downloading kokoro-v1_0.safetensors (327 MB)..."
  curl -L --fail -o "$MODEL_DEST" \
    "https://huggingface.co/mlx-community/Kokoro-82M-bf16/resolve/main/kokoro-v1_0.safetensors"
fi

echo "Building KokoroTestApp ($CONFIGURATION) for team $TEAM_ID..."
DERIVED="$(mktemp -d)"
xcodebuild \
  -project "$TESTAPP_DIR/KokoroTestApp.xcodeproj" \
  -scheme KokoroTestApp \
  -destination "platform=iOS,name=${DEVICE_NAME}" \
  -configuration "$CONFIGURATION" \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  build

APP_PATH="$DERIVED/Build/Products/${CONFIGURATION}-iphoneos/KokoroTestApp.app"
if [ ! -d "$APP_PATH" ]; then
  echo "error: built app not found at $APP_PATH" >&2
  exit 1
fi

echo "Installing KokoroTestApp on ${DEVICE_NAME}..."
xcrun devicectl device install app --device "$DEVICE_NAME" "$APP_PATH"

cat <<EOF

KokoroTestApp installed on ${DEVICE_NAME} ($CONFIGURATION).

On your iPhone:
1. Find the **KokoroTestApp** icon (may need Settings → General → VPN & Device Management → trust if first time)
2. Open it and tap **Say something** — first tap compiles MLX (slow); tap again to hear it clearly
3. Compare with OpenTranslate → Settings → Synthesize only

| TestApp | OpenTranslate | Meaning |
|---------|---------------|---------|
| Speech  | Static (ZCR high) | OpenTranslate integration issue |
| Static  | Static            | Model / MLX / device issue |
| Speech  | Speech (ZCR OK)   | Fixed |

Tip: kokoro-ios README cites Release builds on device after MLX warm-up.

EOF
