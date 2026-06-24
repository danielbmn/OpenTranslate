#!/bin/bash
# Optional fallback: copy MisakiSwift SPM resources into MisakiSwift.framework.
# Normally NOT needed — Xcode ships MisakiSwift_MisakiSwift.bundle in the app root.
# Use only if Bundle.module lookup fails on device (G2P probe fails in Settings diagnostic).
set -euo pipefail

FRAMEWORK="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/MisakiSwift.framework"
if [ ! -d "$FRAMEWORK" ]; then
  echo "note: MisakiSwift.framework not in app — skipping resource embed"
  exit 0
fi

DD_ROOT="$(dirname "$(dirname "$TARGET_BUILD_DIR")")"
SRC="${DD_ROOT}/SourcePackages/checkouts/MisakiSwift/Resources"

if [ ! -d "$SRC" ]; then
  echo "warning: MisakiSwift Resources not found at ${SRC}"
  exit 0
fi

DEST="${FRAMEWORK}/Resources"
mkdir -p "$DEST"
ditto "$SRC" "$DEST"
echo "Embedded MisakiSwift resources → ${DEST}"
