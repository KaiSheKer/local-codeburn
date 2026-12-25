#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TARGET_MENUBAR_DIR="${1:-$REPO_ROOT/menubar}"
SWIFT_SRC="${2:-$TARGET_MENUBAR_DIR/CodeBurnBar.swift}"
INFO_PLIST="${3:-$TARGET_MENUBAR_DIR/Info.plist}"
APP_BUNDLE="$TARGET_MENUBAR_DIR/CodeBurnBar.app"
BIN_PATH="$APP_BUNDLE/Contents/MacOS/CodeBurnBar"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "[build-menubar] Skipping: native CodeBurnBar requires macOS." >&2
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "[build-menubar] Error: swiftc not found. Install Xcode Command Line Tools via: xcode-select --install" >&2
  exit 1
fi

if [[ ! -f "$SWIFT_SRC" ]]; then
  echo "[build-menubar] Error: Swift source not found at $SWIFT_SRC" >&2
  exit 1
fi

if [[ ! -f "$INFO_PLIST" ]]; then
  echo "[build-menubar] Error: Info.plist not found at $INFO_PLIST" >&2
  exit 1
fi

MACOS_MAJOR="$(sw_vers -productVersion | awk -F. '{print $1}')"
if [[ "${MACOS_MAJOR:-0}" -lt 26 ]]; then
  echo "[build-menubar] Warning: macOS ${MACOS_MAJOR} detected. CodeBurnBar uses NSGlassEffectView (macOS 26+)." >&2
fi

TMP_BIN="$(mktemp "${TMPDIR:-/tmp}/CodeBurnBar.XXXXXX")"
trap 'rm -f "$TMP_BIN"' EXIT

echo "[build-menubar] Compiling $SWIFT_SRC ..."
swiftc -O "$SWIFT_SRC" -o "$TMP_BIN"

mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$INFO_PLIST" "$APP_BUNDLE/Contents/Info.plist"
cp "$TMP_BIN" "$BIN_PATH"
chmod +x "$BIN_PATH"

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo "[build-menubar] Built $APP_BUNDLE"
