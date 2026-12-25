#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${LOCAL_CODEBURN_DIR:-$HOME/.gemini/config/plugins/local-codeburn}"
LAUNCH_AGENT_LABEL="com.local.codeburn-menubar"
LAUNCH_AGENT_PLIST="$HOME/Library/LaunchAgents/${LAUNCH_AGENT_LABEL}.plist"
PURGE=0

usage() {
  cat <<'EOF'
Usage: ./scripts/uninstall.sh [--purge]

Options:
  --purge    Also delete local SQLite cache (~/Library/Caches/CodeBurn)
             and plugin config (~/.gemini/antigravity/plugin_data/local-codeburn)
  -h, --help Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge) PURGE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
  shift
done

if [[ "$(uname -s)" == "Darwin" ]]; then
  UID_NUM="$(id -u)"
  launchctl bootout "gui/${UID_NUM}/${LAUNCH_AGENT_LABEL}" 2>/dev/null || true
  pkill -x CodeBurnBar 2>/dev/null || true
  rm -f "$LAUNCH_AGENT_PLIST"
  echo "[uninstall] Stopped CodeBurnBar and removed LaunchAgent."
fi

if [[ -d "$INSTALL_DIR" ]]; then
  rm -rf "$INSTALL_DIR"
  echo "[uninstall] Removed $INSTALL_DIR"
fi

if [[ "$PURGE" -eq 1 ]]; then
  rm -rf "$HOME/Library/Caches/CodeBurn" "$HOME/.gemini/antigravity/plugin_data/local-codeburn"
  echo "[uninstall] Purged local cache and plugin config."
else
  echo "[uninstall] Preserved user config and SQLite cache (pass --purge to remove)."
fi
