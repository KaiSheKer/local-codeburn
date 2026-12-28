#!/usr/bin/env python3
"""
Local global AI usage engine for local-codeburn (100% offline, zero external deps).

Tracks and aggregates token usage & estimated API-equivalent cost by model, tool, and day
across all local AI coding tools on macOS:
  - Claude Code (~/.claude/projects main + subagents + cc-switch deleted-session recovery)
  - Codex (~/.codex/sessions .jsonl/.jsonl.zst + archived_sessions + state_5/cc-switch recovery)
  - Antigravity (~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl)
  - WorkBuddy (~/.workbuddy/projects main + subagents)

Uses a SQLite incremental per-file cache (WAL mode) so:
  - Sidecar, Antigravity input statusbar, and macOS SwiftBar share identical numbers.
  - Warm refresh takes ~20-50ms; cold history backfill runs incrementally in background.
"""

from __future__ import annotations

import argparse
from collections import defaultdict
import csv
from datetime import date, datetime, timedelta
import hashlib
import io
import json
import os
from pathlib import Path
import re
import socket
import sqlite3
import subprocess
import sys
import threading
import time
from typing import Any
import uuid

try:
    from config import IMPORTS_DIR, load_config, read_runtime_state
except ImportError:
    IMPORTS_DIR = Path.home() / ".gemini" / "antigravity" / "plugin_data" / "local-codeburn" / "imports"

    def load_config() -> dict[str, Any]:
        return {
            "enabled_tools": {
                "claude_code": True,
                "codex": True,
                "antigravity": True,
                "workbuddy": True,
            },
            "recover_deleted": True,
            "backfill_history": True,
            "backfill_days": 365,
            "custom_pricing": {},
            "budgets": {},
        }

    def read_runtime_state() -> dict[str, Any]:
        return {}

HOME = Path.home()
CACHE_DIR = HOME / "Library" / "Caches" / "CodeBurn"
SQLITE_CACHE_PATH = CACHE_DIR / "local-codeburn-v1.sqlite"
LEGACY_JSON_CACHE_PATH = CACHE_DIR / "menubar-cache-v1.json"
LITELLM_PRICING_PATH = HOME / ".cache" / "codeburn" / "litellm-pricing.json"
CCSWITCH_DB_PATH = HOME / ".cc-switch" / "cc-switch.db"
CODEX_STATE_DB_PATH = HOME / ".codex" / "state_5.sqlite"
CODEX_QUOTA_CACHE_PATH = CACHE_DIR / "codex-quota-cache.json"
AGY_QUOTA_PATH = HOME / ".gemini" / "antigravity" / "plugin_data" / "agy-statusline" / "quota-samples.json"
AGY_HISTORY_PATH = HOME / ".gemini" / "antigravity" / "plugin_data" / "agy-statusline" / "usage-history.json"
CLAUDE_QUOTA_PATH = HOME / "Library" / "Application Support" / "Claude" / "plan-usage-history.json"
LEGACY_CODEBURN_CONFIG_PATH = HOME / ".config" / "codeburn" / "config.json"
ZSTDCAT_BIN = "/opt/homebrew/bin/zstdcat"
CODEBURN_BIN = "/opt/homebrew/bin/codeburn"

ISO_FRAC_RE = re.compile(r"\.(\d+)(?=[+-]\d{2}:?\d{2}$|$)")

TOOL_ORDER = ("antigravity", "claude_code", "codex", "workbuddy")

TOOL_META: dict[str, dict[str, str]] = {
    "antigravity": {"name": "Antigravity", "short": "AGY", "color": "#4f8cff"},
    "claude_code": {"name": "Claude Code", "short": "CC", "color": "#f59e0b"},
    "codex": {"name": "Codex", "short": "CDX", "color": "#10b981"},
    "workbuddy": {"name": "WorkBuddy", "short": "WB", "color": "#a855f7"},
}

MODEL_LABELS: dict[str, str] = {
    "claude-opus-5-5": "Opus 5.5",
    "claude-fable-5-2": "Fable 5.2",
    "claude-fable-5-1": "Fable 5.1",
    "claude-fable-5": "Fable 5",
    "claude-sonnet-5-5": "Sonnet 5.5",
    "claude-sonnet-5": "Sonnet 5",
    "claude-haiku-5-5": "Haiku 5.5",
    "claude-opus-4-7": "Opus 4.7",
    "claude-opus-4-6": "Opus 4.6",
    "claude-opus-4-5": "Opus 4.5",
    "claude-sonnet-4-6": "Sonnet 4.6",
    "claude-sonnet-4-5": "Sonnet 4.5",
    "claude-haiku-4-5": "Haiku 4.5",
    "gpt-6-astra": "GPT-6 Astra",
    "gpt-6.2-astra": "GPT-6.2 Astra",
    "gpt-6.1-sol": "GPT-6.1 Sol",
    "gpt-6-sol": "GPT-6 Sol",
    "gpt-6-luna": "GPT-6 Luna",
    "gpt-6.1-terra": "GPT-6.1 Terra",
    "gpt-5.6-terra": "GPT-5.6 Terra",
    "gemini-4-neon-xhigh": "Gemini 4 Neon XH",
    "gemini-4-neon-high": "Gemini 4 Neon H",
    "gemini-4-neon": "Gemini 4 Neon",
    "gemini-4-hydrogen-high": "Gemini 4 Hydr H",
    "gemini-4-hydrogen-tiered-high": "Gemini 4 Hydr TH",
    "gemini-4-hydrogen-tiered-xhigh": "Gemini 4 Hydr TXH",
    "gemini-4-argon": "Gemini 4 Argon",
    "gemini-4-carbon": "Gemini 4 Carbon",
    "gemini-pro-orchestrator-neon": "Gemini Pro Orch",
    "gemini-flash-worker-agy": "Gemini Flash Wkr",
    "hy4-free": "HY4 Free",
    "hy4": "HY4",
    "step-5-preview": "Step 5 Preview",
}

OFFICIAL_FALLBACK_PRICES: dict[str, tuple[float, float, float, float]] = {
    # (input, output, cache_write, cache_read) per token
    "gemini-4-neon": (3.0 / 1e6, 15.0 / 1e6, 0.0, 0.15 / 1e6),
    "gemini-pro-orchestrator-neon": (3.0 / 1e6, 15.0 / 1e6, 0.0, 0.15 / 1e6),
    "gemini-4-hydrogen": (1.5 / 1e6, 7.5 / 1e6, 0.0, 0.075 / 1e6),
    "gemini-4-argon": (4.0 / 1e6, 20.0 / 1e6, 0.0, 0.20 / 1e6),
    "gemini-4-carbon": (4.0 / 1e6, 20.0 / 1e6, 0.0, 0.20 / 1e6),
    "gemini-flash-worker-agy": (0.75 / 1e6, 3.75 / 1e6, 0.0, 0.075 / 1e6),
    "gpt-6.2-astra": (8.0 / 1e6, 40.0 / 1e6, 0.0, 0.40 / 1e6),
    "gpt-6.1-terra": (1.0 / 1e6, 5.0 / 1e6, 0.0, 0.10 / 1e6),
    "gpt-6.1-sol": (2.0 / 1e6, 10.0 / 1e6, 2.5 / 1e6, 0.10 / 1e6),
    "hy4-free": (0.0, 0.0, 0.0, 0.0),
    "hy4": (0.84 / 1e6, 2.52 / 1e6, 0.0, 0.042 / 1e6),
    "step-5-preview": (0.98 / 1e6, 2.80 / 1e6, 0.0, 0.10 / 1e6),
}


def get_local_tz():
    return datetime.now().astimezone().tzinfo


def parse_ts(val: Any) -> float | None:
    if val is None:
        return None
    if isinstance(val, (int, float)):
        return val / 1000.0 if val > 1e12 else float(val)
    if isinstance(val, str):
        s = val.strip()
        if not s:
            return None
        if s.isdigit():
            n = int(s)
            return n / 1000.0 if n > 1e12 else float(n)
        try:
            if s.endswith("Z"):
                s = s[:-1] + "+00:00"
            s = ISO_FRAC_RE.sub(lambda m: "." + (m.group(1)[:6]).ljust(6, "0"), s)
            return datetime.fromisoformat(s).timestamp()
        except Exception:
            return None
    return None


def ts_to_local_day(ts: float, local_tz) -> str:
    return datetime.fromtimestamp(ts, tz=local_tz).strftime("%Y-%m-%d")


def short_model(name: str) -> str:
    if not name:
        return "unknown"
    clean = name.strip()
    if clean.startswith("custom-local:"):
        clean = clean[len("custom-local:"):]
    if clean in MODEL_LABELS:
        return MODEL_LABELS[clean]
    for k, v in MODEL_LABELS.items():
        if clean.startswith(k):
            return v
    if len(clean) > 22:
        return clean[:21] + "…"
    return clean


def model_family(name: str) -> str:
    m = (name or "").lower()
    if m.startswith("custom-local:"):
        m = m[len("custom-local:"):]
    if "claude" in m or "opus" in m or "sonnet" in m or "haiku" in m or "fable" in m:
        return "Claude"
    if "gemini" in m:
        return "Gemini"
    if "gpt" in m or "o1" in m or "o3" in m or "o4" in m or "codex" in m:
        return "OpenAI"
    if "hy4" in m or "hunyuan" in m:
        return "Hunyuan"
    if "step" in m:
        return "StepFun"
    if "deepseek" in m:
        return "DeepSeek"
    if "qwen" in m:
        return "Qwen"
    return "Other"


def fmt_tokens(n: float) -> str:
    if n >= 1_000_000_000:
        return f"{n / 1_000_000_000:.2f}B"
    if n >= 1_000_000:
        v = n / 1_000_000
        return f"{v:.1f}M" if v < 100 else f"{v:.0f}M"
    if n >= 1_000:
        v = n / 1_000
        return f"{v:.1f}K" if v < 100 else f"{v:.0f}K"
    return str(int(n))


def fmt_tokens_cn(n: float) -> str:
    if n >= 100_000_000:
        return f"{n / 100_000_000:.2f}亿"
    if n >= 10_000:
        v = n / 10_000
        return f"{v:.1f}万" if v < 100 else f"{v:.0f}万"
    return f"{int(n):,}"


def fmt_cost(c: float) -> str:
    if c >= 1000:
        return f"${c:,.0f}"
    if c >= 0.01:
        return f"${c:.2f}"
    if c > 0:
        return f"${c:.3f}"
    return "$0.00"


def mini_bar(value: float, max_value: float, width: int = 8) -> str:
    if max_value <= 0 or value <= 0:
        return "·" * width
    filled = round((value / max_value) * width)
    filled = max(1 if value > 0 else 0, min(width, filled))
    return "█" * filled + "·" * (width - filled)


def safe_text(s: str) -> str:
    return str(s).replace("|", "/").replace("\n", " ").strip()


def make_bucket() -> dict[str, Any]:
    return {
        "calls": 0,
        "uncached_input": 0,
        "cache_write": 0,
        "cache_read": 0,
        "output": 0,
        "total": 0,
        "cost": 0.0,
        "priced_tokens": 0,
    }


def add_bucket(
    b: dict[str, Any],
    calls: int,
    in_new: int,
    cw: int,
    cr: int,
    out: int,
    cost: float = 0.0,
    is_priced: bool = False,
) -> None:
    tot = in_new + cw + cr + out
    b["calls"] += calls
    b["uncached_input"] += in_new
    b["cache_write"] += cw
    b["cache_read"] += cr
    b["output"] += out
    b["total"] += tot
    b["cost"] += cost
    if is_priced:
        b["priced_tokens"] += tot


def bucket_cache_hit(b: dict[str, Any]) -> float | None:
    in_tot = b["uncached_input"] + b["cache_write"] + b["cache_read"]
    if in_tot <= 0:
        return None
    return b["cache_read"] / in_tot


# ============================================================
# Local Pricing Loader (LiteLLM cache + cc-switch + fallbacks + custom overrides)
# ============================================================
def load_pricing(custom_pricing: dict[str, dict[str, float]] | None = None) -> dict[str, tuple[float, float, float, float]]:
    prices: dict[str, tuple[float, float, float, float]] = {}

    if LITELLM_PRICING_PATH.exists():
        try:
            raw = json.loads(LITELLM_PRICING_PATH.read_text(encoding="utf-8"))
            data = raw.get("data", {})
            for k, v in data.items():
                if not isinstance(v, dict):
                    continue
                prices[k.lower()] = (
                    float(v.get("inputCostPerToken") or 0),
                    float(v.get("outputCostPerToken") or 0),
                    float(v.get("cacheWriteCostPerToken") or 0),
                    float(v.get("cacheReadCostPerToken") or 0),
                )
        except Exception:
            pass

    if CCSWITCH_DB_PATH.exists():
        try:
            conn = sqlite3.connect(f"file:{CCSWITCH_DB_PATH}?mode=ro", uri=True, timeout=1.0)
            for mid, inp_m, out_m, cr_m, cw_m in conn.execute(
                "SELECT model_id, input_cost_per_million, output_cost_per_million, "
                "cache_read_cost_per_million, cache_creation_cost_per_million FROM model_pricing"
            ):
                k = str(mid or "").lower()
                if not k or k in prices:
                    continue
                try:
                    prices[k] = (
                        float(inp_m or 0) / 1e6,
                        float(out_m or 0) / 1e6,
                        float(cw_m or 0) / 1e6,
                        float(cr_m or 0) / 1e6,
                    )
                except Exception:
                    pass
            conn.close()
        except Exception:
            pass

    for k, v in OFFICIAL_FALLBACK_PRICES.items():
        if k not in prices:
            prices[k] = v

    if isinstance(custom_pricing, dict):
        for mk, vals in custom_pricing.items():
            if not isinstance(vals, dict):
                continue
            k = str(mk).strip().lower()
            if not k:
                continue
            prices[k] = (
                float(vals.get("input") or 0.0) / 1e6,
                float(vals.get("output") or 0.0) / 1e6,
                float(vals.get("cache_write") or 0.0) / 1e6,
                float(vals.get("cache_read") or 0.0) / 1e6,
            )

    return prices


