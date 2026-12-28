# CodeBurn Local (`local-codeburn`)

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)

[English](README.en.md)

100% 本地离线运行的跨工具 AI Token 与费用统计看板，零第三方 Python 依赖，仅监听 `127.0.0.1`。

一套本地引擎同时驱动三个入口：
- **macOS 原生菜单栏常驻应用（`CodeBurnBar`）**：SwiftUI + AppKit Liquid Glass 浮层，实时展示今日/7 天/本月/全量消耗、各 Agent 订阅窗口额度、分模型排行，以及支持热力图 / 折线图（含 MA7 均线与线性/对数纵轴）/ 柱状图切换的历史活跃卡片。
- **Web 大屏看板 & Antigravity 右侧边栏插件**：总览、分模型明细、趋势图、每日钻取、CSV/JSON 导出与自定义单价配置。
- **命令行与 SwiftBar 输出**：支持直接从终端输出 JSON 快照、分 Agent 额度 JSON 或 SwiftBar 格式。

---

## 支持的数据源

全部从本机日志文件只读解析，不上传任何对话内容或统计数据：

| 工具 | 读取路径 | 说明 |
| --- | --- | --- |
| **Antigravity** | `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` | 解析各模型输入/缓存读取/输出 Token；可选读取 `agy-statusline` 的订阅额度采样 |
| **Claude Code** | `~/.claude/projects/**/*.jsonl` | 覆盖主会话与子 Agent 日志，支持 `cc-switch` 已删会话兜底恢复；可选读取 Claude 订阅窗口历史 |
| **Codex** | `~/.codex/sessions/**/*.jsonl(.zst)`、`~/.codex/archived_sessions/` | 支持 `.jsonl` 与 `.jsonl.zst`（需本机安装 `zstd`）及 `state_5.sqlite` 恢复，自动提取最新 7d 额度窗口 |
| **WorkBuddy** | `~/.workbuddy/projects/**/*.jsonl` | 覆盖主会话与子 Agent，支持在菜单栏内设置月度预算上限 |

---

## 核心特性

- **零外部依赖**：后端完全基于 Python 标准库（`http.server`、`sqlite3`、`json` 等）编写，无需 `pip install`。
- **增量 SQLite 缓存**：在 `~/Library/Caches/CodeBurn/local-codeburn-v1.sqlite`（WAL 模式）按文件 `mtime + size` 增量缓存，热刷新约 20–50ms，历史文件后台分批回填。
- **分模型折算花费**：优先读取 `~/.cache/codeburn/litellm-pricing.json`，叠加内置官方单价兜底，也支持在 Web 设置页为任意新模型配置自定义单价（`custom_pricing`）。
- **各 Agent 额度面板**：在菜单栏 2×2 卡片同屏查看 Antigravity（7d/3P）、Claude（5h/7d）、Codex（7d）订阅窗口余量与 WorkBuddy 月度预算进度。
- **多视图历史活跃卡片**：支持 `热力图 / 折线图 / 柱状图` 三种视图切换与 `7天 / 30天 / 90天 / 本月 / 全部` 范围筛选，以及 `Token / 花费 / 次数` 指标切换；折线图内置 7 日均线（MA7）和智能线性/对数纵轴（防极端尖峰压平曲线），柱状图在 `90天 / 全部` 下自动按周聚合，悬停看明细、点击跳转对应日期的 Web 看板。
- **独立或插件双模式运行**：既可以作为 Antigravity Sidecar 插件常驻右侧栏，也可以直接运行 `src/server.py` 独立启动本地 Web 服务；Antigravity 关闭时 `CodeBurnBar` 自动回退直调 `engine.py`。

---

## 环境要求

- **后端引擎 & Web 看板**：Python 3.10+（零第三方依赖）
- **Codex `.jsonl.zst` 解压（可选）**：`brew install zstd`
- **原生菜单栏应用 `CodeBurnBar`（可选）**：macOS 26+（使用原生 `NSGlassEffectView`）及 Xcode Command Line Tools（`xcode-select --install`）

---

## 快速安装

```bash
git clone https://github.com/KaiSheKer/local-codeburn.git
cd local-codeburn
./scripts/install.sh
```

`install.sh` 默认会完成以下操作：
1. 将插件与前端资源安装到 `~/.gemini/config/plugins/local-codeburn/`
2. 调用 `scripts/build-menubar.sh` 编译 `menubar/CodeBurnBar.swift` 为 `CodeBurnBar.app` 并执行本地签名
3. 生成并加载 `~/Library/LaunchAgents/com.local.codeburn-menubar.plist`，开机自动启动菜单栏图标

常用安装参数：

```bash
# 仅安装 Antigravity 插件与 Web 看板，不编译菜单栏应用
./scripts/install.sh --plugin-only

# 编译 CodeBurnBar.app，但不注册开机自启 LaunchAgent
./scripts/install.sh --no-launchagent
```

---

## 独立启动 Web 看板（不依赖 Antigravity）

如果不使用 Antigravity，也可以直接启动本地 HTTP 服务查看完整 Web 看板：

```bash
python3 ~/.gemini/config/plugins/local-codeburn/src/server.py --port 47829
```

浏览器打开 `http://127.0.0.1:47829/` 即可使用。

---

## 命令行调用

`src/engine.py` 支持直接命令行输出，方便接入脚本或 SwiftBar：

