#!/usr/bin/env python3
"""
Local CodeBurn Antigravity UI Sidecar HTTP server (100% offline, 127.0.0.1 only).

Serves:
  - Right-side AUX_PANE web dashboard (Overview / Models / Trends / Settings)
  - Background incremental multi-tool stats refresh & history backfill
  - Local CDP injector for the global multi-model bar above Antigravity chat inputs
"""

from __future__ import annotations

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import sys
import threading
import time
from typing import Any
from urllib.parse import parse_qs, urlparse

SRC_DIR = Path(__file__).resolve().parent
PLUGIN_ROOT = SRC_DIR.parent
WEB_DIR = PLUGIN_ROOT / "web"

sys.path.insert(0, str(SRC_DIR))

from cdp import CdpInjector  # noqa: E402
from config import load_config, save_config, write_runtime_state  # noqa: E402
from engine import UsageEngine  # noqa: E402

OFFICIAL_PRELOAD_CANDIDATES = (
    Path.home() / ".gemini" / "antigravity" / "lib" / "node_modules" / "sidecar_sdk" / "preload.js",
    Path.home() / ".gemini" / "config" / "node_modules" / "sidecar_sdk" / "preload.js",
)

FALLBACK_PRELOAD_JS = """\
(function(){
  const p = new URLSearchParams(location.search);
  window.sidecar = window.sidecar || {
    token: p.get('token') || '',
    conversationId: p.get('conversationId') || ''
  };
  window.addEventListener('message', (ev) => {
    if (ev.data && ev.data.type === 'theme-change' && ev.data.payload && ev.data.payload.cssVariables) {
      for (const [k, v] of Object.entries(ev.data.payload.cssVariables)) {
        document.documentElement.style.setProperty(k, v);
      }
    }
  });
})();
"""


def load_preload_js() -> bytes:
    for p in OFFICIAL_PRELOAD_CANDIDATES:
        try:
            if p.exists():
                return p.read_bytes()
        except Exception:
            pass
    return FALLBACK_PRELOAD_JS.encode("utf-8")


class AppState:
    def __init__(self, port: int, ui_token: str) -> None:
        self.port = port
        self.ui_token = ui_token
        self.engine = UsageEngine()
        self.cdp = CdpInjector(WEB_DIR / "bar.js", sidecar_port=port)
        self.stop_event = threading.Event()
        self.wake_event = threading.Event()
        self.cfg_lock = threading.RLock()
        self.cfg = load_config()

    def get_cfg(self) -> dict[str, Any]:
        with self.cfg_lock:
            return dict(self.cfg)

    def update_cfg(self, patch: dict[str, Any]) -> dict[str, Any]:
        with self.cfg_lock:
            self.cfg = save_config(patch)
            cfg = dict(self.cfg)
        self.wake_event.set()
        return cfg

    def engine_loop(self) -> None:
        # Initial fast refresh (recent 35d + seed cache)
        try:
            self.engine.refresh(cfg=self.get_cfg(), rebuild=False)
        except Exception as exc:
            print(f"[local-codeburn] initial refresh error: {exc}", file=sys.stderr, flush=True)

        last_recent = time.monotonic()
        while not self.stop_event.is_set():
            cfg = self.get_cfg()
            interval = float(cfg.get("refresh_interval_sec", 15))
            now_m = time.monotonic()

            if now_m - last_recent >= interval:
                try:
                    self.engine.refresh(cfg=cfg, rebuild=False)
                except Exception as exc:
                    print(f"[local-codeburn] refresh error: {exc}", file=sys.stderr, flush=True)
                last_recent = time.monotonic()
            elif cfg.get("backfill_history", True) and self.engine.meta.get("backfill_state") == "running":
                # Gentle background history backfill (15 files per step)
                try:
                    n = self.engine.backfill_batch(batch_size=15, cfg=cfg)
                    if n > 0:
                        self.wake_event.set()
                except Exception as exc:
                    print(f"[local-codeburn] backfill error: {exc}", file=sys.stderr, flush=True)
                self.stop_event.wait(0.35)
                continue

            self.stop_event.wait(1.0)

    def cdp_loop(self) -> None:
        # Wait briefly for initial engine refresh
        self.stop_event.wait(0.4)
        while not self.stop_event.is_set():
            try:
                cfg = self.get_cfg()
                if not cfg.get("bar_enabled", True):
                    self.cdp.teardown()
                    self.cdp.status = {
                        "connected": False,
                        "port": None,
                        "target_title": "",
                        "error": "已在设置中关闭输入框上方状态栏",
                        "last_push_at": self.cdp.status.get("last_push_at", 0),
                    }
                else:
                    payload = self.engine.get_bar_payload(cfg)
                    action = self.cdp.sync(payload)
                    if action and isinstance(action, dict):
                        if action.get("bar_period") in ("today", "7d", "month"):
                            new_cfg = self.update_cfg({"bar_period": action["bar_period"]})
                            self.cdp.sync(self.engine.get_bar_payload(new_cfg))
            except Exception as exc:
                print(f"[local-codeburn] cdp sync error: {exc}", file=sys.stderr, flush=True)
            self.wake_event.wait(3.0)
            self.wake_event.clear()


