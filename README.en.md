# CodeBurn Local (`local-codeburn`)

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)

[简体中文](README.md)

A 100% local, offline, zero-dependency AI token & cost telemetry suite bound strictly to `127.0.0.1`.

One shared SQLite-cached Python engine powers three interfaces:
- **Native macOS Menu Bar App (`CodeBurnBar`)**: SwiftUI + AppKit Liquid Glass popover displaying today / 7d / month / all-time usage, per-agent subscription quotas, per-model breakdown, and a multi-view history card (Heatmap / Line + MA7 / Bar).
- **Web Dashboard & Antigravity Side Panel**: Overview, per-model table, trends, daily drill-down, CSV/JSON export, and custom pricing editor.
- **CLI & SwiftBar Output**: Direct JSON snapshots, quota JSON, or SwiftBar output from `src/engine.py`.

---

## Supported Local Data Sources

All logs are read locally in read-only mode. No prompts, transcripts, or telemetry ever leave your machine.

| Tool | Local Log Path | Notes |
| --- | --- | --- |
| **Antigravity** | `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` | Tracks input/cache-read/output tokens per model; optionally reads `agy-statusline` quota samples |
| **Claude Code** | `~/.claude/projects/**/*.jsonl` | Main + subagent logs, optional `cc-switch` deleted-session recovery, and Claude subscription window status |
| **Codex** | `~/.codex/sessions/**/*.jsonl(.zst)`, `~/.codex/archived_sessions/` | Supports `.jsonl` & `.jsonl.zst` (requires `zstd`), `state_5.sqlite` recovery, and latest 7d rate-limit snapshot |
| **WorkBuddy** | `~/.workbuddy/projects/**/*.jsonl` | Main + subagent logs with configurable monthly budget progress in the menu bar |

---

## Highlights

- **Zero external Python dependencies**: Uses only the Python standard library (`http.server`, `sqlite3`, `json`, etc.).
- **Incremental SQLite WAL cache**: Caches parsed file summaries by `(mtime, size)` at `~/Library/Caches/CodeBurn/local-codeburn-v1.sqlite` (~20–50ms warm refresh, background history backfill).
- **Per-model cost estimation**: Reads `~/.cache/codeburn/litellm-pricing.json` if present, falls back to built-in model rates, and supports per-model overrides (`custom_pricing`) in Settings.
- **Per-agent quota grid**: 2×2 menu bar card tracking Antigravity (7d/3P), Claude (5h/7d), Codex (7d), and WorkBuddy monthly budget.
- **Multi-view history card**: Switch between Heatmap, Line (with 7-day moving average and smart Linear/Log Y-axis for outlier spikes), and Bar (daily for short windows, auto-aggregated weekly for 90d / All) across `7d / 30d / 90d / Month / All` ranges and `Token / Cost / Calls` metrics, with hover inspection and click-through to the Web dashboard.
- **Works with or without Antigravity**: Runs as an Antigravity `AUX_PANE` sidecar plugin or as a standalone local HTTP server; `CodeBurnBar` automatically falls back to direct `engine.py` execution when the sidecar is not running.

---

## Requirements

- **Backend & Web Dashboard**: Python 3.10+ (stdlib only)
- **Codex `.jsonl.zst` archives (optional)**: `brew install zstd`
- **Native `CodeBurnBar` menu bar app (optional)**: macOS 26+ (`NSGlassEffectView`) and Xcode Command Line Tools (`xcode-select --install`)

---

## Quick Install

```bash
git clone https://github.com/KaiSheKer/local-codeburn.git
cd local-codeburn
./scripts/install.sh
```

By default `install.sh`:
1. Installs the plugin and web assets into `~/.gemini/config/plugins/local-codeburn/`
2. Compiles `menubar/CodeBurnBar.swift` into `CodeBurnBar.app` via `scripts/build-menubar.sh` and ad-hoc signs it
3. Installs and starts `~/Library/LaunchAgents/com.local.codeburn-menubar.plist`