```bash
# 输出今日统计 JSON 快照（range: today | 7d | month | 30d | 90d | all）
python3 src/engine.py --json --range today

# 按工具筛选（tool: all | antigravity | claude_code | codex | workbuddy）
python3 src/engine.py --json --range month --tool codex

# 输出菜单栏紧凑 JSON
python3 src/engine.py --menubar-json

# 仅读取各 Agent 额度 JSON
python3 src/engine.py --quotas-json

# 清空 SQLite 缓存并全量重扫
python3 src/engine.py --json --range month --rebuild-cache
```

单独编译菜单栏应用：

```bash
./scripts/build-menubar.sh
```

---

## 合并另一台 Mac 的用量历史

支持把其他 Mac 的历史用量导出为几十 KB 的纯数字汇总 JSON（不含任何对话文本或项目路径），直接合并进本机全局总账。

**第 1 步：在另一台 Mac 上导出快照**（无需完整安装插件，直接克隆仓库或单拷 `src/engine.py` 即可运行）：

```bash
# 方式 A：未安装过本仓库时，直接下载单文件导出到桌面
curl -fsSL https://raw.githubusercontent.com/KaiSheKer/local-codeburn/main/src/engine.py -o /tmp/codeburn_export.py \
  && python3 /tmp/codeburn_export.py --export-device -o ~/Desktop/other-mac.json \
  && rm -f /tmp/codeburn_export.py

# 方式 B：已安装本插件时直接运行
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --export-device -o ~/Desktop/other-mac.json
```

**第 2 步：把 `other-mac.json` AirDrop 或拷贝到主力 Mac，然后导入：**

```bash
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --import-device ~/Downloads/other-mac.json
```

导入后 15–30 秒内菜单栏与 Web 看板会自动合并生效，且具备三项防重保护：
- **独立于本地缓存**：存放在 `~/.gemini/antigravity/plugin_data/local-codeburn/imports/`，点击「重建缓存」不会清掉已导入的历史；
- **重复更新不双算**：以后在另一台 Mac 重新导出并再次 `--import-device` 时，按设备 ID 自动覆盖旧快照；误导入本机快照会自动拦截/跳过；
- **导出不回环**：`--export-device` 仅导出本机原始日志，不包含 `imports/` 里的其他设备数据。

查看或移除已导入设备：

```bash
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --list-imports
python3 ~/.gemini/config/plugins/local-codeburn/src/engine.py --remove-import <设备名或文件名>
```

---

## 目录结构

```text
local-codeburn/
├── plugin.json                  # Antigravity 插件声明
├── assets/
│   └── logo.svg                 # 应用图标
├── bin/
│   └── codeburn-sidecar         # Sidecar 启动脚本
├── sidecars/codeburn/
│   └── sidecar.json             # Antigravity AUX_PANE 配置
├── src/
│   ├── server.py                # 127.0.0.1 本地 HTTP 服务与后台增量刷新线程
│   ├── engine.py                # 多工具日志解析、SQLite 缓存、单价折算与额度读取引擎
│   ├── config.py                # 本地配置与运行时端口状态读写
│   └── cdp.py                   # 可选的本地 CDP 输入框状态栏注入器
├── web/
│   ├── index.html               # Web 看板入口（总览 / 分模型 / 趋势 / 设置）
│   ├── app.js                   # 看板前端逻辑与图表渲染
│   ├── styles.css               # 深浅双色样式
│   └── bar.js                   # 输入框状态栏脚本
├── menubar/
│   ├── CodeBurnBar.swift        # macOS 原生 Liquid Glass 菜单栏应用源码
│   └── Info.plist               # App Bundle 配置模板
└── scripts/
    ├── install.sh               # 一键安装与 LaunchAgent 配置
    ├── build-menubar.sh         # 编译并签名 CodeBurnBar.app
    └── uninstall.sh             # 卸载脚本
```

---

## 本地数据与配置位置

- 配置文件：`~/.gemini/antigravity/plugin_data/local-codeburn/config.json`
- 运行端口状态：`~/.gemini/antigravity/plugin_data/local-codeburn/runtime.json`
- SQLite 增量缓存：`~/Library/Caches/CodeBurn/local-codeburn-v1.sqlite`
- 菜单栏日志：`/tmp/codeburn-menubar.log`

---

## 卸载

```bash
# 停止菜单栏应用并移除插件（保留配置与缓存）
./scripts/uninstall.sh

# 连同本地配置与 SQLite 缓存一起清除
./scripts/uninstall.sh --purge
```

---

## 致谢与参考

本项目在设计与实现过程中受到以下开源项目的直接启发，特此致谢：

- **[BlueOcean223/agy-statusline](https://github.com/BlueOcean223/agy-statusline)**：本项目的 Antigravity 插件结构（`sidecar.json` + `AUX_PANE` 侧栏 Web 看板）与本地 CDP 输入框状态栏思路源自该项目；Antigravity 订阅额度卡片也支持直接读取其写入的本地额度采样文件（`quota-samples.json`）。
- **[getagentseal/codeburn](https://github.com/getagentseal/codeburn)**（原 `agentseal/codeburn`）：本地跨工具 AI Token 统计与分模型花费折算的产品形态与命名灵感来源，本项目兼容其本地单价缓存（`~/.cache/codeburn/litellm-pricing.json`）并与 CLI 互补使用。
- **[the-shop/mitnc](https://github.com/the-shop/mitnc)**：提供本项目使用的 `MITNC-1.1`（MIT + No Capture）协议文本。

---

## License

[MITNC-1.1 (MIT + No Capture License)](LICENSE) — Source-Available (`SPDX-License-Identifier: LicenseRef-MITNC-1.1`)
