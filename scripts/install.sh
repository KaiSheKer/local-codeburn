#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

INSTALL_DIR="${LOCAL_CODEBURN_DIR:-$HOME/.gemini/config/plugins/local-codeburn}"
LAUNCH_AGENT_LABEL="com.local.codeburn-menubar"
LAUNCH_AGENT_PLIST="$HOME/Library/LaunchAgents/${LAUNCH_AGENT_LABEL}.plist"

PLUGIN_ONLY=0
NO_LAUNCHAGENT=0

usage() {
  cat <<'EOF'
Usage: ./scripts/install.sh [options]

Options:
  --plugin-only      Install plugin & web dashboard only (skip CodeBurnBar menu bar app)
  --no-launchagent   Build CodeBurnBar.app without installing or starting LaunchAgent
  -h, --help         Show this help message

Environment:
  LOCAL_CODEBURN_DIR Override install target (default: ~/.gemini/config/plugins/local-codeburn)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --plugin-only) PLUGIN_ONLY=1 ;;
    --no-launchagent) NO_LAUNCHAGENT=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
  shift
done

echo "[install] Installing local-codeburn to $INSTALL_DIR ..."
mkdir -p "$INSTALL_DIR"/{assets,bin,menubar,sidecars/codeburn,src,web}

cp "$REPO_ROOT/plugin.json" "$INSTALL_DIR/plugin.json"
cp "$REPO_ROOT/assets/logo.svg" "$INSTALL_DIR/assets/logo.svg"
cp "$REPO_ROOT/bin/codeburn-sidecar" "$INSTALL_DIR/bin/codeburn-sidecar"
cp "$REPO_ROOT/sidecars/codeburn/sidecar.json" "$INSTALL_DIR/sidecars/codeburn/sidecar.json"
cp "$REPO_ROOT/src/server.py" "$REPO_ROOT/src/engine.py" "$REPO_ROOT/src/config.py" "$REPO_ROOT/src/cdp.py" "$INSTALL_DIR/src/"
cp "$REPO_ROOT/web/index.html" "$REPO_ROOT/web/app.js" "$REPO_ROOT/web/styles.css" "$REPO_ROOT/web/bar.js" "$INSTALL_DIR/web/"
cp "$REPO_ROOT/menubar/CodeBurnBar.swift" "$INSTALL_DIR/menubar/CodeBurnBar.swift"
cp "$REPO_ROOT/menubar/Info.plist" "$INSTALL_DIR/menubar/Info.plist"

chmod +x "$INSTALL_DIR/bin/codeburn-sidecar" "$INSTALL_DIR/src/server.py" "$INSTALL_DIR/src/engine.py"
echo "[install] Core plugin & web dashboard installed."

if [[ "$PLUGIN_ONLY" -eq 0 && "$(uname -s)" == "Darwin" ]]; then
  if command -v swiftc >/dev/null 2>&1; then
    UID_NUM="$(id -u)"
    if [[ "$NO_LAUNCHAGENT" -eq 0 ]]; then
      launchctl bootout "gui/${UID_NUM}/${LAUNCH_AGENT_LABEL}" 2>/dev/null || pkill -x CodeBurnBar 2>/dev/null || true
      sleep 0.3
    fi

    if bash "$REPO_ROOT/scripts/build-menubar.sh" \
      "$INSTALL_DIR/menubar" \
      "$INSTALL_DIR/menubar/CodeBurnBar.swift" \
      "$INSTALL_DIR/menubar/Info.plist"; then
      if [[ "$NO_LAUNCHAGENT" -eq 0 ]]; then
        mkdir -p "$HOME/Library/LaunchAgents"
        cat > "$LAUNCH_AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCH_AGENT_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${INSTALL_DIR}/menubar/CodeBurnBar.app/Contents/MacOS/CodeBurnBar</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>StandardOutPath</key>
  <string>/tmp/codeburn-menubar.log</string>
  <key>StandardErrorPath</key>
  <string>/tmp/codeburn-menubar.log</string>
</dict>
</plist>
EOF
        launchctl bootstrap "gui/${UID_NUM}" "$LAUNCH_AGENT_PLIST" 2>/dev/null \
          || launchctl kickstart -k "gui/${UID_NUM}/${LAUNCH_AGENT_LABEL}"
        echo "[install] CodeBurnBar LaunchAgent loaded and started."
      else
        echo "[install] CodeBurnBar.app built (LaunchAgent skipped)."
      fi
    else
      echo "[install] Warning: CodeBurnBar build failed; Web dashboard & Antigravity sidecar are still ready." >&2
    fi
  else
    echo "[install] swiftc not found; skipping native CodeBurnBar build. Install Xcode CLT to enable it." >&2
  fi
fi

cat <<EOF

Done!
- Antigravity sidecar plugin: $INSTALL_DIR
  (Restart Antigravity if the CodeBurn Local side panel does not appear yet.)
- Standalone Web dashboard (works without Antigravity):
  python3 "$INSTALL_DIR/src/server.py" --port 47829
  Open http://127.0.0.1:47829/
EOF
