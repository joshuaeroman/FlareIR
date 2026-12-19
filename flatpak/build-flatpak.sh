#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_ID="com.joshuaroman.FlareIR"
BUILD_ROOT="$APP_DIR/build/flatpak"
REPO_DIR="$BUILD_ROOT/repo"
OUT_BUNDLE="$BUILD_ROOT/${APP_ID}.flatpak"
SKIP_FLUTTER=0

if [[ "${1:-}" == "--skip-flutter" ]]; then
  SKIP_FLUTTER=1
fi

if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
  echo "==> Building Flutter Linux release bundle..."
  export PATH="${HOME}/flutter/bin:${PATH}"
  (cd "$APP_DIR" && flutter build linux --release)
fi

mkdir -p "$BUILD_ROOT"
rm -rf "$BUILD_ROOT/state" "$BUILD_ROOT/build-dir" "$REPO_DIR"

echo "==> Packaging Flatpak ($APP_ID)..."
if command -v flatpak-builder >/dev/null 2>&1; then
  flatpak-builder --force-clean --repo="$REPO_DIR" --state-dir="$BUILD_ROOT/state" \
    "$BUILD_ROOT/build-dir" "$SCRIPT_DIR/${APP_ID}.yml"
else
  flatpak run org.flatpak.Builder --force-clean --repo="$REPO_DIR" --state-dir="$BUILD_ROOT/state" \
    "$BUILD_ROOT/build-dir" "$SCRIPT_DIR/${APP_ID}.yml"
fi

echo "==> Exporting single-file bundle..."
flatpak build-bundle "$REPO_DIR" "$OUT_BUNDLE" "$APP_ID"
echo "==> Done! Install with:"
echo "    flatpak install --user --reinstall -y \"$OUT_BUNDLE\""