def make_handler(app: AppState):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt: str, *args: Any) -> None:
            # Keep stderr quiet unless errors happen
            return

        def _send(self, code: int, ctype: str, body: bytes, extra_headers: dict[str, str] | None = None) -> None:
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            if extra_headers:
                for k, v in extra_headers.items():
                    self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def _send_json(self, code: int, obj: Any) -> None:
            raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            self._send(code, "application/json; charset=utf-8", raw)

        def _check_token(self, query: dict[str, list[str]]) -> bool:
            if not app.ui_token:
                return True
            hdr = self.headers.get("X-Sidecar-Token") or self.headers.get("x-sidecar-token") or ""
            qtok = (query.get("token") or [""])[0]
            return hdr == app.ui_token or qtok == app.ui_token

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            path = parsed.path
            query = parse_qs(parsed.query)

            try:
                if path == "/" or path == "/index.html":
                    self._send(200, "text/html; charset=utf-8", (WEB_DIR / "index.html").read_bytes())
                elif path == "/styles.css":
                    self._send(200, "text/css; charset=utf-8", (WEB_DIR / "styles.css").read_bytes())
                elif path == "/app.js":
                    self._send(200, "application/javascript; charset=utf-8", (WEB_DIR / "app.js").read_bytes())
                elif path == "/bar.js":
                    self._send(200, "application/javascript; charset=utf-8", (WEB_DIR / "bar.js").read_bytes())
                elif path == "/preload.js":
                    self._send(200, "application/javascript; charset=utf-8", load_preload_js())
                elif path == "/api/snapshot":
                    rng = (query.get("range") or [app.get_cfg().get("default_range", "today")])[0]
                    tool = (query.get("tool") or ["all"])[0]
                    snap = app.engine.get_snapshot(range_key=rng, tool_filter=tool, cfg=app.get_cfg())
                    snap["cdp"] = app.cdp.status
                    snap["port"] = app.port
                    self._send_json(200, snap)
                elif path == "/api/day":
                    day_str = (query.get("date") or [""])[0]
                    tool = (query.get("tool") or ["all"])[0]
                    if len(day_str) != 10:
                        self._send_json(400, {"error": "invalid date"})
                        return
                    self._send_json(200, app.engine.get_day_detail(day_str, tool_filter=tool, cfg=app.get_cfg()))
                elif path == "/api/bar":
                    self._send_json(200, app.engine.get_bar_payload(app.get_cfg()))
                elif path == "/api/menubar-data":
                    self._send_json(200, app.engine.get_menubar_payload(app.get_cfg()))
                elif path == "/api/status":
                    self._send_json(
                        200,
                        {
                            "ok": True,
                            "port": app.port,
                            "meta": app.engine.meta,
                            "cdp": app.cdp.status,
                            "config": app.get_cfg(),
                        },
                    )
                elif path == "/api/export":
                    rng = (query.get("range") or ["month"])[0]
                    tool = (query.get("tool") or ["all"])[0]
                    fmt = (query.get("format") or ["csv"])[0].lower()
                    if fmt == "json":
                        snap = app.engine.get_snapshot(range_key=rng, tool_filter=tool, cfg=app.get_cfg())
                        body = json.dumps(snap, ensure_ascii=False, indent=2).encode("utf-8")
                        self._send(
                            200,
                            "application/json; charset=utf-8",
                            body,
                            {"Content-Disposition": f'attachment; filename="codeburn-{rng}-{tool}.json"'},
                        )
                    else:
                        csv_text = app.engine.export_csv(rng, tool, cfg=app.get_cfg())
                        self._send(
                            200,
                            "text/csv; charset=utf-8",
                            csv_text.encode("utf-8-sig"),
                            {"Content-Disposition": f'attachment; filename="codeburn-{rng}-{tool}.csv"'},
                        )
                else:
                    self._send_json(404, {"error": "not found"})
            except Exception as exc:
                self._send_json(500, {"error": str(exc)})

        def do_POST(self) -> None:
            parsed = urlparse(self.path)
            path = parsed.path
            query = parse_qs(parsed.query)

            if not self._check_token(query):
                self._send_json(401, {"error": "unauthorized"})
                return

            length = int(self.headers.get("Content-Length") or 0)
            raw_body = self.rfile.read(min(length, 1_000_000)) if length > 0 else b"{}"
            try:
                body = json.loads(raw_body.decode("utf-8") or "{}")
            except Exception:
                self._send_json(400, {"error": "invalid json"})
                return

            try:
                if path == "/api/config":
                    cfg = app.update_cfg(body if isinstance(body, dict) else {})
                    self._send_json(200, {"ok": True, "config": cfg})
                elif path == "/api/refresh":
                    rebuild = bool((query.get("rebuild") or ["0"])[0] == "1" or (isinstance(body, dict) and body.get("rebuild")))
                    app.engine.refresh(cfg=app.get_cfg(), rebuild=rebuild)
                    app.wake_event.set()
                    self._send_json(200, {"ok": True, "meta": app.engine.meta})
                else:
                    self._send_json(404, {"error": "not found"})
            except Exception as exc:
                self._send_json(500, {"error": str(exc)})

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description="Local CodeBurn Antigravity UI Sidecar")
    parser.add_argument("--port", type=int, default=0, help="HTTP port (defaults to ANTIGRAVITY_SIDECAR_WEB_PORT or 47829)")
    args = parser.parse_args()

    env_port = int(os.environ.get("ANTIGRAVITY_SIDECAR_WEB_PORT") or 0)
    port = args.port or env_port or 47829
    ui_token = os.environ.get("ANTIGRAVITY_SIDECAR_UI_TOKEN") or ""

    server = ThreadingHTTPServer(("127.0.0.1", port), lambda *a, **kw: None)
    bound_port = server.server_address[1]
    app = AppState(port=bound_port, ui_token=ui_token)
    server.RequestHandlerClass = make_handler(app)

    write_runtime_state({"port": bound_port, "pid": os.getpid(), "started_at": int(time.time())})
    print(f"[local-codeburn] listening on 127.0.0.1:{bound_port}", file=sys.stderr, flush=True)

    t_eng = threading.Thread(target=app.engine_loop, name="cb-engine", daemon=True)
    t_cdp = threading.Thread(target=app.cdp_loop, name="cb-cdp", daemon=True)
    t_eng.start()
    t_cdp.start()

    def _handle_sig(_signum, _frame):
        app.stop_event.set()
        app.wake_event.set()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _handle_sig)
    signal.signal(signal.SIGINT, _handle_sig)

    try:
        server.serve_forever(poll_interval=0.5)
    finally:
        app.stop_event.set()
        app.cdp.teardown()
        server.server_close()


if __name__ == "__main__":
    main()
