#!/usr/bin/env python3
"""
Zero-dependency local Chrome DevTools Protocol (CDP) client & statusbar injector
for Google Antigravity on macOS (127.0.0.1 only, strictly offline).
Supports multiple Antigravity windows and strictly ignores embedded web browser tabs.
"""

from __future__ import annotations

import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import struct
import threading
import time
from typing import Any
from urllib.parse import urlparse

HOME = Path.home()
DEVTOOLS_PORT_FILE = HOME / "Library" / "Application Support" / "Antigravity" / "DevToolsActivePort"


class LocalWebSocket:
    """Minimal RFC 6455 WebSocket client over 127.0.0.1 TCP (stdlib only)."""

    def __init__(self, ws_url: str, timeout: float = 5.0) -> None:
        parsed = urlparse(ws_url)
        host = parsed.hostname or "127.0.0.1"
        if host not in ("127.0.0.1", "localhost", "::1"):
            raise ValueError(f"Refusing non-loopback CDP host: {host}")
        port = parsed.port or 80
        path = parsed.path or "/"
        if parsed.query:
            path = f"{path}?{parsed.query}"

        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.sock.settimeout(timeout)

        key = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
        req = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {host}:{port}\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n"
            f"\r\n"
        )
        self.sock.sendall(req.encode("ascii"))

        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("EOF during WebSocket handshake")
            buf += chunk
            if len(buf) > 65536:
                raise ConnectionError("Oversized handshake response")

        header_part, self._extra = buf.split(b"\r\n\r\n", 1)
        status_line = header_part.split(b"\r\n", 1)[0].decode("latin1", errors="replace")
        if " 101 " not in status_line:
            raise ConnectionError(f"WebSocket upgrade rejected: {status_line}")

        expected_accept = base64.b64encode(
            hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")).digest()
        ).decode("ascii")
        if expected_accept.encode("ascii") not in header_part:
            raise ConnectionError("Invalid Sec-WebSocket-Accept")

    def _recv_exact(self, n: int) -> bytes:
        chunks = []
        if self._extra:
            take = min(n, len(self._extra))
            chunks.append(self._extra[:take])
            self._extra = self._extra[take:]
            n -= take
        while n > 0:
            c = self.sock.recv(n)
            if not c:
                raise ConnectionError("WebSocket closed")
            chunks.append(c)
            n -= len(c)
        return b"".join(chunks)

    def send_text(self, text: str) -> None:
        self._send_frame(0x1, text.encode("utf-8"))

    def _send_frame(self, opcode: int, payload: bytes) -> None:
        header = bytearray()
        header.append(0x80 | (opcode & 0x0F))
        length = len(payload)
        if length < 126:
            header.append(0x80 | length)
        elif length < 65536:
            header.append(0x80 | 126)
            header.extend(struct.pack("!H", length))
        else:
            header.append(0x80 | 127)
            header.extend(struct.pack("!Q", length))
        mask = secrets.token_bytes(4)
        header.extend(mask)
        masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
        self.sock.sendall(bytes(header) + masked)

    def recv_text(self, timeout: float = 5.0) -> str:
        self.sock.settimeout(timeout)
        fragments: list[bytes] = []
        while True:
            b1, b2 = self._recv_exact(2)
            fin = bool(b1 & 0x80)
            opcode = b1 & 0x0F
            masked = bool(b2 & 0x80)
            length = b2 & 0x7F
            if length == 126:
                length = struct.unpack("!H", self._recv_exact(2))[0]
            elif length == 127:
                length = struct.unpack("!Q", self._recv_exact(8))[0]
            mask = self._recv_exact(4) if masked else b""
            payload = self._recv_exact(length) if length else b""
            if masked and payload:
                payload = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))

            if opcode == 0x8:
                raise ConnectionError("WebSocket closed by peer")
            if opcode == 0x9:
                self._send_frame(0xA, payload)
                continue
            if opcode == 0xA:
                continue
            if opcode in (0x1, 0x2, 0x0):
                fragments.append(payload)
                if fin:
                    return b"".join(fragments).decode("utf-8", errors="replace")

    def close(self) -> None:
        try:
            self.sock.close()
        except Exception:
            pass