Optional flags:

```bash
# Install Antigravity plugin & Web dashboard only (skip native menu bar build)
./scripts/install.sh --plugin-only

# Build CodeBurnBar.app without registering a LaunchAgent
./scripts/install.sh --no-launchagent
```

---

## Standalone Web Dashboard

You can run the local web dashboard independently without Antigravity:

```bash
python3 ~/.gemini/config/plugins/local-codeburn/src/server.py --port 47829
```

Then open `http://127.0.0.1:47829/` in your browser.

---

## CLI Usage

```bash
# JSON snapshot (range: today | 7d | month | 30d | 90d | all)
python3 src/engine.py --json --range today

# Filter by tool (all | antigravity | claude_code | codex | workbuddy)
python3 src/engine.py --json --range month --tool codex

# Compact menubar payload JSON
python3 src/engine.py --menubar-json

# Fast per-agent quotas JSON only
python3 src/engine.py --quotas-json

# Rebuild SQLite cache from scratch
python3 src/engine.py --json --range month --rebuild-cache
```

Build only the menu bar app:

```bash
./scripts/build-menubar.sh
```

---

## Merge History from Another Mac

You can export usage history from another Mac as a tiny (~50–100 KB) aggregated JSON snapshot containing only `(date, tool, model)` counts (zero prompts or transcripts) and merge it into your primary Mac's unified ledger.

**Step 1 — Export on the other Mac** (`src/engine.py` runs standalone with zero dependencies):

```bash
# Without installing the plugin: download engine.py temporarily and export to Desktop
curl -fsSL https://raw.githubusercontent.com/KaiSheKer/local-codeburn/main/src/engine.py -o /tmp/codeburn_export.py \
  && python3 /tmp/codeburn_export.py --export-device -o ~/Desktop/other-mac.json \
  && rm -f /tmp/codeburn_export.py

# Or if local-codeburn is already installed:
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --export-device -o ~/Desktop/other-mac.json
```

**Step 2 — AirDrop / copy `other-mac.json` to your primary Mac and import:**

```bash
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --import-device ~/Downloads/other-mac.json
```

Merged totals appear automatically in both `CodeBurnBar` and the Web dashboard within 15–30 seconds:
- Stored under `~/.gemini/antigravity/plugin_data/local-codeburn/imports/` (preserved across cache rebuilds).
- Deduplicated by `device_id`: re-importing an updated export replaces the older file automatically, and importing the same Mac's own snapshot is blocked.
- `--export-device` exports local-only logs (excluding `imports/`) to prevent feedback loops.

Manage imported snapshots:

```bash
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --list-imports
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --remove-import <name-or-file>
```

---

## Uninstall

```bash
# Stop CodeBurnBar and remove plugin files (keeps config & cache)
./scripts/uninstall.sh

# Remove everything including local config & SQLite cache
./scripts/uninstall.sh --purge
```

---

## Acknowledgements

This project was directly inspired by the following open-source projects:

- **[BlueOcean223/agy-statusline](https://github.com/BlueOcean223/agy-statusline)**: Inspired the Antigravity sidecar plugin architecture (`sidecar.json` + `AUX_PANE` web dashboard) and local CDP chat-bar injection; the Antigravity quota card also integrates with its local `quota-samples.json` output when installed.
- **[getagentseal/codeburn](https://github.com/getagentseal/codeburn)** (formerly `agentseal/codeburn`): Inspired the local multi-tool AI token & cost telemetry workflow and name; this project stays compatible with its local LiteLLM pricing cache (`~/.cache/codeburn/litellm-pricing.json`).
- **[the-shop/mitnc](https://github.com/the-shop/mitnc)**: Author of the `MITNC-1.1` (MIT + No Capture) license used by this repository.

---

## License

[MITNC-1.1 (MIT + No Capture License)](LICENSE) — Source-Available (`SPDX-License-Identifier: LicenseRef-MITNC-1.1`)