def lookup_price(model: str, prices: dict[str, tuple[float, float, float, float]]) -> tuple[float, float, float, float] | None:
    if not model:
        return None
    m = model.lower().strip()
    if m.startswith("custom-local:"):
        m = m[len("custom-local:"):]
    if m in prices:
        return prices[m]
    parts = m.rsplit("-", 1)
    if len(parts) == 2 and parts[1].isdigit() and len(parts[1]) == 8 and parts[0] in prices:
        return prices[parts[0]]
    best = None
    best_len = 0
    for k, v in prices.items():
        if m.startswith(k + "-") or m.startswith(k + ":"):
            if len(k) > best_len:
                best = v
                best_len = len(k)
    return best


def calc_cost(
    model: str,
    in_new: int,
    cw: int,
    cr: int,
    out: int,
    prices: dict[str, tuple[float, float, float, float]],
) -> tuple[float, bool]:
    p = lookup_price(model, prices)
    if p is None:
        return 0.0, False
    p_in, p_out, p_cw, p_cr = p
    return in_new * p_in + out * p_out + cw * p_cw + cr * p_cr, True


# ============================================================
# Fast binary-prefiltered local log parsers
# ============================================================
def parse_claude_file(fp: str, local_tz) -> list[list[Any]]:
    """Returns deduplicated rows: [dedup_key, day, model, in_new, cw, cr, out]."""
    per_key: dict[str, list[Any]] = {}
    no_key: list[list[Any]] = []
    try:
        with open(fp, "rb") as fh:
            for raw in fh:
                if b'"usage"' not in raw:
                    continue
                try:
                    d = json.loads(raw)
                except Exception:
                    continue
                msg = d.get("message")
                if not isinstance(msg, dict):
                    continue
                u = msg.get("usage")
                if not isinstance(u, dict):
                    continue
                ts = parse_ts(d.get("timestamp"))
                if ts is None:
                    continue
                model = msg.get("model") or "unknown"
                in_new = int(u.get("input_tokens") or 0)
                cw = int(u.get("cache_creation_input_tokens") or 0)
                cr = int(u.get("cache_read_input_tokens") or 0)
                out = int(u.get("output_tokens") or 0)
                if in_new == 0 and cw == 0 and cr == 0 and out == 0:
                    continue
                day = ts_to_local_day(ts, local_tz)
                key = msg.get("id") or d.get("requestId") or ""
                rec = [key, day, model, in_new, cw, cr, out]
                if key:
                    prev = per_key.get(key)
                    if prev is None or (out, in_new + cw + cr) >= (prev[6], prev[3] + prev[4] + prev[5]):
                        per_key[key] = rec
                else:
                    no_key.append(rec)
    except Exception:
        pass
    return list(per_key.values()) + no_key