class _PageSession:
    def __init__(self, ws_url: str, title: str) -> None:
        self.ws_url = ws_url
        self.title = title
        self.ws = LocalWebSocket(ws_url, timeout=5.0)
        self.msg_id = 0
        self.script_id: str | None = None
        self.injected_hash = ""
        self.last_payload_str = ""

    def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 5.0) -> dict[str, Any]:
        self.msg_id += 1
        req_id = self.msg_id
        msg: dict[str, Any] = {"id": req_id, "method": method}
        if params is not None:
            msg["params"] = params
        self.ws.send_text(json.dumps(msg, separators=(",", ":")))

        deadline = time.monotonic() + timeout
        while True:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError(f"CDP timeout waiting for {method}")
            raw = self.ws.recv_text(timeout=rem)
            data = json.loads(raw)
            if data.get("id") == req_id:
                if "error" in data:
                    raise RuntimeError(str(data["error"]))
                return data.get("result") or {}

    def close(self) -> None:
        self.ws.close()


class CdpInjector:
    """Keeps web/bar.js injected into all Antigravity main windows and pushes global stats."""

    def __init__(self, bar_js_path: Path, sidecar_port: int | None = None) -> None:
        self.bar_js_path = bar_js_path
        self.sidecar_port = sidecar_port
        self._lock = threading.Lock()
        self._sessions: dict[str, _PageSession] = {}
        self.status: dict[str, Any] = {
            "connected": False,
            "port": None,
            "target_title": "",
            "error": "",
            "last_push_at": 0,
        }

    def _read_port(self) -> int | None:
        env_file = os.environ.get("AGY_DEVTOOLS_PORT_FILE")
        p = Path(env_file) if env_file else DEVTOOLS_PORT_FILE
        if not p.exists():
            return None
        try:
            first = p.read_text(encoding="utf-8", errors="replace").splitlines()[0].strip()
            port = int(first)
            return port if 1 <= port <= 65535 else None
        except Exception:
            return None

    def _find_antigravity_pages(self, port: int) -> list[tuple[str, str]]:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3.0)
        try:
            conn.request("GET", "/json/list")
            resp = conn.getresponse()
            if resp.status != 200:
                return []
            targets = json.loads(resp.read().decode("utf-8", errors="replace"))
        finally:
            conn.close()

        matched: list[tuple[str, str]] = []
        for t in targets:
            if not isinstance(t, dict) or t.get("type") != "page":
                continue
            ws = str(t.get("webSocketDebuggerUrl") or "")
            url = str(t.get("url") or "")
            title = str(t.get("title") or "")
            if not ws or not url:
                continue
            # Strictly match Antigravity's own loopback app pages (skip embedded webview tabs, data:, plugin://, devtools://)
            low_u = url.lower()
            if not (
                low_u.startswith("https://127.0.0.1:")
                or low_u.startswith("http://127.0.0.1:")
                or low_u.startswith("https://localhost:")
                or low_u.startswith("http://localhost:")
            ):
                continue
            if self.sidecar_port and f":{self.sidecar_port}/" in low_u:
                continue
            matched.append((ws, title or "Antigravity"))
        return matched

    def _close_all(self) -> None:
        for s in self._sessions.values():
            s.close()
        self._sessions.clear()

    def sync(self, bar_payload: dict[str, Any]) -> dict[str, Any] | None:
        with self._lock:
            port = self._read_port()
            if not port:
                self._close_all()
                self.status = {
                    "connected": False,
                    "port": None,
                    "target_title": "",
                    "error": "未检测到调试端口（如需输入框上方状态栏，请带 --remote-debugging-port=0 启动 Antigravity）",
                    "last_push_at": self.status.get("last_push_at", 0),
                }
                return None

            try:
                pages = self._find_antigravity_pages(port)
            except Exception as exc:
                self._close_all()
                self.status = {
                    "connected": False,
                    "port": port,
                    "target_title": "",
                    "error": f"无法查询本地调试端口: {exc}",
                    "last_push_at": self.status.get("last_push_at", 0),
                }
                return None

            if not pages:
                self._close_all()
                self.status = {
                    "connected": False,
                    "port": port,
                    "target_title": "",
                    "error": "未发现 Antigravity 主窗口页面",
                    "last_push_at": self.status.get("last_push_at", 0),
                }
                return None

            active_urls = {u for u, _ in pages}
            for stale in list(self._sessions.keys()):
                if stale not in active_urls:
                    self._sessions.pop(stale).close()

            bar_js = self.bar_js_path.read_text(encoding="utf-8")
            js_hash = hashlib.sha256(bar_js.encode("utf-8")).hexdigest()[:16]
            payload_str = json.dumps(bar_payload, ensure_ascii=False, separators=(",", ":"))

            user_action: dict[str, Any] | None = None
            connected_titles: list[str] = []
            last_err = ""

            for ws_url, title in pages:
                try:
                    sess = self._sessions.get(ws_url)
                    if sess is None:
                        sess = _PageSession(ws_url, title)
                        self._sessions[ws_url] = sess

                    need_inject = sess.injected_hash != js_hash
                    if not need_inject:
                        chk = sess.call(
                            "Runtime.evaluate",
                            {
                                "expression": f"Boolean(window.__codeburnBar && window.__codeburnBar.v === {json.dumps(js_hash)})",
                                "returnByValue": True,
                            },
                        )
                        if not (chk.get("result") or {}).get("value"):
                            need_inject = True

                    if need_inject:
                        if sess.script_id:
                            try:
                                sess.call("Page.removeScriptToEvaluateOnNewDocument", {"identifier": sess.script_id})
                            except Exception:
                                pass
                            sess.script_id = None
                        wrapped = f"window.__codeburnBarVersion = {json.dumps(js_hash)};\n{bar_js}"
                        added = sess.call("Page.addScriptToEvaluateOnNewDocument", {"source": wrapped})
                        sess.script_id = added.get("identifier")
                        sess.call("Runtime.evaluate", {"expression": wrapped, "returnByValue": True})
                        sess.injected_hash = js_hash
                        sess.last_payload_str = ""

                    act_res = sess.call(
                        "Runtime.evaluate",
                        {
                            "expression": "(window.__codeburnBar && window.__codeburnBar.takeAction) ? window.__codeburnBar.takeAction() : null",
                            "returnByValue": True,
                        },
                    )
                    act = (act_res.get("result") or {}).get("value")
                    if isinstance(act, dict) and user_action is None:
                        user_action = act

                    if payload_str != sess.last_payload_str or act is not None:
                        sess.call(
                            "Runtime.evaluate",
                            {
                                "expression": f"window.__codeburnBar && window.__codeburnBar.update({payload_str}); true",
                                "returnByValue": True,
                            },
                        )
                        sess.last_payload_str = payload_str

                    connected_titles.append(title)
                except Exception as exc:
                    last_err = str(exc)
                    dead = self._sessions.pop(ws_url, None)
                    if dead is not None:
                        dead.close()

            if connected_titles:
                self.status = {
                    "connected": True,
                    "port": port,
                    "target_title": " · ".join(connected_titles[:3]),
                    "error": "",
                    "last_push_at": int(time.time()),
                }
            else:
                self.status = {
                    "connected": False,
                    "port": port,
                    "target_title": "",
                    "error": f"CDP 连接异常: {last_err}",
                    "last_push_at": self.status.get("last_push_at", 0),
                }
            return user_action

    def teardown(self) -> None:
        with self._lock:
            for sess in list(self._sessions.values()):
                try:
                    if sess.script_id:
                        sess.call("Page.removeScriptToEvaluateOnNewDocument", {"identifier": sess.script_id})
                    sess.call("Runtime.evaluate", {"expression": "window.__codeburnBar && window.__codeburnBar.destroy(); true", "returnByValue": True})
                except Exception:
                    pass
                sess.close()
            self._sessions.clear()
