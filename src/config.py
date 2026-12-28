#!/usr/bin/env python3
"""Local configuration storage for local-codeburn (100% offline)."""

from __future__ import annotations

import copy
import json
import os
from pathlib import Path
from typing import Any

HOME = Path.home()
DATA_DIR = HOME / ".gemini" / "antigravity" / "plugin_data" / "local-codeburn"
CONFIG_PATH = DATA_DIR / "config.json"
RUNTIME_STATE_PATH = DATA_DIR / "runtime.json"
IMPORTS_DIR = DATA_DIR / "imports"

DEFAULT_CONFIG: dict[str, Any] = {
    "bar_enabled": True,
    "bar_period": "today",       # today | 7d | month
    "bar_layout": "single",      # single | double
    "bar_top_models": 3,         # 1..5
    "bar_show_tools": True,
    "bar_show_cost": True,
    "bar_show_cache": True,
    "bar_theme": "auto",         # auto | amber | mono | catppuccin
    "default_range": "today",    # today | 7d | month | 30d | 90d | all
    "enabled_tools": {
        "claude_code": True,
        "codex": True,
        "antigravity": True,
        "workbuddy": True,
    },
    "recover_deleted": True,
    "backfill_history": True,
    "backfill_days": 365,
    "refresh_interval_sec": 15,
    # USD per 1M tokens: {"model-id": {"input": 3.0, "output": 15.0, "cache_write": 0.0, "cache_read": 0.15}}
    "custom_pricing": {},
    # Optional custom budgets: {"workbuddy_monthly_usd": 20.0, "workbuddy_monthly_tokens": null}
    "budgets": {},
}


def _deep_merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    out = copy.deepcopy(base)
    for k, v in override.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict) and k != "custom_pricing":
            out[k] = _deep_merge(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def sanitize_config(raw: dict[str, Any]) -> dict[str, Any]:
    cfg = _deep_merge(DEFAULT_CONFIG, raw if isinstance(raw, dict) else {})
    cfg["bar_enabled"] = bool(cfg.get("bar_enabled", True))
    if cfg.get("bar_period") not in ("today", "7d", "month"):
        cfg["bar_period"] = "today"
    if cfg.get("bar_layout") not in ("single", "double"):
        cfg["bar_layout"] = "single"
    try:
        cfg["bar_top_models"] = max(1, min(5, int(cfg.get("bar_top_models", 3))))
    except Exception:
        cfg["bar_top_models"] = 3
    cfg["bar_show_tools"] = bool(cfg.get("bar_show_tools", True))
    cfg["bar_show_cost"] = bool(cfg.get("bar_show_cost", True))
    cfg["bar_show_cache"] = bool(cfg.get("bar_show_cache", True))
    if cfg.get("bar_theme") not in ("auto", "amber", "mono", "catppuccin"):
        cfg["bar_theme"] = "auto"
    if cfg.get("default_range") not in ("today", "7d", "month", "30d", "90d", "all"):
        cfg["default_range"] = "today"
    et = cfg.get("enabled_tools") or {}
    cfg["enabled_tools"] = {
        k: bool(et.get(k, True))
        for k in ("claude_code", "codex", "antigravity", "workbuddy")
    }
    cfg["recover_deleted"] = bool(cfg.get("recover_deleted", True))
    cfg["backfill_history"] = bool(cfg.get("backfill_history", True))
    try:
        cfg["backfill_days"] = max(30, min(400, int(cfg.get("backfill_days", 180))))
    except Exception:
        cfg["backfill_days"] = 180
    try:
        cfg["refresh_interval_sec"] = max(5, min(300, int(cfg.get("refresh_interval_sec", 15))))
    except Exception:
        cfg["refresh_interval_sec"] = 15

    clean_pricing: dict[str, dict[str, float]] = {}
    raw_cp = cfg.get("custom_pricing")
    if isinstance(raw_cp, dict):
        for model_key, vals in raw_cp.items():
            mk = str(model_key or "").strip().lower()
            if not mk or not isinstance(vals, dict):
                continue
            try:
                clean_pricing[mk] = {
                    "input": max(0.0, float(vals.get("input") or 0.0)),
                    "output": max(0.0, float(vals.get("output") or 0.0)),
                    "cache_write": max(0.0, float(vals.get("cache_write") or 0.0)),
                    "cache_read": max(0.0, float(vals.get("cache_read") or 0.0)),
                }
            except Exception:
                continue
    cfg["custom_pricing"] = clean_pricing

    clean_budgets: dict[str, float] = {}
    raw_budgets = cfg.get("budgets")
    if isinstance(raw_budgets, dict):
        for bk, bv in raw_budgets.items():
            k = str(bk or "").strip()
            if not k or bv is None:
                continue
            try:
                num = float(bv)
                if num > 0:
                    clean_budgets[k] = num
            except Exception:
                continue
    cfg["budgets"] = clean_budgets
    return cfg


def load_config() -> dict[str, Any]:
    if not CONFIG_PATH.exists():
        return copy.deepcopy(DEFAULT_CONFIG)
    try:
        raw = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
        return sanitize_config(raw)
    except Exception:
        return copy.deepcopy(DEFAULT_CONFIG)


def save_config(patch: dict[str, Any]) -> dict[str, Any]:
    cur = load_config()
    merged = _deep_merge(cur, patch if isinstance(patch, dict) else {})
    if isinstance(patch, dict) and "custom_pricing" in patch and isinstance(patch["custom_pricing"], dict):
        merged["custom_pricing"] = patch["custom_pricing"]
    if isinstance(patch, dict) and "budgets" in patch and isinstance(patch["budgets"], dict):
        merged["budgets"] = patch["budgets"]
    cfg = sanitize_config(merged)
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    tmp = CONFIG_PATH.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, CONFIG_PATH)
    return cfg


def write_runtime_state(info: dict[str, Any]) -> None:
    try:
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        tmp = RUNTIME_STATE_PATH.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(info, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        os.replace(tmp, RUNTIME_STATE_PATH)
    except Exception:
        pass


def read_runtime_state() -> dict[str, Any]:
    try:
        if RUNTIME_STATE_PATH.exists():
            return json.loads(RUNTIME_STATE_PATH.read_text(encoding="utf-8"))
    except Exception:
        pass
    return {}