def _iter_codex_lines_bin(fp: str):
    if fp.endswith(".zst"):
        zcat = ZSTDCAT_BIN if os.path.exists(ZSTDCAT_BIN) else "zstdcat"
        p = subprocess.Popen(
            [zcat, fp],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        assert p.stdout is not None
        try:
            for raw in p.stdout:
                yield raw
        finally:
            try:
                p.stdout.close()
            except Exception:
                pass
            p.wait()
    else:
        with open(fp, "rb") as fh:
            for raw in fh:
                yield raw


def parse_codex_file(fp: str, local_tz) -> dict[str, list[int]]:
    """Returns dict 'day\\tmodel' -> [calls, in_new, cw, cr, out]."""
    agg: dict[str, list[int]] = {}
    session_model = "unknown"
    prev_tot: tuple[int, int, int, int, int] | None = None
    try:
        for raw in _iter_codex_lines_bin(fp):
            if b'"turn_context"' in raw or b'"session_meta"' in raw:
                try:
                    d = json.loads(raw)
                    t = d.get("type")
                    p = d.get("payload") or {}
                    if t in ("turn_context", "session_meta") and p.get("model"):
                        session_model = p["model"]
                except Exception:
                    pass
                continue
            if b'"token_count"' not in raw:
                continue
            try:
                d = json.loads(raw)
            except Exception:
                continue
            if d.get("type") != "event_msg":
                continue
            payload = d.get("payload") or {}
            if payload.get("type") != "token_count":
                continue
            info = payload.get("info")
            if not isinstance(info, dict):
                continue
            tot = info.get("total_token_usage")
            last = info.get("last_token_usage")
            if not isinstance(tot, dict):
                continue

            cur_in = int(tot.get("input_tokens") or 0)
            cur_cached = int(tot.get("cached_input_tokens") or 0)
            cur_cw = int(tot.get("cache_write_input_tokens") or 0)
            cur_out = int(tot.get("output_tokens") or 0)
            cur_tot = int(tot.get("total_tokens") or (cur_in + cur_out))
            cur_tuple = (cur_in, cur_cached, cur_cw, cur_out, cur_tot)

            if prev_tot == cur_tuple:
                continue

            if prev_tot is None:
                d_in, d_cached, d_cw, d_out = cur_in, cur_cached, cur_cw, cur_out
            elif cur_tot >= prev_tot[4] and cur_in >= prev_tot[0] and cur_out >= prev_tot[3]:
                d_in = cur_in - prev_tot[0]
                d_cached = max(0, cur_cached - prev_tot[1])
                d_cw = max(0, cur_cw - prev_tot[2])
                d_out = cur_out - prev_tot[3]
            else:
                if isinstance(last, dict):
                    d_in = int(last.get("input_tokens") or 0)
                    d_cached = int(last.get("cached_input_tokens") or 0)
                    d_cw = int(last.get("cache_write_input_tokens") or 0)
                    d_out = int(last.get("output_tokens") or 0)
                else:
                    d_in, d_cached, d_cw, d_out = cur_in, cur_cached, cur_cw, cur_out

            prev_tot = cur_tuple
            if d_in == 0 and d_out == 0:
                continue

            ts = parse_ts(d.get("timestamp"))
            if ts is None:
                continue

            in_new = max(0, d_in - d_cached - d_cw)
            model = info.get("model") or session_model
            day = ts_to_local_day(ts, local_tz)
            k = f"{day}\t{model}"
            slot = agg.get(k)
            if slot is None:
                agg[k] = [1, in_new, d_cw, d_cached, d_out]
            else:
                slot[0] += 1
                slot[1] += in_new
                slot[2] += d_cw
                slot[3] += d_cached
                slot[4] += d_out
    except Exception:
        pass
    return agg


def parse_antigravity_file(fp: str, local_tz) -> dict[str, list[int]]:
    agg: dict[str, list[int]] = {}
    try:
        with open(fp, "rb") as fh:
            for raw in fh:
                if b"tokens" not in raw:
                    continue
                try:
                    d = json.loads(raw)
                except Exception:
                    continue
                in_new = int(d.get("input_tokens") or 0)
                cr = int(d.get("cache_read_tokens") or 0)
                cw = int(d.get("cache_creation_tokens") or d.get("cache_write_tokens") or 0)
                out = int(d.get("output_tokens") or 0)
                if in_new == 0 and cr == 0 and cw == 0 and out == 0:
                    continue
                ts = parse_ts(d.get("created_at"))
                if ts is None:
                    continue
                model = d.get("model") or "unknown"
                day = ts_to_local_day(ts, local_tz)
                k = f"{day}\t{model}"
                slot = agg.get(k)
                if slot is None:
                    agg[k] = [1, in_new, cw, cr, out]
                else:
                    slot[0] += 1
                    slot[1] += in_new
                    slot[2] += cw
                    slot[3] += cr
                    slot[4] += out
    except Exception:
        pass
    return agg


def parse_workbuddy_file(fp: str, local_tz) -> dict[str, list[int]]:
    agg: dict[str, list[int]] = {}
    seen: set[tuple[str, Any]] = set()
    try:
        with open(fp, "rb") as fh:
            for raw in fh:
                if b'"usage"' not in raw:
                    continue
                try:
                    d = json.loads(raw)
                except Exception:
                    continue
                msg = d.get("message")
                u = msg.get("usage") if isinstance(msg, dict) else None
                if not isinstance(u, dict):
                    continue
                ts = parse_ts(d.get("timestamp"))
                if ts is None:
                    continue
                sid = d.get("sessionId") or os.path.basename(fp)
                pd = d.get("providerData") or {}
                dedup_id = pd.get("messageId") or d.get("id") or f"{fp}:{ts}"
                dedup_key = (sid, dedup_id)
                if dedup_key in seen:
                    continue
                seen.add(dedup_key)

                req_model_id = str(pd.get("requestModelId") or "")
                model = pd.get("model") or req_model_id or "unknown"
                tot_in = int(u.get("input_tokens") or 0)
                cr = int(
                    u.get("cache_read_input_tokens")
                    or u.get("cached_input_tokens")
                    or (u.get("input_tokens_details") or {}).get("cached_tokens")
                    or 0
                )
                cw = int(u.get("cache_creation_input_tokens") or 0)
                out = int(u.get("output_tokens") or 0)
                in_new = max(0, tot_in - cr)
                if in_new == 0 and cw == 0 and cr == 0 and out == 0:
                    continue
                day = ts_to_local_day(ts, local_tz)
                k = f"{day}\t{model}"
                slot = agg.get(k)
                if slot is None:
                    agg[k] = [1, in_new, cw, cr, out]
                else:
                    slot[0] += 1
                    slot[1] += in_new
                    slot[2] += cw
                    slot[3] += cr
                    slot[4] += out
    except Exception:
        pass
    return agg


# ============================================================
# Directory Discovery
# ============================================================
def discover_claude_files(min_mtime: float = 0.0) -> tuple[list[tuple[str, int, int]], set[str]]:
    base = HOME / ".claude" / "projects"
    files: list[tuple[str, int, int]] = []
    all_session_ids: set[str] = set()
    if not base.is_dir():
        return files, all_session_ids

    def scan_dir(p: str) -> None:
        try:
            with os.scandir(p) as it:
                for entry in it:
                    if entry.is_file(follow_symlinks=False) and entry.name.endswith(".jsonl"):
                        all_session_ids.add(entry.name[:-6])
                        try:
                            st = entry.stat(follow_symlinks=False)
                            if st.st_mtime >= min_mtime:
                                files.append((entry.path, st.st_size, st.st_mtime_ns))
                        except OSError:
                            pass
                    elif entry.is_dir(follow_symlinks=False):
                        sub = os.path.join(entry.path, "subagents")
                        if os.path.isdir(sub):
                            try:
                                with os.scandir(sub) as sit:
                                    for se in sit:
                                        if se.is_file(follow_symlinks=False) and se.name.endswith(".jsonl"):
                                            all_session_ids.add(se.name[:-6])
                                            try:
                                                st = se.stat(follow_symlinks=False)
                                                if st.st_mtime >= min_mtime:
                                                    files.append((se.path, st.st_size, st.st_mtime_ns))
                                            except OSError:
                                                pass
                            except OSError:
                                pass
        except OSError:
            pass

    try:
        with os.scandir(base) as pit:
            for proj in pit:
                if proj.is_dir(follow_symlinks=False):
                    scan_dir(proj.path)
    except OSError:
        pass
    return files, all_session_ids


def discover_codex_files(min_mtime: float = 0.0) -> list[tuple[str, int, int]]:
    codex_dir = HOME / ".codex"
    cand: list[tuple[str, int, int]] = []

    sessions_root = codex_dir / "sessions"
    if sessions_root.is_dir():
        try:
            for y_ent in os.scandir(sessions_root):
                if not (y_ent.is_dir() and y_ent.name.isdigit() and len(y_ent.name) == 4):
                    continue
                for m_ent in os.scandir(y_ent.path):
                    if not (m_ent.is_dir() and m_ent.name.isdigit() and len(m_ent.name) == 2):
                        continue
                    for d_ent in os.scandir(m_ent.path):
                        if not d_ent.is_dir():
                            continue
                        try:
                            for f_ent in os.scandir(d_ent.path):
                                name = f_ent.name
                                if not (name.startswith("rollout-") and (name.endswith(".jsonl") or name.endswith(".jsonl.zst"))):
                                    continue
                                st = f_ent.stat(follow_symlinks=False)
                                if st.st_mtime >= min_mtime:
                                    cand.append((f_ent.path, st.st_size, st.st_mtime_ns))
                        except OSError:
                            pass
        except OSError:
            pass

    arch_root = codex_dir / "archived_sessions"
    if arch_root.is_dir():
        try:
            for f_ent in os.scandir(arch_root):
                name = f_ent.name
                if not (name.startswith("rollout-") and (name.endswith(".jsonl") or name.endswith(".jsonl.zst"))):
                    continue
                try:
                    st = f_ent.stat(follow_symlinks=False)
                    if st.st_mtime >= min_mtime:
                        cand.append((f_ent.path, st.st_size, st.st_mtime_ns))
                except OSError:
                    pass
        except OSError:
            pass

    # Prefer uncompressed .jsonl over .jsonl.zst for same rollout basename
    cand.sort(key=lambda x: (x[0].endswith(".zst"), x[0]))
    seen_base: set[str] = set()
    files: list[tuple[str, int, int]] = []
    for path, sz, mtime_ns in cand:
        base = os.path.basename(path).replace(".jsonl.zst", "").replace(".jsonl", "")
        if base in seen_base:
            continue
        seen_base.add(base)
        files.append((path, sz, mtime_ns))
    return files


def discover_antigravity_files(min_mtime: float = 0.0) -> list[tuple[str, int, int]]:
    brain = HOME / ".gemini" / "antigravity" / "brain"
    files: list[tuple[str, int, int]] = []
    if not brain.is_dir():
        return files
    try:
        for ent in os.scandir(brain):
            if not ent.is_dir(follow_symlinks=False):
                continue
            tp = os.path.join(ent.path, ".system_generated", "logs", "transcript.jsonl")
            try:
                st = os.stat(tp)
                if st.st_mtime >= min_mtime:
                    files.append((tp, st.st_size, st.st_mtime_ns))
            except OSError:
                pass
    except OSError:
        pass
    return files


def discover_workbuddy_files(min_mtime: float = 0.0) -> list[tuple[str, int, int]]:
    base = HOME / ".workbuddy" / "projects"
    files: list[tuple[str, int, int]] = []
    if not base.is_dir():
        return files
    try:
        for proj in os.scandir(base):
            if not proj.is_dir(follow_symlinks=False):
                continue
            try:
                for ent in os.scandir(proj.path):
                    if ent.is_file(follow_symlinks=False) and ent.name.endswith(".jsonl"):
                        st = ent.stat(follow_symlinks=False)
                        if st.st_mtime >= min_mtime:
                            files.append((ent.path, st.st_size, st.st_mtime_ns))
                    elif ent.is_dir(follow_symlinks=False):
                        sub = os.path.join(ent.path, "subagents")
                        if os.path.isdir(sub):
                            for se in os.scandir(sub):
                                if se.is_file(follow_symlinks=False) and se.name.endswith(".jsonl"):
                                    st = se.stat(follow_symlinks=False)
                                    if st.st_mtime >= min_mtime:
                                        files.append((se.path, st.st_size, st.st_mtime_ns))
            except OSError:
                pass
    except OSError:
        pass
    return files


# ============================================================
# Deleted-session recovery from state_5.sqlite & cc-switch.db
# ============================================================
def recover_deleted_sessions(
    cutoff_ts: float,
    local_tz,
    claude_disk_sids: set[str],
) -> list[tuple[str, str, str, int, int, int, int, int]]:
    extras: list[tuple[str, str, str, int, int, int, int, int]] = []
    codex_dir = HOME / ".codex"
    arch_dir = codex_dir / "archived_sessions"

    missing_codex: dict[str, tuple[int, int, str]] = {}
    if CODEX_STATE_DB_PATH.exists():
        try:
            conn = sqlite3.connect(f"file:{CODEX_STATE_DB_PATH}?mode=ro", uri=True, timeout=1.0)
            for tid, rp, cat, tok, model in conn.execute(
                "SELECT id, rollout_path, created_at, tokens_used, model FROM threads "
                "WHERE updated_at >= ? AND tokens_used > 0",
                (int(cutoff_ts),),
            ):
                base = os.path.basename(rp) if rp else ""
                exists = any(
                    os.path.exists(g)
                    for g in (
                        rp,
                        f"{rp}.zst" if rp else "",
                        str(arch_dir / base) if base else "",
                        str(arch_dir / f"{base}.zst") if base else "",
                    )
                    if g
                )
                if not exists:
                    missing_codex[tid] = (int(cat or 0), int(tok or 0), model or "unknown")
            conn.close()
        except Exception:
            pass

    recovered_codex_tids: set[str] = set()
    if CCSWITCH_DB_PATH.exists():
        try:
            conn = sqlite3.connect(f"file:{CCSWITCH_DB_PATH}?mode=ro", uri=True, timeout=1.0)
            if missing_codex:
                tids = list(missing_codex.keys())
                for i in range(0, len(tids), 400):
                    chunk = tids[i : i + 400]
                    ph = ",".join("?" * len(chunk))
                    for sid, model, created_at, inp, out, cr, cw in conn.execute(
                        f"SELECT session_id, model, created_at, input_tokens, output_tokens, "
                        f"cache_read_tokens, cache_creation_tokens FROM proxy_request_logs "
                        f"WHERE app_type = 'codex' AND created_at >= ? AND session_id IN ({ph})",
                        [int(cutoff_ts)] + chunk,
                    ):
                        recovered_codex_tids.add(sid)
                        day = ts_to_local_day(created_at, local_tz)
                        tot_in = int(inp or 0)
                        cr_i = int(cr or 0)
                        cw_i = int(cw or 0)
                        out_i = int(out or 0)
                        in_new = max(0, tot_in - cr_i - cw_i)
                        extras.append(("codex", day, model or "unknown", 1, in_new, cw_i, cr_i, out_i))

            for sid, model, created_at, inp, out, cr, cw in conn.execute(
                "SELECT session_id, model, created_at, input_tokens, output_tokens, "
                "cache_read_tokens, cache_creation_tokens FROM proxy_request_logs "
                "WHERE app_type = 'claude' AND created_at >= ?",
                (int(cutoff_ts),),
            ):
                if sid and sid in claude_disk_sids:
                    continue
                day = ts_to_local_day(created_at, local_tz)
                extras.append(
                    (
                        "claude_code",
                        day,
                        model or "unknown",
                        1,
                        int(inp or 0),
                        int(cw or 0),
                        int(cr or 0),
                        int(out or 0),
                    )
                )
            conn.close()
        except Exception:
            pass

    for tid, (cat, tok, model) in missing_codex.items():
        if tid in recovered_codex_tids:
            continue
        if cat >= cutoff_ts and tok > 0:
            day = ts_to_local_day(cat, local_tz)
            extras.append(("codex", day, model, 1, tok, 0, 0, 0))

    return extras


# ============================================================
# SQLite Incremental Cache Store
# ============================================================
class CacheStore:
    def __init__(self, path: Path = SQLITE_CACHE_PATH) -> None:
        self.path = path
        self._init_db()

    def _connect(self) -> sqlite3.Connection:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(str(self.path), timeout=5.0)
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA synchronous=NORMAL")
        return conn

    def _init_db(self) -> None:
        with self._connect() as conn:
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS file_cache (
                    path TEXT PRIMARY KEY,
                    kind TEXT NOT NULL,
                    size INTEGER NOT NULL,
                    mtime_ns INTEGER NOT NULL,
                    tz_offset INTEGER NOT NULL,
                    payload TEXT NOT NULL
                )
                """
            )
            conn.execute("CREATE INDEX IF NOT EXISTS idx_file_cache_kind ON file_cache(kind)")
            conn.commit()
        self._seed_from_legacy_json()

    def _seed_from_legacy_json(self) -> None:
        """Import already-parsed recent file entries from menubar-cache-v1.json on first run."""
        try:
            if not LEGACY_JSON_CACHE_PATH.exists():
                return
            with self._connect() as conn:
                cnt = conn.execute("SELECT COUNT(*) FROM file_cache").fetchone()[0]
                if cnt > 0:
                    return
                raw = json.loads(LEGACY_JSON_CACHE_PATH.read_text(encoding="utf-8"))
                tz_off = int(raw.get("tz_offset_sec") or 0)
                files = raw.get("files") or {}
                rows = []
                for fp, ent in files.items():
                    if not isinstance(ent, dict):
                        continue
                    kind = ent.get("kind")
                    if kind not in ("claude", "codex", "antigravity", "workbuddy"):
                        continue
                    sz = int(ent.get("size") or 0)
                    mt = int(ent.get("mtime_ns") or 0)
                    data = ent.get("data")
                    if data is None:
                        continue
                    rows.append((fp, kind, sz, mt, tz_off, json.dumps(data, separators=(",", ":"))))
                if rows:
                    conn.executemany(
                        "INSERT OR IGNORE INTO file_cache(path, kind, size, mtime_ns, tz_offset, payload) "
                        "VALUES (?, ?, ?, ?, ?, ?)",
                        rows,
                    )
                    conn.commit()
        except Exception:
            pass

    def load_all(self, tz_offset: int) -> dict[str, tuple[str, int, int, Any]]:
        out: dict[str, tuple[str, int, int, Any]] = {}
        try:
            with self._connect() as conn:
                for path, kind, size, mtime_ns, payload in conn.execute(
                    "SELECT path, kind, size, mtime_ns, payload FROM file_cache WHERE tz_offset = ?",
                    (tz_offset,),
                ):
                    try:
                        out[path] = (kind, int(size), int(mtime_ns), json.loads(payload))
                    except Exception:
                        continue
        except Exception:
            pass
        return out

    def upsert_batch(self, rows: list[tuple[str, str, int, int, int, Any]]) -> None:
        if not rows:
            return
        with self._connect() as conn:
            conn.executemany(
                """
                INSERT INTO file_cache(path, kind, size, mtime_ns, tz_offset, payload)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET
                    kind = excluded.kind,
                    size = excluded.size,
                    mtime_ns = excluded.mtime_ns,
                    tz_offset = excluded.tz_offset,
                    payload = excluded.payload
                """,
                [
                    (p, k, sz, mt, tz, json.dumps(data, separators=(",", ":")))
                    for (p, k, sz, mt, tz, data) in rows
                ],
            )
            conn.commit()

    def clear(self) -> None:
        with self._connect() as conn:
            conn.execute("DELETE FROM file_cache")
            conn.commit()


SNAPSHOT_SCHEMA = "codeburn-device-snapshot-v1"
VALID_SNAPSHOT_TOOLS = ("antigravity", "claude_code", "codex", "workbuddy")
_DEVICE_IDENTITY_CACHE: tuple[str, str] | None = None


def get_device_identity() -> tuple[str, str]:
    """Return a stable, privacy-preserving (device_id, device_name) pair for this machine."""
    global _DEVICE_IDENTITY_CACHE
    if _DEVICE_IDENTITY_CACHE is not None:
        return _DEVICE_IDENTITY_CACHE

    raw_uid = ""
    if sys.platform == "darwin":
        try:
            out = subprocess.check_output(
                ["/usr/sbin/ioreg", "-rd1", "-c", "IOPlatformExpertDevice"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2.0,
            )
            m = re.search(r'"IOPlatformUUID"\s*=\s*"([^"]+)"', out)
            if m:
                raw_uid = m.group(1).strip()
        except Exception:
            pass

    hostname = (socket.gethostname() or "mac").strip()
    if hostname.endswith(".local"):
        hostname = hostname[:-6]

    friendly_name = hostname
    if sys.platform == "darwin":
        try:
            cn = subprocess.check_output(
                ["/usr/sbin/scutil", "--get", "ComputerName"],
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2.0,
            ).strip()
            if cn:
                friendly_name = cn
        except Exception:
            pass

    if not raw_uid:
        raw_uid = f"{uuid.getnode()}:{hostname}"
    device_id = hashlib.sha256(f"local-codeburn:{raw_uid}".encode("utf-8")).hexdigest()[:16]
    _DEVICE_IDENTITY_CACHE = (device_id, friendly_name or "mac")
    return _DEVICE_IDENTITY_CACHE


def _safe_snapshot_stem(name: str, device_id: str) -> str:
    cleaned = re.sub(r"[^\w\-.]+", "-", (name or "").strip(), flags=re.UNICODE).strip("-.")
    if not cleaned:
        cleaned = f"device-{device_id[:8]}"
    return cleaned[:64]


def _parse_snapshot_file(fp: Path) -> dict[str, Any] | None:
    try:
        raw = json.loads(fp.read_text(encoding="utf-8"))
    except Exception:
        return None
    if not isinstance(raw, dict) or raw.get("schema") != SNAPSHOT_SCHEMA:
        return None
    rows = raw.get("rows")
    if not isinstance(rows, list):
        return None

    clean_rows: list[tuple[str, str, str, int, int, int, int, int]] = []
    days_seen: set[str] = set()
    total_tokens = 0
    total_calls = 0

    for item in rows:
        if not isinstance(item, (list, tuple)) or len(item) < 8:
            continue
        day = str(item[0] or "").strip()
        tool = str(item[1] or "").strip()
        model = str(item[2] or "").strip() or "unknown"
        if len(day) != 10 or tool not in VALID_SNAPSHOT_TOOLS:
            continue
        try:
            calls = max(0, int(item[3] or 0))
            in_new = max(0, int(item[4] or 0))
            cw = max(0, int(item[5] or 0))
            cr = max(0, int(item[6] or 0))
            out = max(0, int(item[7] or 0))
        except Exception:
            continue
        tot = in_new + cw + cr + out
        if tot <= 0 and calls <= 0:
            continue
        clean_rows.append((day, tool, model, calls, in_new, cw, cr, out))
        days_seen.add(day)
        total_tokens += tot
        total_calls += calls

    device_id = str(raw.get("device_id") or "").strip() or f"file:{fp.stem}"
    device_name = str(raw.get("device_name") or "").strip() or fp.stem
    exported_at = str(raw.get("exported_at") or "").strip()
    try:
        mtime = fp.stat().st_mtime
    except Exception:
        mtime = 0.0
    sorted_days = sorted(days_seen)
    return {
        "file": fp.name,
        "path": str(fp),
        "device_id": device_id,
        "device_name": device_name,
        "exported_at": exported_at,
        "mtime": mtime,
        "date_range": [sorted_days[0], sorted_days[-1]] if sorted_days else [],
        "days": len(days_seen),
        "calls": total_calls,
        "total_tokens": total_tokens,
        "rows": clean_rows,
    }


def load_imported_snapshots(
    imports_dir: Path | None = None,
    local_device_id: str | None = None,
) -> tuple[list[tuple[str, str, str, int, int, int, int, int]], list[dict[str, Any]]]:
    """Load external device snapshots from imports/*.json with self-skip and per-device dedupe."""
    target_dir = imports_dir if imports_dir is not None else IMPORTS_DIR
    if not target_dir.exists() or not target_dir.is_dir():
        return [], []

    if local_device_id is None:
        local_device_id = get_device_identity()[0]

    by_device: dict[str, dict[str, Any]] = {}
    for fp in sorted(target_dir.glob("*.json")):
        if not fp.is_file():
            continue
        parsed = _parse_snapshot_file(fp)
        if not parsed:
            continue
        dev_id = parsed["device_id"]
        if local_device_id and dev_id == local_device_id:
            continue
        prev = by_device.get(dev_id)
        if prev is None or (parsed["exported_at"], parsed["mtime"]) > (prev["exported_at"], prev["mtime"]):
            by_device[dev_id] = parsed

    merged_rows: list[tuple[str, str, str, int, int, int, int, int]] = []
    meta_list: list[dict[str, Any]] = []
    for dev_id in sorted(by_device.keys()):
        ent = by_device[dev_id]
        merged_rows.extend(ent["rows"])
        meta_list.append(
            {
                "device_id": ent["device_id"],
                "device_name": ent["device_name"],
                "file": ent["file"],
                "exported_at": ent["exported_at"],
                "date_range": ent["date_range"],
                "days": ent["days"],
                "rows": len(ent["rows"]),
                "calls": ent["calls"],
                "total_tokens": ent["total_tokens"],
            }
        )
    return merged_rows, meta_list


def import_device_snapshot_file(
    src_path: Path,
    imports_dir: Path | None = None,
    force_self: bool = False,
) -> dict[str, Any]:
    """Validate and install a device snapshot JSON into imports/, replacing any older copy of that device."""
    src = Path(src_path).expanduser().resolve()
    if not src.is_file():
        raise FileNotFoundError(f"Snapshot file not found: {src}")

    parsed = _parse_snapshot_file(src)
    if not parsed:
        raise ValueError(f"Invalid snapshot file (expected schema {SNAPSHOT_SCHEMA}): {src}")

    local_id, _ = get_device_identity()
    if not force_self and parsed["device_id"] == local_id:
        raise ValueError(
            f"Refusing to import snapshot exported from this same Mac "
            f"(device_id={local_id}, name={parsed['device_name']}) to avoid double counting."
        )

    target_dir = imports_dir if imports_dir is not None else IMPORTS_DIR
    target_dir.mkdir(parents=True, exist_ok=True)

    # Remove older snapshot files from the same device_id to avoid stale duplicates
    replaced: list[str] = []
    for existing in sorted(target_dir.glob("*.json")):
        if not existing.is_file():
            continue
        prev = _parse_snapshot_file(existing)
        if prev and prev["device_id"] == parsed["device_id"]:
            try:
                existing.unlink()
                replaced.append(existing.name)
            except OSError:
                pass

    stem = _safe_snapshot_stem(parsed["device_name"], parsed["device_id"])
    dest = target_dir / f"{stem}.json"
    # If another different device already owns that exact filename, disambiguate with device_id suffix
    if dest.exists():
        other = _parse_snapshot_file(dest)
        if other and other["device_id"] != parsed["device_id"]:
            dest = target_dir / f"{stem}-{parsed['device_id'][:6]}.json"

    tmp = dest.with_suffix(".json.tmp")
    tmp.write_bytes(src.read_bytes())
    os.replace(tmp, dest)

    return {
        "device_id": parsed["device_id"],
        "device_name": parsed["device_name"],
        "dest": str(dest),
        "file": dest.name,
        "replaced": replaced,
        "exported_at": parsed["exported_at"],
        "date_range": parsed["date_range"],
        "days": parsed["days"],
        "rows": len(parsed["rows"]),
        "calls": parsed["calls"],
        "total_tokens": parsed["total_tokens"],
    }


def list_imported_snapshots(imports_dir: Path | None = None) -> list[dict[str, Any]]:
    target_dir = imports_dir if imports_dir is not None else IMPORTS_DIR
    if not target_dir.exists() or not target_dir.is_dir():
        return []
    local_id, _ = get_device_identity()
    out: list[dict[str, Any]] = []
    for fp in sorted(target_dir.glob("*.json")):
        if not fp.is_file():
            continue
        parsed = _parse_snapshot_file(fp)
        if not parsed:
            continue
        out.append(
            {
                "device_id": parsed["device_id"],
                "device_name": parsed["device_name"],
                "file": parsed["file"],
                "exported_at": parsed["exported_at"],
                "date_range": parsed["date_range"],
                "days": parsed["days"],
                "rows": len(parsed["rows"]),
                "calls": parsed["calls"],
                "total_tokens": parsed["total_tokens"],
                "skipped_self": parsed["device_id"] == local_id,
            }
        )
    return out


def remove_imported_snapshot(target: str, imports_dir: Path | None = None) -> list[str]:
    target_dir = imports_dir if imports_dir is not None else IMPORTS_DIR
    if not target_dir.exists() or not target_dir.is_dir():
        return []
    needle = (target or "").strip().lower()
    if not needle:
        return []
    removed: list[str] = []
    for fp in sorted(target_dir.glob("*.json")):
        if not fp.is_file():
            continue
        parsed = _parse_snapshot_file(fp)
        candidates = {fp.name.lower(), fp.stem.lower()}
        if parsed:
            candidates.add(parsed["device_name"].lower())
            candidates.add(parsed["device_id"].lower())
        if needle in candidates:
            try:
                fp.unlink()
                removed.append(fp.name)
            except OSError:
                pass
    return removed


# ============================================================
# Multi-Dimensional Usage Engine
# ============================================================
class UsageEngine:
    def __init__(self, imports_dir: Path | None = None) -> None:
        self.store = CacheStore()
        self.imports_dir = imports_dir
        self.lock = threading.RLock()
        self._mem_cache: dict[str, tuple[str, int, int, Any]] = {}
        self._loaded_tz: int | None = None
        # Local-only raw cube (excludes imported external devices to prevent export loops)
        self.local_cube: dict[tuple[str, str, str], list[int]] = {}
        # Merged global raw cube: (day, tool, model) -> [calls, in_new, cw, cr, out]
        self.cube: dict[tuple[str, str, str], list[int]] = {}
        self.imported_devices: list[dict[str, Any]] = []
        self.last_refresh_ts: float = 0.0
        self.last_elapsed_sec: float = 0.0
        self.meta: dict[str, Any] = {
            "cache_hits": 0,
            "cache_misses": 0,
            "cached_files": 0,
            "recovered_rows": 0,
            "imported_devices": 0,
            "imported_device_names": [],
            "backfill_state": "idle",
            "backfill_done": 0,
            "backfill_total": 0,
        }
        self._pending_backfill: list[tuple[str, str, int, int]] = []
        self._claude_disk_sids: set[str] = set()
        self._recent_days_window = 35

    def _ensure_mem_cache(self, tz_offset: int) -> None:
        if self._loaded_tz != tz_offset:
            self._mem_cache = self.store.load_all(tz_offset)
            self._loaded_tz = tz_offset

    def _parse_one(self, kind: str, fp: str, local_tz) -> Any:
        if kind == "claude":
            return parse_claude_file(fp, local_tz)
        if kind == "codex":
            return parse_codex_file(fp, local_tz)
        if kind == "antigravity":
            return parse_antigravity_file(fp, local_tz)
        if kind == "workbuddy":
            return parse_workbuddy_file(fp, local_tz)
        return {}

    def refresh(self, cfg: dict[str, Any] | None = None, rebuild: bool = False, recent_days: int = 35) -> None:
        """Fast refresh of recent files (default 35d) + rebuild in-memory cube from all cached files."""
        t0 = time.perf_counter()
        if cfg is None:
            cfg = load_config()

        local_tz = get_local_tz()
        now_local = datetime.now(local_tz)
        tz_offset = int(now_local.utcoffset().total_seconds())
        today_date = now_local.date()

        if rebuild:
            self.store.clear()
            with self.lock:
                self._mem_cache = {}
                self._loaded_tz = tz_offset
                self._pending_backfill = []
        else:
            with self.lock:
                self._ensure_mem_cache(tz_offset)

        recent_cutoff = time.time() - recent_days * 86400
        backfill_days = int(cfg.get("backfill_days", 180))
        backfill_cutoff = time.time() - backfill_days * 86400 if cfg.get("backfill_history", True) else recent_cutoff

        # Discover all candidate files within backfill window (stat only, very fast)
        claude_files, claude_sids = discover_claude_files(min_mtime=backfill_cutoff)
        codex_files = discover_codex_files(min_mtime=backfill_cutoff)
        ag_files = discover_antigravity_files(min_mtime=backfill_cutoff)
        wb_files = discover_workbuddy_files(min_mtime=backfill_cutoff)

        all_found: list[tuple[str, str, int, int]] = []
        for fp, sz, mt in claude_files:
            all_found.append(("claude", fp, sz, mt))
        for fp, sz, mt in codex_files:
            all_found.append(("codex", fp, sz, mt))
        for fp, sz, mt in ag_files:
            all_found.append(("antigravity", fp, sz, mt))
        for fp, sz, mt in wb_files:
            all_found.append(("workbuddy", fp, sz, mt))

        # Split into recent (parse now) vs older uncached (queue for background backfill)
        recent_cutoff_ns = int(recent_cutoff * 1e9)
        to_parse_now: list[tuple[str, str, int, int]] = []
        to_backfill: list[tuple[str, str, int, int]] = []
        hits = 0

        with self.lock:
            mem = self._mem_cache
            for item in all_found:
                kind, fp, sz, mt = item
                ent = mem.get(fp)
                if ent and ent[0] == kind and ent[1] == sz and ent[2] == mt:
                    hits += 1
                    continue
                if mt >= recent_cutoff_ns:
                    to_parse_now.append(item)
                else:
                    to_backfill.append(item)

        # Parse recent misses outside lock
        to_parse_now.sort(key=lambda x: x[3], reverse=True)
        upsert_rows: list[tuple[str, str, int, int, int, Any]] = []
        for kind, fp, sz, mt in to_parse_now:
            data = self._parse_one(kind, fp, local_tz)
            upsert_rows.append((fp, kind, sz, mt, tz_offset, data))

        if upsert_rows:
            self.store.upsert_batch(upsert_rows)

        # Recover deleted sessions (within backfill window)
        recover_cutoff = backfill_cutoff if cfg.get("backfill_history", True) else recent_cutoff
        extras = (
            recover_deleted_sessions(recover_cutoff, local_tz, claude_sids)
            if cfg.get("recover_deleted", True)
            else []
        )

        # Queue older uncached files newest-first for background backfill
        to_backfill.sort(key=lambda x: x[3], reverse=True)

        with self.lock:
            for fp, kind, sz, mt, _, data in upsert_rows:
                self._mem_cache[fp] = (kind, sz, mt, data)
            self._claude_disk_sids = claude_sids
            self._pending_backfill = to_backfill
            self._rebuild_cube_locked(extras)
            elapsed = time.perf_counter() - t0
            self.last_refresh_ts = time.time()
            self.last_elapsed_sec = elapsed
            self.meta = {
                "cache_hits": hits,
                "cache_misses": len(upsert_rows),
                "cached_files": len(self._mem_cache),
                "recovered_rows": len(extras),
                "imported_devices": len(self.imported_devices),
                "imported_device_names": [d["device_name"] for d in self.imported_devices],
                "backfill_state": "running" if to_backfill else "done",
                "backfill_done": max(0, len(all_found) - len(to_backfill)),
                "backfill_total": len(all_found),
                "today_str": today_date.strftime("%Y-%m-%d"),
            }

    def backfill_batch(self, batch_size: int = 20, cfg: dict[str, Any] | None = None) -> int:
        """Parse a small batch of older uncached files without blocking foreground queries."""
        with self.lock:
            if not self._pending_backfill:
                self.meta["backfill_state"] = "done"
                return 0
            batch = self._pending_backfill[:batch_size]
            self._pending_backfill = self._pending_backfill[batch_size:]

        local_tz = get_local_tz()
        tz_offset = int(datetime.now(local_tz).utcoffset().total_seconds())

        upsert_rows: list[tuple[str, str, int, int, int, Any]] = []
        for kind, fp, sz, mt in batch:
            data = self._parse_one(kind, fp, local_tz)
            upsert_rows.append((fp, kind, sz, mt, tz_offset, data))

        if upsert_rows:
            self.store.upsert_batch(upsert_rows)

        if cfg is None:
            cfg = load_config()
        backfill_days = int(cfg.get("backfill_days", 180))
        recover_cutoff = time.time() - backfill_days * 86400
        with self.lock:
            sids = set(self._claude_disk_sids)
        extras = (
            recover_deleted_sessions(recover_cutoff, local_tz, sids)
            if cfg.get("recover_deleted", True)
            else []
        )

        with self.lock:
            for fp, kind, sz, mt, _, data in upsert_rows:
                self._mem_cache[fp] = (kind, sz, mt, data)
            self._rebuild_cube_locked(extras)
            rem = len(self._pending_backfill)
            tot = int(self.meta.get("backfill_total") or len(self._mem_cache))
            self.meta["cached_files"] = len(self._mem_cache)
            self.meta["imported_devices"] = len(self.imported_devices)
            self.meta["imported_device_names"] = [d["device_name"] for d in self.imported_devices]
            self.meta["backfill_done"] = max(0, tot - rem)
            self.meta["backfill_state"] = "running" if rem > 0 else "done"
        return len(upsert_rows)

    def _rebuild_cube_locked(self, extras: list[tuple[str, str, str, int, int, int, int, int]]) -> None:
        local_cube: dict[tuple[str, str, str], list[int]] = {}

        def add_to(
            target: dict[tuple[str, str, str], list[int]],
            day: str,
            tool: str,
            model: str,
            calls: int,
            in_new: int,
            cw: int,
            cr: int,
            out: int,
        ) -> None:
            if model == "<synthetic>" and in_new == 0 and cw == 0 and cr == 0 and out == 0:
                return
            k = (day, tool, model)
            slot = target.get(k)
            if slot is None:
                target[k] = [calls, in_new, cw, cr, out]
            else:
                slot[0] += calls
                slot[1] += in_new
                slot[2] += cw
                slot[3] += cr
                slot[4] += out

        # Cross-file deduplication for Claude Code records
        global_claude: dict[str, list[Any]] = {}
        claude_no_key: list[list[Any]] = []

        for fp, (kind, _sz, _mt, data) in self._mem_cache.items():
            if kind == "claude":
                if not isinstance(data, list):
                    continue
                for r in data:
                    if not isinstance(r, list) or len(r) < 7:
                        continue
                    key = r[0]
                    if key:
                        prev = global_claude.get(key)
                        if prev is None or (r[6], r[3] + r[4] + r[5]) >= (prev[6], prev[3] + prev[4] + prev[5]):
                            global_claude[key] = r
                    else:
                        claude_no_key.append(r)
            elif kind in ("codex", "antigravity", "workbuddy"):
                if not isinstance(data, dict):
                    continue
                for k_dm, vals in data.items():
                    if "\t" not in k_dm or not isinstance(vals, list) or len(vals) < 5:
                        continue
                    day, model = k_dm.split("\t", 1)
                    add_to(local_cube, day, kind, model, vals[0], vals[1], vals[2], vals[3], vals[4])

        for r in list(global_claude.values()) + claude_no_key:
            _, day, model, in_new, cw, cr, out = r
            add_to(local_cube, day, "claude_code", model, 1, in_new, cw, cr, out)

        for tool, day, model, calls, in_new, cw, cr, out in extras:
            add_to(local_cube, day, tool, model, calls, in_new, cw, cr, out)

        # Merge external device snapshots from imports/*.json into unified cube
        merged_cube: dict[tuple[str, str, str], list[int]] = {k: list(v) for k, v in local_cube.items()}
        imp_rows, imp_meta = load_imported_snapshots(imports_dir=self.imports_dir)
        for day, tool, model, calls, in_new, cw, cr, out in imp_rows:
            add_to(merged_cube, day, tool, model, calls, in_new, cw, cr, out)

        self.local_cube = local_cube
        self.imported_devices = imp_meta
        self.cube = merged_cube

    def export_device_snapshot(
        self,
        cfg: dict[str, Any] | None = None,
        device_name: str | None = None,
        rebuild: bool = False,
    ) -> dict[str, Any]:
        """Scan all local history synchronously and return a local-only device snapshot (no imports)."""
        base_cfg = dict(cfg if cfg is not None else load_config())
        base_cfg["backfill_history"] = True
        base_cfg["backfill_days"] = max(3650, int(base_cfg.get("backfill_days") or 365))
        self.refresh(cfg=base_cfg, rebuild=rebuild, recent_days=3650)
        while True:
            n = self.backfill_batch(batch_size=200, cfg=base_cfg)
            if n <= 0:
                break

        dev_id, auto_name = get_device_identity()
        chosen_name = (device_name or "").strip() or auto_name
        local_tz = get_local_tz()
        now_local = datetime.now(local_tz)
        tz_offset = int(now_local.utcoffset().total_seconds())

        rows: list[list[Any]] = []
        days_seen: set[str] = set()
        total_tokens = 0
        total_calls = 0
        by_tool: dict[str, int] = defaultdict(int)

        with self.lock:
            items = sorted(self.local_cube.items(), key=lambda kv: kv[0])
        for (day, tool, model), vals in items:
            calls, in_new, cw, cr, out = vals
            tot = in_new + cw + cr + out
            if tot <= 0 and calls <= 0:
                continue
            rows.append([day, tool, model, calls, in_new, cw, cr, out])
            days_seen.add(day)
            total_tokens += tot
            total_calls += calls
            by_tool[tool] += tot

        sorted_days = sorted(days_seen)
        return {
            "schema": SNAPSHOT_SCHEMA,
            "device_id": dev_id,
            "device_name": chosen_name,
            "exported_at": now_local.isoformat(timespec="seconds"),
            "tz_offset_sec": tz_offset,
            "date_range": [sorted_days[0], sorted_days[-1]] if sorted_days else [],
            "summary": {
                "days": len(days_seen),
                "rows": len(rows),
                "calls": total_calls,
                "total_tokens": total_tokens,
                "by_tool": dict(sorted(by_tool.items(), key=lambda kv: kv[1], reverse=True)),
            },
            "rows": rows,
        }

    # --------------------------------------------------------
    # Query / Snapshot Builders
    # --------------------------------------------------------
    def _range_bounds(self, range_key: str, today_date: date) -> tuple[str | None, str]:
        today_str = today_date.strftime("%Y-%m-%d")
        if range_key == "today":
            return today_str, today_str
        if range_key == "7d":
            return (today_date - timedelta(days=6)).strftime("%Y-%m-%d"), today_str
        if range_key == "month":
            return today_date.replace(day=1).strftime("%Y-%m-%d"), today_str
        if range_key == "30d":
            return (today_date - timedelta(days=29)).strftime("%Y-%m-%d"), today_str
        if range_key == "90d":
            return (today_date - timedelta(days=89)).strftime("%Y-%m-%d"), today_str
        return None, today_str  # "all"

    def _compute_period_summary(
        self,
        cube_copy: dict[tuple[str, str, str], list[int]],
        start_day: str | None,
        end_day: str,
        enabled_tools: dict[str, bool],
        tool_filter: str,
        prices: dict[str, tuple[float, float, float, float]],
    ) -> dict[str, Any]:
        total = make_bucket()
        tools = {t: make_bucket() for t in TOOL_ORDER}
        models: dict[str, dict[str, Any]] = {}
        model_tools: dict[str, dict[str, dict[str, Any]]] = defaultdict(dict)
        model_days: dict[str, dict[str, dict[str, Any]]] = defaultdict(dict)
        tool_models: dict[str, dict[str, dict[str, Any]]] = defaultdict(dict)
        days_map: dict[str, dict[str, Any]] = {}

        for (day, tool, model), vals in cube_copy.items():
            if tool not in enabled_tools or not enabled_tools[tool]:
                continue
            if tool_filter != "all" and tool != tool_filter:
                continue
            if day > end_day:
                continue
            if start_day is not None and day < start_day:
                continue
            calls, in_new, cw, cr, out = vals
            cost, is_priced = calc_cost(model, in_new, cw, cr, out, prices)

            add_bucket(total, calls, in_new, cw, cr, out, cost, is_priced)
            add_bucket(tools[tool], calls, in_new, cw, cr, out, cost, is_priced)

            mb = models.get(model)
            if mb is None:
                mb = make_bucket()
                models[model] = mb
            add_bucket(mb, calls, in_new, cw, cr, out, cost, is_priced)

            mtb = model_tools[model].get(tool)
            if mtb is None:
                mtb = make_bucket()
                model_tools[model][tool] = mtb
            add_bucket(mtb, calls, in_new, cw, cr, out, cost, is_priced)

            tmb = tool_models[tool].get(model)
            if tmb is None:
                tmb = make_bucket()
                tool_models[tool][model] = tmb
            add_bucket(tmb, calls, in_new, cw, cr, out, cost, is_priced)

            mdb = model_days[model].get(day)
            if mdb is None:
                mdb = make_bucket()
                model_days[model][day] = mdb
            add_bucket(mdb, calls, in_new, cw, cr, out, cost, is_priced)

            db = days_map.get(day)
            if db is None:
                db = {"bucket": make_bucket(), "models": {}, "tools": {}}
                days_map[day] = db
            add_bucket(db["bucket"], calls, in_new, cw, cr, out, cost, is_priced)
            dmb = db["models"].get(model)
            if dmb is None:
                dmb = make_bucket()
                db["models"][model] = dmb
            add_bucket(dmb, calls, in_new, cw, cr, out, cost, is_priced)
            dtb = db["tools"].get(tool)
            if dtb is None:
                dtb = make_bucket()
                db["tools"][tool] = dtb
            add_bucket(dtb, calls, in_new, cw, cr, out, cost, is_priced)

        # Build sorted model list
        total_tok = max(1, total["total"])
        total_cost = max(1e-9, total["cost"])
        models_list = []
        for m, b in models.items():
            if b["total"] <= 0:
                continue
            price_tuple = lookup_price(m, prices)
            per_tool = []
            for t, tb in sorted(model_tools[m].items(), key=lambda kv: kv[1]["total"], reverse=True):
                per_tool.append(
                    {
                        "tool": t,
                        "name": TOOL_META[t]["name"],
                        "short": TOOL_META[t]["short"],
                        "color": TOOL_META[t]["color"],
                        **tb,
                        "hit": bucket_cache_hit(tb),
                    }
                )
            daily_series = [
                {
                    "date": d,
                    "total": d_b["total"],
                    "cost": round(d_b["cost"], 6),
                    "calls": d_b["calls"],
                }
                for d, d_b in sorted(model_days[m].items())
            ]
            models_list.append(
                {
                    "model": m,
                    "label": short_model(m),
                    "family": model_family(m),
                    "priced": b["priced_tokens"] > 0,
                    "partial_priced": 0 < b["priced_tokens"] < b["total"],
                    "unit_price": (
                        {
                            "input": round(price_tuple[0] * 1e6, 4),
                            "output": round(price_tuple[1] * 1e6, 4),
                            "cache_write": round(price_tuple[2] * 1e6, 4),
                            "cache_read": round(price_tuple[3] * 1e6, 4),
                        }
                        if price_tuple is not None
                        else None
                    ),
                    **b,
                    "hit": bucket_cache_hit(b),
                    "token_share": b["total"] / total_tok,
                    "cost_share": (b["cost"] / total_cost) if total["cost"] > 0 else 0.0,
                    "tools": per_tool,
                    "daily": daily_series,
                }
            )
        models_list.sort(key=lambda x: (x["total"], x["cost"]), reverse=True)

        # Build sorted tools list
        tools_list = []
        for t in TOOL_ORDER:
            b = tools[t]
            top_m = sorted(
                [
                    {"model": m, "label": short_model(m), "total": mb["total"], "cost": mb["cost"], "calls": mb["calls"]}
                    for m, mb in tool_models[t].items()
                    if mb["total"] > 0
                ],
                key=lambda x: x["total"],
                reverse=True,
            )[:5]
            tools_list.append(
                {
                    "tool": t,
                    "name": TOOL_META[t]["name"],
                    "short": TOOL_META[t]["short"],
                    "color": TOOL_META[t]["color"],
                    "enabled": bool(enabled_tools.get(t, True)),
                    **b,
                    "hit": bucket_cache_hit(b),
                    "token_share": (b["total"] / total_tok) if total["total"] > 0 else 0.0,
                    "cost_share": (b["cost"] / total_cost) if total["cost"] > 0 else 0.0,
                    "top_models": top_m,
                }
            )
        tools_list.sort(key=lambda x: (x["total"], x["cost"]), reverse=True)

        # Build continuous daily list for range
        if start_day is not None:
            s_date = date.fromisoformat(start_day)
            e_date = date.fromisoformat(end_day)
        elif days_map:
            s_date = date.fromisoformat(min(days_map.keys()))
            e_date = date.fromisoformat(end_day)
        else:
            s_date = date.fromisoformat(end_day) - timedelta(days=6)
            e_date = date.fromisoformat(end_day)

        days_list = []
        cur = s_date
        while cur <= e_date:
            ds = cur.strftime("%Y-%m-%d")
            dinfo = days_map.get(ds)
            if dinfo is None:
                days_list.append(
                    {
                        "date": ds,
                        "is_today": ds == end_day,
                        **make_bucket(),
                        "hit": None,
                        "models": [],
                        "tools": [],
                    }
                )
            else:
                db = dinfo["bucket"]
                d_models = sorted(
                    [
                        {
                            "model": m,
                            "label": short_model(m),
                            "family": model_family(m),
                            **mb,
                            "hit": bucket_cache_hit(mb),
                        }
                        for m, mb in dinfo["models"].items()
                        if mb["total"] > 0
                    ],
                    key=lambda x: (x["total"], x["cost"]),
                    reverse=True,
                )
                d_tools = sorted(
                    [
                        {
                            "tool": t,
                            "name": TOOL_META[t]["name"],
                            "short": TOOL_META[t]["short"],
                            "color": TOOL_META[t]["color"],
                            **tb,
                        }
                        for t, tb in dinfo["tools"].items()
                        if tb["total"] > 0
                    ],
                    key=lambda x: x["total"],
                    reverse=True,
                )
                days_list.append(
                    {
                        "date": ds,
                        "is_today": ds == end_day,
                        **db,
                        "hit": bucket_cache_hit(db),
                        "models": d_models,
                        "tools": d_tools,
                    }
                )
            cur += timedelta(days=1)

        return {
            "total": {**total, "hit": bucket_cache_hit(total)},
            "tools": tools_list,
            "models": models_list,
            "days": days_list,
        }

    def get_snapshot(
        self,
        range_key: str = "today",
        tool_filter: str = "all",
        cfg: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        if cfg is None:
            cfg = load_config()
        if range_key not in ("today", "7d", "month", "30d", "90d", "all"):
            range_key = "today"
        if tool_filter not in ("all", *TOOL_ORDER):
            tool_filter = "all"

        local_tz = get_local_tz()
        now_local = datetime.now(local_tz)
        today_date = now_local.date()
        today_str = today_date.strftime("%Y-%m-%d")
        prices = load_pricing(cfg.get("custom_pricing"))
        enabled_tools = cfg.get("enabled_tools") or {t: True for t in TOOL_ORDER}

        with self.lock:
            cube_copy = {k: list(v) for k, v in self.cube.items()}
            meta_copy = dict(self.meta)
            last_ts = self.last_refresh_ts
            last_el = self.last_elapsed_sec

        start_day, end_day = self._range_bounds(range_key, today_date)
        scoped = self._compute_period_summary(cube_copy, start_day, end_day, enabled_tools, tool_filter, prices)

        # Quick global cards for today / 7d / month (always unfiltered by range, respects tool_filter)
        quick = {}
        for qk in ("today", "7d", "month"):
            qs, qe = self._range_bounds(qk, today_date)
            qsum = self._compute_period_summary(cube_copy, qs, qe, enabled_tools, tool_filter, prices)
            quick[qk] = {
                "total": qsum["total"],
                "top_models": qsum["models"][:3],
            }

        # Heatmap (all available days up to 365 days, respects tool_filter)
        hm_start = (today_date - timedelta(days=364)).strftime("%Y-%m-%d")
        hm_days: dict[str, dict[str, Any]] = {}
        for (day, tool, model), vals in cube_copy.items():
            if not enabled_tools.get(tool, True):
                continue
            if tool_filter != "all" and tool != tool_filter:
                continue
            if day < hm_start or day > today_str:
                continue
            calls, in_new, cw, cr, out = vals
            cost, is_priced = calc_cost(model, in_new, cw, cr, out, prices)
            ent = hm_days.get(day)
            if ent is None:
                ent = {"total": 0, "cost": 0.0, "calls": 0, "models": defaultdict(int)}
                hm_days[day] = ent
            tot = in_new + cw + cr + out
            ent["total"] += tot
            ent["cost"] += cost
            ent["calls"] += calls
            ent["models"][short_model(model)] += tot

        heatmap = [
            {
                "date": d,
                "total": v["total"],
                "cost": round(v["cost"], 4),
                "calls": v["calls"],
                "top": sorted(v["models"].items(), key=lambda kv: kv[1], reverse=True)[:3],
            }
            for d, v in sorted(hm_days.items())
        ]

        return {
            "now": now_local.strftime("%Y-%m-%d %H:%M:%S"),
            "today": today_str,
            "month": today_date.strftime("%Y-%m"),
            "range": range_key,
            "tool_filter": tool_filter,
            "total": scoped["total"],
            "tools": scoped["tools"],
            "models": scoped["models"],
            "days": scoped["days"],
            "quick": quick,
            "heatmap": heatmap,
            "meta": {
                **meta_copy,
                "last_refresh_ts": last_ts,
                "elapsed_sec": round(last_el, 3),
            },
            "config": cfg,
        }

    def get_day_detail(
        self,
        day_str: str,
        tool_filter: str = "all",
        cfg: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        if cfg is None:
            cfg = load_config()
        prices = load_pricing(cfg.get("custom_pricing"))
        enabled_tools = cfg.get("enabled_tools") or {t: True for t in TOOL_ORDER}
        with self.lock:
            cube_copy = {k: list(v) for k, v in self.cube.items()}
        scoped = self._compute_period_summary(cube_copy, day_str, day_str, enabled_tools, tool_filter, prices)
        return {
            "date": day_str,
            "tool_filter": tool_filter,
            "total": scoped["total"],
            "tools": scoped["tools"],
            "models": scoped["models"],
        }

    def get_bar_payload(self, cfg: dict[str, Any] | None = None) -> dict[str, Any]:
        if cfg is None:
            cfg = load_config()
        local_tz = get_local_tz()
        now_local = datetime.now(local_tz)
        today_date = now_local.date()
        prices = load_pricing(cfg.get("custom_pricing"))
        enabled_tools = cfg.get("enabled_tools") or {t: True for t in TOOL_ORDER}

        with self.lock:
            cube_copy = {k: list(v) for k, v in self.cube.items()}
            meta_copy = dict(self.meta)

        periods = {}
        for pk in ("today", "7d", "month"):
            ps, pe = self._range_bounds(pk, today_date)
            s = self._compute_period_summary(cube_copy, ps, pe, enabled_tools, "all", prices)
            periods[pk] = {
                "total": s["total"],
                "tools": [
                    {
                        "tool": t["tool"],
                        "name": t["name"],
                        "short": t["short"],
                        "color": t["color"],
                        "total": t["total"],
                        "cost": t["cost"],
                        "calls": t["calls"],
                        "hit": t["hit"],
                    }
                    for t in s["tools"]
                    if t["total"] > 0
                ],
                "models": [
                    {
                        "model": m["model"],
                        "label": m["label"],
                        "family": m["family"],
                        "total": m["total"],
                        "cost": m["cost"],
                        "calls": m["calls"],
                        "hit": m["hit"],
                        "token_share": m["token_share"],
                        "tools": [x["short"] for x in m["tools"]],
                    }
                    for m in s["models"][:10]
                ],
            }

        return {
            "updated_at": now_local.strftime("%H:%M:%S"),
            "today": today_date.strftime("%Y-%m-%d"),
            "month": today_date.strftime("%Y-%m"),
            "periods": periods,
            "meta": {
                "backfill_state": meta_copy.get("backfill_state", "done"),
                "backfill_done": meta_copy.get("backfill_done", 0),
                "backfill_total": meta_copy.get("backfill_total", 0),
            },
            "opts": {
                "enabled": bool(cfg.get("bar_enabled", True)),
                "period": cfg.get("bar_period", "today"),
                "layout": cfg.get("bar_layout", "single"),
                "top_models": int(cfg.get("bar_top_models", 3)),
                "show_tools": bool(cfg.get("bar_show_tools", True)),
                "show_cost": bool(cfg.get("bar_show_cost", True)),
                "show_cache": bool(cfg.get("bar_show_cache", True)),
                "theme": cfg.get("bar_theme", "auto"),
            },
        }

    def get_menubar_payload(self, cfg: dict[str, Any] | None = None) -> dict[str, Any]:
        """Compact all-in-one payload for the native Liquid Glass macOS menu bar app."""
        if cfg is None:
            cfg = load_config()
        snap_today = self.get_snapshot("today", "all", cfg)
        snap_7d = self.get_snapshot("7d", "all", cfg)
        snap_month = self.get_snapshot("month", "all", cfg)
        snap_all = self.get_snapshot("all", "all", cfg)

        def pack_period(s: dict[str, Any], top_n: int) -> dict[str, Any]:
            return {
                "total": s["total"],
                "tools": [
                    {
                        "tool": t["tool"],
                        "name": t["name"],
                        "short": t["short"],
                        "color": t["color"],
                        "total": t["total"],
                        "cost": round(float(t["cost"]), 4),
                        "calls": t["calls"],
                        "hit": t["hit"],
                        "token_share": t["token_share"],
                    }
                    for t in s["tools"]
                    if t["total"] > 0
                ],
                "models": [
                    {
                        "model": m["model"],
                        "label": "其他 / 未标注" if (m["label"] or "").lower() == "unknown" else m["label"],
                        "family": m["family"],
                        "total": m["total"],
                        "cost": round(float(m["cost"]), 4),
                        "calls": m["calls"],
                        "hit": m["hit"],
                        "priced": m["priced"],
                        "token_share": m["token_share"],
                        "tools": [x["short"] for x in m["tools"][:2]],
                    }
                    for m in s["models"][:top_n]
                ],
            }

        hm = snap_today["heatmap"]
        hm_by_date = {h["date"]: h for h in hm}
        today_d = date.fromisoformat(snap_today["today"])
        # Compute current streak
        streak = 0
        for offset in range(366):
            ds = (today_d - timedelta(days=offset)).strftime("%Y-%m-%d")
            item = hm_by_date.get(ds)
            if item and item["total"] > 0:
                streak += 1
            elif offset > 0:
                break

        year_total = sum(int(h["total"]) for h in hm)
        year_cost = round(sum(float(h["cost"]) for h in hm), 2)
        year_calls = sum(int(h["calls"]) for h in hm)
        peak = max(hm, key=lambda h: h["total"]) if hm else None

        wb_month = next((t for t in snap_month["tools"] if t["tool"] == "workbuddy"), None)
        wb_tok = int(wb_month["total"]) if wb_month else 0
        wb_cost = float(wb_month["cost"]) if wb_month else 0.0
        quotas = load_agent_quotas(cfg=cfg, wb_month_tokens=wb_tok, wb_month_cost=wb_cost)

        rt = read_runtime_state()
        return {
            "now": snap_today["now"],
            "today": snap_today["today"],
            "month": snap_today["month"],
            "port": rt.get("port"),
            "quotas": quotas,
            "periods": {
                "today": pack_period(snap_today, 6),
                "7d": pack_period(snap_7d, 8),
                "month": pack_period(snap_month, 8),
                "all": pack_period(snap_all, 8),
            },
            "heatmap": hm,
            "year_summary": {
                "total": year_total,
                "cost": year_cost,
                "calls": year_calls,
                "active_days": len([h for h in hm if h["total"] > 0]),
                "streak": streak,
                "peak_date": peak["date"] if peak else None,
                "peak_total": peak["total"] if peak else 0,
            },
            "meta": snap_today["meta"],
        }

    def export_csv(self, range_key: str, tool_filter: str, cfg: dict[str, Any] | None = None) -> str:
        snap = self.get_snapshot(range_key=range_key, tool_filter=tool_filter, cfg=cfg)
        buf = io.StringIO()
        w = csv.writer(buf)
        w.writerow(
            [
                "model",
                "label",
                "family",
                "tools",
                "calls",
                "uncached_input",
                "cache_write",
                "cache_read",
                "output",
                "total_tokens",
                "cache_hit_pct",
                "estimated_usd",
                "priced",
            ]
        )
        for m in snap["models"]:
            w.writerow(
                [
                    m["model"],
                    m["label"],
                    m["family"],
                    ",".join(t["name"] for t in m["tools"]),
                    m["calls"],
                    m["uncached_input"],
                    m["cache_write"],
                    m["cache_read"],
                    m["output"],
                    m["total"],
                    f"{m['hit'] * 100:.1f}" if m["hit"] is not None else "",
                    f"{m['cost']:.4f}",
                    "yes" if m["priced"] else "no",
                ]
            )
        return buf.getvalue()


# ============================================================
# Per-Agent Official Subscription Quotas & Budgets
# ============================================================
def _fmt_duration_short(seconds: float) -> str:
    s = max(0, int(seconds))
    days, rem = divmod(s, 86400)
    hours, rem = divmod(rem, 3600)
    mins = rem // 60
    if days > 0:
        return f"{days}d{hours}h"
    if hours > 0:
        return f"{hours}h{mins}m"
    return f"{mins}m"


def _fmt_window_minutes(minutes: Any) -> str:
    if not minutes:
        return ""
    m = int(minutes)
    if m % 1440 == 0:
        return f"{m // 1440}d"
    if m % 60 == 0:
        return f"{m // 60}h"
    return f"{m}m"


def _fmt_sample_freshness(sample_ms: int, now_local: datetime) -> str:
    if not sample_ms:
        return ""
    local_tz = now_local.tzinfo
    dt = datetime.fromtimestamp(sample_ms / 1000.0, tz=local_tz)
    age_s = max(0.0, now_local.timestamp() - sample_ms / 1000.0)
    if age_s < 3600:
        return f"{int(age_s // 60)}m前"
    if dt.date() == now_local.date():
        return dt.strftime("%H:%M")
    return dt.strftime("%m-%d %H:%M")


def _read_codex_latest_rate_limits(now_local: datetime) -> dict[str, Any] | None:
    sessions_root = HOME / ".codex" / "sessions"
    if not sessions_root.is_dir():
        return None

    cutoff_ts = now_local.timestamp() - 90 * 86400
    candidates: list[tuple[int, int, str]] = []
    try:
        for y_ent in os.scandir(sessions_root):
            if not (y_ent.is_dir() and y_ent.name.isdigit() and len(y_ent.name) == 4):
                continue
            for m_ent in os.scandir(y_ent.path):
                if not (m_ent.is_dir() and m_ent.name.isdigit() and len(m_ent.name) == 2):
                    continue
                for d_ent in os.scandir(m_ent.path):
                    if not d_ent.is_dir():
                        continue
                    try:
                        for f_ent in os.scandir(d_ent.path):
                            name = f_ent.name
                            if not (
                                name.startswith("rollout-")
                                and (name.endswith(".jsonl") or name.endswith(".jsonl.zst"))
                            ):
                                continue
                            st = f_ent.stat(follow_symlinks=False)
                            if st.st_mtime >= cutoff_ts:
                                candidates.append((st.st_mtime_ns, st.st_size, f_ent.path))
                    except OSError:
                        pass
    except OSError:
        return None

    if not candidates:
        return None

    candidates.sort(key=lambda x: x[0], reverse=True)
    sig = [[p, m, s] for m, s, p in candidates[:8]]

    if CODEX_QUOTA_CACHE_PATH.exists():
        try:
            cached = json.loads(CODEX_QUOTA_CACHE_PATH.read_text(encoding="utf-8"))
            if isinstance(cached, dict) and cached.get("sig") == sig:
                return cached.get("data")
        except Exception:
            pass

    def extract_rl(fp: str) -> tuple[float, dict[str, Any]] | None:
        lines: list[str] = []
        try:
            if fp.endswith(".zst"):
                zcat = ZSTDCAT_BIN if os.path.exists(ZSTDCAT_BIN) else "zstdcat"
                out = subprocess.check_output(
                    [zcat, fp], stderr=subprocess.DEVNULL, text=True, errors="replace"
                )
                lines = out.splitlines()
            else:
                sz = os.path.getsize(fp)
                with open(fp, "rb") as fh:
                    if sz > 524288:
                        fh.seek(sz - 524288)
                        chunk = fh.read().decode("utf-8", errors="replace")
                        lines = chunk.splitlines()[1:]
                    else:
                        lines = fh.read().decode("utf-8", errors="replace").splitlines()
        except Exception:
            return None

        for raw in reversed(lines):
            if '"rate_limits"' not in raw:
                continue
            try:
                ev = json.loads(raw)
                rl = (ev.get("payload") or {}).get("rate_limits")
                if isinstance(rl, dict) and (rl.get("primary") or rl.get("secondary")):
                    ts = parse_ts(ev.get("timestamp")) or 0.0
                    return ts, {
                        "timestamp": ev.get("timestamp"),
                        "plan_type": rl.get("plan_type"),
                        "primary": rl.get("primary"),
                        "secondary": rl.get("secondary"),
                    }
            except Exception:
                continue
        return None

    best_ts = -1.0
    best_data: dict[str, Any] | None = None
    checked_non_null = 0
    for _, _, fp in candidates[:20]:
        res = extract_rl(fp)
        if res is not None:
            ts, data = res
            checked_non_null += 1
            if ts > best_ts:
                best_ts = ts
                best_data = data
            if checked_non_null >= 5:
                break

    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        tmp = CODEX_QUOTA_CACHE_PATH.with_suffix(".json.tmp")
        tmp.write_text(
            json.dumps({"sig": sig, "data": best_data}, ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )
        os.replace(tmp, CODEX_QUOTA_CACHE_PATH)
    except Exception:
        pass

    return best_data


def _merged_budgets(cfg: dict[str, Any] | None) -> dict[str, float]:
    out: dict[str, float] = {}
    if LEGACY_CODEBURN_CONFIG_PATH.exists():
        try:
            raw = json.loads(LEGACY_CODEBURN_CONFIG_PATH.read_text(encoding="utf-8"))
            b = raw.get("budgets") if isinstance(raw, dict) else None
            if isinstance(b, dict):
                for k, v in b.items():
                    if isinstance(v, (int, float)) and v > 0:
                        out[str(k)] = float(v)
        except Exception:
            pass
    if isinstance(cfg, dict) and isinstance(cfg.get("budgets"), dict):
        for k, v in cfg["budgets"].items():
            if isinstance(v, (int, float)) and v > 0:
                out[str(k)] = float(v)
    return out


def load_agent_quotas(
    cfg: dict[str, Any] | None = None,
    wb_month_tokens: int = 0,
    wb_month_cost: float = 0.0,
) -> list[dict[str, Any]]:
    """Read local official subscription quotas for Antigravity, Claude, Codex, and WorkBuddy budget."""
    now_local = datetime.now().astimezone()
    local_tz = now_local.tzinfo
    now_ms = int(now_local.timestamp() * 1000)
    quotas: list[dict[str, Any]] = []

    # 1) Antigravity (agy-statusline quota-samples.json)
    agy_windows: list[dict[str, Any]] = []
    agy_plan = ""
    agy_sampled_ms = 0
    if AGY_QUOTA_PATH.exists():
        try:
            qdata = json.loads(AGY_QUOTA_PATH.read_text(encoding="utf-8"))
            by_acct = qdata.get("by_acct") or {}
            cur_acct = None
            if AGY_HISTORY_PATH.exists():
                try:
                    uh = json.loads(AGY_HISTORY_PATH.read_text(encoding="utf-8"))
                    cur_acct = uh.get("cur_acct")
                    agy_plan = ((uh.get("accts") or {}).get(cur_acct or "") or {}).get("tier") or ""
                except Exception:
                    pass
            if not cur_acct or cur_acct not in by_acct:
                cur_acct = next(iter(by_acct.keys()), None)
            if cur_acct and isinstance(by_acct.get(cur_acct), list):
                latest_by_bucket: dict[str, dict[str, Any]] = {}
                for sample in by_acct[cur_acct]:
                    if isinstance(sample, dict) and sample.get("bucket_id"):
                        latest_by_bucket[sample["bucket_id"]] = sample
                ordered_ids = sorted(
                    latest_by_bucket.keys(),
                    key=lambda b: (0 if b == "gemini-weekly" else 1, b),
                )
                for bid in ordered_ids:
                    s = latest_by_bucket[bid]
                    raw_pct = round(float(s.get("used") or 0.0) * 100.0, 1)
                    reset_ms = int(s.get("reset_ms") or 0)
                    at_ms = int(s.get("at_ms") or 0)
                    agy_sampled_ms = max(agy_sampled_ms, at_ms)
                    wlabel = "7d" if bid == "gemini-weekly" else ("3P" if bid == "3p-weekly" else bid)
                    is_reset = False
                    if reset_ms > 0 and reset_ms <= now_ms:
                        rs_dt = datetime.fromtimestamp(reset_ms / 1000.0, tz=local_tz).strftime("%m-%d %H:%M")
                        pct = 0.0
                        detail = f"已于 {rs_dt} 重置"
                        is_reset = True
                    elif reset_ms > now_ms:
                        rs_dt = datetime.fromtimestamp(reset_ms / 1000.0, tz=local_tz).strftime("%m-%d %H:%M")
                        rem = _fmt_duration_short((reset_ms - now_ms) / 1000.0)
                        pct = raw_pct
                        detail = f"剩 {rem} · {rs_dt}"
                    else:
                        pct = raw_pct
                        detail = "未消耗" if raw_pct == 0.0 else f"更新 {_fmt_sample_freshness(at_ms, now_local)}"
                    agy_windows.append(
                        {
                            "label": wlabel,
                            "used_pct": pct,
                            "detail": detail,
                            "reset_ms": reset_ms,
                            "is_reset": is_reset,
                        }
                    )
        except Exception:
            pass
    quotas.append(
        {
            "agent": "antigravity",
            "short": "AGY",
            "name": "Antigravity",
            "plan": agy_plan or "本地额度",
            "windows": agy_windows,
            "footnote": f"更新 {_fmt_sample_freshness(agy_sampled_ms, now_local)}" if agy_sampled_ms else "无采样",
        }
    )

    # 2) Claude (plan-usage-history.json)
    claude_windows: list[dict[str, Any]] = []
    claude_sampled_ms = 0
    if CLAUDE_QUOTA_PATH.exists():
        try:
            cdata = json.loads(CLAUDE_QUOTA_PATH.read_text(encoding="utf-8"))
            samples = cdata.get("samples") or []
            if samples:
                latest = samples[-1]
                claude_sampled_ms = int(latest.get("t") or 0)
                u = latest.get("u") or {}
                age_s = max(0.0, (now_ms - claude_sampled_ms) / 1000.0) if claude_sampled_ms else 0.0
                fresh = _fmt_sample_freshness(claude_sampled_ms, now_local)
                if "fh" in u:
                    fh_pct = round(float(u.get("fh") or 0.0), 1)
                    fh_rem = max(0.0, round(100.0 - fh_pct, 1))
                    fh_rem_s = f"{int(fh_rem)}%" if fh_rem % 1 == 0 else f"{fh_rem:.1f}%"
                    claude_windows.append(
                        {
                            "label": "5h",
                            "used_pct": fh_pct,
                            "detail": "采样超5h" if age_s >= 5 * 3600 else f"剩 {fh_rem_s}",
                            "reset_ms": 0,
                            "is_reset": age_s >= 5 * 3600,
                        }
                    )
                if "sd" in u:
                    sd_pct = round(float(u.get("sd") or 0.0), 1)
                    sd_rem = max(0.0, round(100.0 - sd_pct, 1))
                    sd_rem_s = f"{int(sd_rem)}%" if sd_rem % 1 == 0 else f"{sd_rem:.1f}%"
                    claude_windows.append(
                        {
                            "label": "7d",
                            "used_pct": sd_pct,
                            "detail": "采样超7d" if age_s >= 7 * 86400 else f"剩 {sd_rem_s}",
                            "reset_ms": 0,
                            "is_reset": age_s >= 7 * 86400,
                        }
                    )
        except Exception:
            pass
    quotas.append(
        {
            "agent": "claude_code",
            "short": "CC",
            "name": "Claude",
            "plan": "订阅窗口",
            "windows": claude_windows,
            "footnote": f"更新 {_fmt_sample_freshness(claude_sampled_ms, now_local)}" if claude_sampled_ms else "无采样",
        }
    )

    # 3) Codex (latest rate_limits in rollout logs)
    codex_windows: list[dict[str, Any]] = []
    codex_plan = ""
    codex_sampled_ms = 0
    codex_rl = _read_codex_latest_rate_limits(now_local)
    if isinstance(codex_rl, dict):
        codex_plan = str(codex_rl.get("plan_type") or "")
        rl_ts = parse_ts(codex_rl.get("timestamp"))
        codex_sampled_ms = int(rl_ts * 1000) if rl_ts else 0
        for slot_name in ("primary", "secondary"):
            win = codex_rl.get(slot_name)
            if not isinstance(win, dict):
                continue
            wlabel = _fmt_window_minutes(win.get("window_minutes")) or slot_name
            raw_pct = round(float(win.get("used_percent") or 0.0), 1)
            resets_at = win.get("resets_at")
            reset_ms = int(resets_at) * 1000 if resets_at else 0
            is_reset = False
            if reset_ms > 0 and reset_ms <= now_ms:
                rs_dt = datetime.fromtimestamp(reset_ms / 1000.0, tz=local_tz).strftime("%m-%d")
                pct = 0.0
                detail = f"已于 {rs_dt} 重置"
                is_reset = True
            elif reset_ms > now_ms:
                rs_dt = datetime.fromtimestamp(reset_ms / 1000.0, tz=local_tz).strftime("%m-%d %H:%M")
                rem = _fmt_duration_short((reset_ms - now_ms) / 1000.0)
                pct = raw_pct
                detail = f"剩 {rem} · {rs_dt}"
            else:
                pct = raw_pct
                detail = f"采样 {_fmt_sample_freshness(codex_sampled_ms, now_local)}"
            codex_windows.append(
                {
                    "label": wlabel,
                    "used_pct": pct,
                    "detail": detail,
                    "reset_ms": reset_ms,
                    "is_reset": is_reset,
                }
            )
    quotas.append(
        {
            "agent": "codex",
            "short": "CDX",
            "name": "Codex",
            "plan": codex_plan or "订阅窗口",
            "windows": codex_windows,
            "footnote": f"上次 {_fmt_sample_freshness(codex_sampled_ms, now_local)}" if codex_sampled_ms else "无记录",
        }
    )

    # 4) WorkBuddy (custom monthly budget or actual monthly spend)
    budgets = _merged_budgets(cfg)
    wb_usd_budget = budgets.get("workbuddy_monthly_usd")
    wb_tok_budget = budgets.get("workbuddy_monthly_tokens")
    if wb_usd_budget and wb_usd_budget > 0:
        pct = round(wb_month_cost / wb_usd_budget * 100.0, 1)
        wb_plan = f"预算 {fmt_cost(wb_usd_budget)}/月"
        wb_windows = [
            {
                "label": "本月",
                "used_pct": pct,
                "detail": f"{fmt_cost(wb_month_cost)} / {fmt_cost(wb_usd_budget)}",
                "reset_ms": 0,
                "is_reset": False,
            }
        ]
    elif wb_tok_budget and wb_tok_budget > 0:
        pct = round(wb_month_tokens / wb_tok_budget * 100.0, 1)
        wb_plan = f"额度 {fmt_tokens(int(wb_tok_budget))}/月"
        wb_windows = [
            {
                "label": "本月",
                "used_pct": pct,
                "detail": f"{fmt_tokens(wb_month_tokens)} / {fmt_tokens(int(wb_tok_budget))}",
                "reset_ms": 0,
                "is_reset": False,
            }
        ]
    else:
        wb_plan = "未设预算"
        wb_windows = [
            {
                "label": "本月",
                "used_pct": None,
                "detail": f"{fmt_tokens(wb_month_tokens)} · ~{fmt_cost(wb_month_cost)}",
                "reset_ms": 0,
                "is_reset": False,
            }
        ]
    quotas.append(
        {
            "agent": "workbuddy",
            "short": "WB",
            "name": "WorkBuddy",
            "plan": wb_plan,
            "windows": wb_windows,
            "footnote": f"本月 {fmt_tokens(wb_month_tokens)}",
        }
    )

    return quotas


# ============================================================
# SwiftBar Menubar Renderer (unified with sidecar engine)
# ============================================================
def _format_cost_note(bucket: dict[str, Any]) -> str:
    if bucket["total"] == 0:
        return ""
    if bucket["priced_tokens"] == 0:
        return "unpriced"
    if bucket["priced_tokens"] < bucket["total"]:
        return f"~{fmt_cost(bucket['cost'])}*"
    return f"~{fmt_cost(bucket['cost'])}"


def _disp_width(s: str) -> int:
    w = 0
    for ch in s:
        w += 2 if ord(ch) > 127 else 1
    return w


def _pad_right(s: str, target_w: int) -> str:
    cur = _disp_width(s)
    return s + (" " * max(0, target_w - cur))


def _ansi_rgb(r: int, g: int, b: int, text: str, bold: bool = False) -> str:
    prefix = f"\x1b[1;38;2;{r};{g};{b}m" if bold else f"\x1b[38;2;{r};{g};{b}m"
    return f"{prefix}{text}\x1b[0m"


def _detect_macos_dark() -> bool:
    try:
        out = subprocess.check_output(
            ["defaults", "read", "-g", "AppleInterfaceStyle"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        return out.lower() == "dark"
    except Exception:
        return False


def render_swiftbar(engine: UsageEngine, cfg: dict[str, Any] | None = None) -> str:
    if cfg is None:
        cfg = load_config()
    snap_today = engine.get_snapshot("today", "all", cfg)
    snap_7d = engine.get_snapshot("7d", "all", cfg)
    snap_month = engine.get_snapshot("month", "all", cfg)

    today = snap_today["total"]
    week = snap_7d["total"]
    month = snap_month["total"]
    dark = _detect_macos_dark()

    # Palette tuned for macOS menu dark/light appearance
    c_main = (242, 245, 250) if dark else (24, 28, 36)
    c_sub = (156, 166, 184) if dark else (100, 110, 128)
    c_cost = (52, 211, 153) if dark else (5, 150, 105)
    c_cache = (56, 189, 248) if dark else (2, 132, 199)
    fam_rgb = {
        "Gemini": (96, 165, 250),
        "Claude": (245, 158, 11),
        "OpenAI": (52, 211, 153),
        "Hunyuan": (56, 189, 248),
        "StepFun": (251, 113, 133),
        "DeepSeek": (129, 140, 248),
        "Qwen": (192, 132, 252),
        "Other": (148, 163, 184),
    }
    tool_rgb = {
        "antigravity": (79, 140, 255),
        "claude_code": (245, 158, 11),
        "codex": (16, 185, 129),
        "workbuddy": (168, 85, 247),
    }

    # Compact menu bar title: e.g. "128M · $62.1"
    title_tok = fmt_tokens(today["total"]) if today["total"] > 0 else "0"
    if today["cost"] >= 100:
        title_cost = f" · ${today['cost']:,.0f}"
    elif today["cost"] >= 1:
        title_cost = f" · ${today['cost']:.1f}"
    elif today["cost"] > 0:
        title_cost = f" · ${today['cost']:.2f}"
    else:
        title_cost = ""

    rt = read_runtime_state()
    port = rt.get("port")
    open_action = f"href=http://127.0.0.1:{port}/" if port else "refresh=true"

    lines = [
        f"{title_tok}{title_cost} | sfimage=flame.fill sfcolor=#FF8C42 color=#1D1D1F,#F5F5F7"
    ]
    lines.append("---")

    def fmt_model_line(m: dict[str, Any], prefix: str = "") -> str:
        rgb = fam_rgb.get(m.get("family") or "Other", fam_rgb["Other"])
        lbl = "其他/未标注" if (m.get("label") or "").lower() == "unknown" else safe_text(m["label"])
        if len(lbl) > 16:
            lbl = lbl[:15] + "…"
        tok_s = fmt_tokens(m["total"]).rjust(6)
        pct_s = f"{m['token_share'] * 100:4.1f}%"
        cost_s = (fmt_cost(m["cost"]) if m["priced"] else "—").rjust(7)
        src = "/".join(t["short"] for t in (m.get("tools") or [])[:2])
        dot = _ansi_rgb(*rgb, "●")
        row = (
            f"{dot} {_ansi_rgb(*c_main, _pad_right(lbl, 16))} "
            f"{_ansi_rgb(*c_main, tok_s, bold=True)}  "
            f"{_ansi_rgb(*c_sub, pct_s)}  "
            f"{_ansi_rgb(*(c_cost if m['priced'] else c_sub), cost_s)}  "
            f"{_ansi_rgb(*c_sub, src)}"
        )
        return f"{prefix}{row} | font=Menlo size=11 ansi=true symbolize=false trim=false"

    def fmt_tool_line(t: dict[str, Any], prefix: str = "") -> str:
        rgb = tool_rgb.get(t["tool"], (148, 163, 184))
        dot = _ansi_rgb(*rgb, "▪")
        name = t["name"].ljust(11)
        tok_s = fmt_tokens(t["total"]).rjust(6)
        calls_s = f"{t['calls']:,}次".rjust(7)
        cost_s = fmt_cost(t["cost"]).rjust(7)
        row = (
            f"{dot} {_ansi_rgb(*c_main, name)}  "
            f"{_ansi_rgb(*c_main, tok_s, bold=True)}  "
            f"{_ansi_rgb(*c_sub, calls_s)}  "
            f"{_ansi_rgb(*c_cost, cost_s)}"
        )
        return f"{prefix}{row} | font=Menlo size=11 ansi=true symbolize=false trim=false"

    # Today concise block
    t_cost = f" · {fmt_cost(today['cost'])}" if today["priced_tokens"] > 0 else ""
    t_hit = f" · 命中 {today['hit'] * 100:.0f}%" if today["hit"] is not None else ""
    lines.append(
        f"今日 ({snap_today['today'][5:]})   {fmt_tokens(today['total'])}{t_cost} | "
        f"sfimage=flame.fill sfcolor=#FF8C42 color=#1D1D1F,#F5F5F7 size=13 badge={today['calls']:,}次 {open_action}"
    )
    if today["total"] > 0:
        sub_line = (
            f"  {_ansi_rgb(*c_sub, '新增 ' + fmt_tokens(today['uncached_input']))} · "
            f"{_ansi_rgb(*c_cache, '缓读 ' + fmt_tokens(today['cache_read']))} · "
            f"{_ansi_rgb(*c_sub, '输出 ' + fmt_tokens(today['output']) + t_hit)}"
        )
        lines.append(f"{sub_line} | font=Menlo size=10 ansi=true symbolize=false trim=false")
        for m in snap_today["models"][:4]:
            lines.append(fmt_model_line(m, prefix=""))
    else:
        lines.append("暂无今日调用记录 | color=#6B7280,#9CA3AF size=11")

    lines.append("---")

    # 7 Days & Month compact rows with crisp colored submenus
    def append_period_submenu(title_txt: str, icon: str, icon_col: str, snap: dict[str, Any], top_n: int) -> None:
        tot = snap["total"]
        cost_p = f" · {fmt_cost(tot['cost'])}" if tot["priced_tokens"] > 0 else ""
        lines.append(
            f"{title_txt}   {fmt_tokens(tot['total'])}{cost_p} | "
            f"sfimage={icon} sfcolor={icon_col} color=#1D1D1F,#F5F5F7 size=13 badge={tot['calls']:,}次"
        )
        if tot["total"] > 0:
            hit_s = f" · 命中 {tot['hit'] * 100:.0f}%" if tot["hit"] is not None else ""
            meta = (
                f"{_ansi_rgb(*c_main, fmt_tokens_cn(tot['total']), bold=True)}  "
                f"{_ansi_rgb(*c_sub, '新增 ' + fmt_tokens(tot['uncached_input']) + ' · 输出 ' + fmt_tokens(tot['output']) + hit_s)}"
            )
            lines.append(f"--{meta} | font=Menlo size=10 ansi=true symbolize=false trim=false")
            lines.append("-----")
            active_tools = [t for t in snap["tools"] if t["total"] > 0]
            for t in active_tools:
                lines.append(fmt_tool_line(t, prefix="--"))
            if snap["models"]:
                lines.append("-----")
                for m in snap["models"][:top_n]:
                    lines.append(fmt_model_line(m, prefix="--"))

    append_period_submenu("近 7 天", "calendar", "#60A5FA", snap_7d, top_n=8)
    month_num = snap_month["month"].split("-")[-1].lstrip("0") or snap_month["month"]
    append_period_submenu(f"本月 ({month_num}月)", "chart.bar.xaxis", "#A855F7", snap_month, top_n=10)

    lines.append("---")

    if port:
        lines.append(
            f"打开完整 Web 看板 | sfimage=macwindow sfcolor=#FF8C42 color=#1D1D1F,#F5F5F7 size=13 "
            f"href=http://127.0.0.1:{port}/"
        )
    lines.append(
        "立即刷新 | sfimage=arrow.clockwise sfcolor=#34D399 color=#1D1D1F,#F5F5F7 size=13 refresh=true"
    )

    script_path = str(Path(__file__).resolve())
    py_bin = "/opt/homebrew/bin/python3" if os.path.exists("/opt/homebrew/bin/python3") else sys.executable
    lines.append(
        f"重建本地缓存并刷新 | sfimage=arrow.triangle.2.circlepath sfcolor=#94A3B8 color=#6B7280,#9CA3AF size=12 "
        f"shell={py_bin} param1={script_path} param2=--menubar param3=--rebuild-cache terminal=false refresh=true"
    )
    if os.path.exists(CODEBURN_BIN):
        lines.append(
            f"终端 CodeBurn 看板 | sfimage=terminal sfcolor=#94A3B8 color=#6B7280,#9CA3AF size=12 "
            f"shell={CODEBURN_BIN} param1=report terminal=true"
        )

    return "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description="Local CodeBurn multi-tool stats engine")
    parser.add_argument("--menubar", action="store_true", help="Output SwiftBar menubar format")
    parser.add_argument("--menubar-json", action="store_true", help="Output compact JSON for native menubar app")
    parser.add_argument("--quotas-json", action="store_true", help="Output fast per-agent quota JSON only")
    parser.add_argument("--wb-tokens", type=int, default=0, help="WorkBuddy monthly tokens override for --quotas-json")
    parser.add_argument("--wb-cost", type=float, default=0.0, help="WorkBuddy monthly cost USD override for --quotas-json")
    parser.add_argument("--json", action="store_true", help="Output JSON snapshot")
    parser.add_argument("--range", default="today", help="Range: today|7d|month|30d|90d|all")
    parser.add_argument("--tool", default="all", help="Tool filter: all|antigravity|claude_code|codex|workbuddy")
    parser.add_argument("--rebuild-cache", action="store_true", help="Clear cache and rescan")
    parser.add_argument(
        "--export-device",
        action="store_true",
        help="Export this machine's local usage history as a compact JSON snapshot (no chat text)",
    )
    parser.add_argument(
        "-o",
        "--output",
        default="",
        help="Output path for --export-device (default: ./codeburn-<device>-<date>.json; '-' for stdout)",
    )
    parser.add_argument("--device-name", default="", help="Custom device name label for --export-device")
    parser.add_argument(
        "--import-device",
        nargs="+",
        metavar="FILE",
        help="Import one or more device snapshot JSON files into local imports/ (auto-replaces same device)",
    )
    parser.add_argument("--list-imports", action="store_true", help="List imported external device snapshots")
    parser.add_argument("--remove-import", metavar="NAME", help="Remove an imported device snapshot by name/file/id")
    args = parser.parse_args()

    cfg = load_config()
    if args.quotas_json:
        print(
            json.dumps(
                load_agent_quotas(cfg=cfg, wb_month_tokens=args.wb_tokens, wb_month_cost=args.wb_cost),
                ensure_ascii=False,
            )
        )
        return

    if args.list_imports:
        items = list_imported_snapshots()
        if not items:
            print(f"当前暂无导入的外部设备快照（目录：{IMPORTS_DIR}）")
            return
        print(f"已导入 {len(items)} 份设备快照（目录：{IMPORTS_DIR}）：")
        for it in items:
            dr = f"{it['date_range'][0]} ~ {it['date_range'][1]}" if len(it["date_range"]) == 2 else "无数据"
            flag = " [本机·已跳过]" if it["skipped_self"] else ""
            print(
                f"  - {it['device_name']} ({it['file']}){flag} | "
                f"{dr} ({it['days']}天) | {fmt_tokens(it['total_tokens'])} tokens | "
                f"导出于 {it['exported_at']}"
            )
        return

    if args.remove_import:
        removed = remove_imported_snapshot(args.remove_import)
        if not removed:
            print(f"未找到匹配的导入快照：{args.remove_import}", file=sys.stderr)
            sys.exit(1)
        print(f"已移除：{', '.join(removed)}（运行中的看板将在 15 秒内自动刷新）")
        return

    if args.import_device:
        exit_code = 0
        for raw_fp in args.import_device:
            try:
                res = import_device_snapshot_file(Path(raw_fp))
                dr = f"{res['date_range'][0]} ~ {res['date_range'][1]}" if len(res["date_range"]) == 2 else "无数据"
                rep_note = f"（已覆盖旧快照：{', '.join(res['replaced'])}）" if res["replaced"] else ""
                print(
                    f"已导入 [{res['device_name']}] -> {res['dest']}{rep_note}\n"
                    f"  范围：{dr}（{res['days']} 天，{res['rows']} 条聚合记录，{fmt_tokens(res['total_tokens'])} tokens）"
                )
            except Exception as exc:
                print(f"导入失败 ({raw_fp}): {exc}", file=sys.stderr)
                exit_code = 1
        if exit_code == 0:
            print("运行中的菜单栏与 Web 看板将在 15–30 秒内自动合并生效。")
        sys.exit(exit_code)

    if args.export_device:
        eng = UsageEngine()
        snap = eng.export_device_snapshot(cfg=cfg, device_name=args.device_name or None, rebuild=args.rebuild_cache)
        encoded = json.dumps(snap, ensure_ascii=False, separators=(",", ":"))
        out_arg = (args.output or "").strip()
        if out_arg == "-":
            print(encoded)
        else:
            if out_arg:
                dest = Path(out_arg).expanduser()
                if dest.exists() and dest.is_dir():
                    stem = _safe_snapshot_stem(snap["device_name"], snap["device_id"])
                    dest = dest / f"codeburn-{stem}-{datetime.now().strftime('%Y%m%d')}.json"
            else:
                stem = _safe_snapshot_stem(snap["device_name"], snap["device_id"])
                dest = Path.cwd() / f"codeburn-{stem}-{datetime.now().strftime('%Y%m%d')}.json"
            dest.parent.mkdir(parents=True, exist_ok=True)
            tmp = dest.with_suffix(".json.tmp")
            tmp.write_text(encoded + "\n", encoding="utf-8")
            os.replace(tmp, dest)
            size_kb = dest.stat().st_size / 1024.0
            dr = f"{snap['date_range'][0]} ~ {snap['date_range'][1]}" if len(snap["date_range"]) == 2 else "无数据"
            s = snap["summary"]
            tools_str = ", ".join(f"{k}:{fmt_tokens(v)}" for k, v in s["by_tool"].items()) or "无"
            print(
                f"已导出设备快照：{dest} ({size_kb:.1f} KB)\n"
                f"  设备：{snap['device_name']} (id={snap['device_id']})\n"
                f"  范围：{dr}（{s['days']} 天，{s['rows']} 条记录，总计 {fmt_tokens(s['total_tokens'])} tokens）\n"
                f"  分工具：{tools_str}",
                file=sys.stderr,
            )
        return

    eng = UsageEngine()
    eng.refresh(cfg=cfg, rebuild=args.rebuild_cache)
    if args.menubar:
        print(render_swiftbar(eng, cfg), end="")
    elif args.menubar_json:
        print(json.dumps(eng.get_menubar_payload(cfg), ensure_ascii=False))
    else:
        snap = eng.get_snapshot(range_key=args.range, tool_filter=args.tool, cfg=cfg)
        print(json.dumps(snap, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
