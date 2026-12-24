"""Bridge Streamable HTTP MCP to Peekaboo's stdio MCP server.

Peekaboo 4.11.1's built-in HTTP transport rejects the standard MCP
initialize handshake. `peekaboo mcp --allow-foreground` speaks stdio
MCP, so this process accepts Streamable HTTP on loopback and forwards
JSON-RPC to a child Peekaboo process per session.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import queue
import signal
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

LISTEN_HOST = os.environ.get("PEEKABOO_MCP_HTTP_HOST", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("PEEKABOO_MCP_HTTP_PORT", "8767"))
# Peekaboo cancels a tool call at 120s; leave a little room for the reply.
RESPONSE_TIMEOUT_SECONDS = 130
IDLE_TIMEOUT_SECONDS = 30 * 60
MAX_SESSIONS = 16
REAP_INTERVAL_SECONDS = 30
MCP_PATH = "/mcp"


def token_path() -> Path:
    override = os.environ.get("PEEKABOO_MCP_TOKEN_FILE")
    if override:
        return Path(override)
    home = os.environ.get("HOME", str(Path.home()))
    return Path(home) / ".peekaboo" / "mcp-http-token"


def peekaboo_command() -> list[str]:
    override = os.environ.get("PEEKABOO_MCP_COMMAND")
    if override:
        return override.split()
    binary = os.environ.get(
        "PEEKABOO_BIN", "/opt/homebrew/bin/peekaboo"
    )
    command = [binary, "mcp", "--allow-foreground"]
    # peekaboo mcp 4.11.1 ignores PEEKABOO_BRIDGE_SOCKET and only
    # attaches to Peekaboo.app when given --bridge-socket <path>.
    bridge_socket = os.environ.get("PEEKABOO_BRIDGE_SOCKET")
    if bridge_socket:
        command.extend(["--bridge-socket", bridge_socket])
    return command


def load_token() -> str:
    path = token_path()
    token = path.read_text(encoding="utf-8").strip()
    if not token:
        raise SystemExit(f"empty MCP token file: {path}")
    return token


def tokens_match(provided: str, expected: str) -> bool:
    left = hashlib.sha256(provided.encode("utf-8")).digest()
    right = hashlib.sha256(expected.encode("utf-8")).digest()
    return hmac.compare_digest(left, right)


def log(message: str) -> None:
    sys.stderr.write(message + "\n")
    sys.stderr.flush()


class Session:
    def __init__(self, session_id: str) -> None:
        self.session_id = session_id
        self.lock = threading.Lock()
        self.last_used = time.monotonic()
        self.closed = False
        self._lines: queue.Queue[str | None] = queue.Queue()
        self.proc = subprocess.Popen(
            peekaboo_command(),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._stdout_thread = threading.Thread(
            target=self._read_stdout, daemon=True
        )
        self._stderr_thread = threading.Thread(
            target=self._read_stderr, daemon=True
        )
        self._stdout_thread.start()
        self._stderr_thread.start()

    def touch(self) -> None:
        self.last_used = time.monotonic()

    def idle_for(self) -> float:
        return time.monotonic() - self.last_used

    def alive(self) -> bool:
        return not self.closed and self.proc.poll() is None

    def write_message(self, message: dict[str, Any]) -> None:
        if self.proc.stdin is None:
            raise RuntimeError("peekaboo stdin is closed")
        line = json.dumps(message, separators=(",", ":"))
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()

    def read_response(self, request_id: Any) -> dict[str, Any]:
        deadline = time.monotonic() + RESPONSE_TIMEOUT_SECONDS
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("timed out waiting for MCP response")
            try:
                line = self._lines.get(timeout=remaining)
            except queue.Empty as exc:
                raise TimeoutError(
                    "timed out waiting for MCP response"
                ) from exc
            if line is None:
                raise RuntimeError("peekaboo MCP process exited")
            text = line.strip()
            if not text:
                continue
            try:
                payload = json.loads(text)
            except json.JSONDecodeError:
                log(f"ignoring non-JSON stdout from peekaboo: {text}")
                continue
            if isinstance(payload, dict) and payload.get("id") == request_id:
                return payload
            # Ignore server notifications and unmatched responses.

    def close(self) -> None:
        if self.closed:
            return
        self.closed = True
        proc = self.proc
        try:
            if proc.stdin is not None:
                proc.stdin.close()
        except OSError:
            pass
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
        for stream in (proc.stdout, proc.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError:
                    pass

    def _read_stdout(self) -> None:
        stdout = self.proc.stdout
        if stdout is None:
            self._lines.put(None)
            return
        try:
            for line in stdout:
                self._lines.put(line)
        finally:
            self._lines.put(None)

    def _read_stderr(self) -> None:
        stderr = self.proc.stderr
        if stderr is None:
            return
        try:
            for line in stderr:
                sys.stderr.write(line)
                sys.stderr.flush()
        except OSError:
            return


class SessionManager:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._sessions: dict[str, Session] = {}
        self._stop = threading.Event()
        self._reaper = threading.Thread(
            target=self._reap_loop, daemon=True
        )
        self._reaper.start()

    def create(self) -> Session:
        with self._lock:
            self._reap_locked()
            self._evict_if_needed_locked()
            session_id = str(uuid.uuid4())
            session = Session(session_id)
            self._sessions[session_id] = session
            return session

    def get(self, session_id: str) -> Session | None:
        with self._lock:
            self._reap_locked()
            session = self._sessions.get(session_id)
            if session is None:
                return None
            if not session.alive():
                self._drop_locked(session_id)
                return None
            return session

    def drop(self, session_id: str) -> bool:
        with self._lock:
            return self._drop_locked(session_id)

    def has_sessions(self) -> bool:
        with self._lock:
            self._reap_locked()
            return bool(self._sessions)

    def close_all(self) -> None:
        self._stop.set()
        with self._lock:
            ids = list(self._sessions)
            for session_id in ids:
                self._drop_locked(session_id)

    def _drop_locked(self, session_id: str) -> bool:
        session = self._sessions.pop(session_id, None)
        if session is None:
            return False
        session.close()
        return True

    def _reap_locked(self) -> None:
        stale = [
            session_id
            for session_id, session in self._sessions.items()
            if (
                not session.alive()
                or session.idle_for() > IDLE_TIMEOUT_SECONDS
            )
        ]
        for session_id in stale:
            self._drop_locked(session_id)

    def _evict_if_needed_locked(self) -> None:
        while len(self._sessions) >= MAX_SESSIONS:
            idle = [
                session
                for session in self._sessions.values()
                if not session.lock.locked()
            ]
            pool = idle or list(self._sessions.values())
            oldest = min(pool, key=lambda item: item.last_used)
            self._drop_locked(oldest.session_id)

    def _reap_loop(self) -> None:
        while not self._stop.wait(REAP_INTERVAL_SECONDS):
            with self._lock:
                self._reap_locked()


MANAGER = SessionManager()
EXPECTED_TOKEN = ""


def parse_messages(body: bytes) -> list[dict[str, Any]] | None:
    try:
        payload = json.loads(body.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None
    if isinstance(payload, dict):
        return [payload]
    if isinstance(payload, list) and payload:
        if all(isinstance(item, dict) for item in payload):
            return payload
    return None


def is_notification(message: dict[str, Any]) -> bool:
    return "id" not in message


def is_initialize(message: dict[str, Any]) -> bool:
    return message.get("method") == "initialize"


class BridgeHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args: Any) -> None:
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def do_GET(self) -> None:
        if not self._begin_mcp():
            return
        self._send(
            405,
            b"",
            extra={"Allow": "POST, DELETE"},
        )

    def do_DELETE(self) -> None:
        if not self._begin_mcp():
            return
        session_id = self.headers.get("Mcp-Session-Id")
        if not session_id:
            self._send(400, b"missing Mcp-Session-Id")
            return
        if MANAGER.drop(session_id):
            self._send(200, b"")
            return
        self._send(404, b"unknown session")

    def do_POST(self) -> None:
        if not self._begin_mcp():
            return
        length = int(self.headers.get("Content-Length", "0") or "0")
        body = self.rfile.read(length) if length else b""
        messages = parse_messages(body)
        if messages is None:
            self._send(400, b"invalid JSON-RPC body")
            return
        try:
            self._handle_messages(messages, batch=isinstance(
                json.loads(body.decode("utf-8")), list
            ))
        except Exception as exc:  # noqa: BLE001
            log(f"MCP POST failed: {exc}")
            self._send(502, b"Peekaboo MCP backend failed")

    def _begin_mcp(self) -> bool:
        path = urlparse(self.path).path
        if path != MCP_PATH:
            self._send(404, b"not found")
            return False
        if not self._authorized():
            self._send(
                401,
                b"unauthorized",
                extra={"WWW-Authenticate": "Bearer"},
            )
            return False
        return True

    def _authorized(self) -> bool:
        header = self.headers.get("Authorization", "")
        prefix = "Bearer "
        if not header.startswith(prefix):
            return False
        provided = header[len(prefix):]
        return tokens_match(provided, EXPECTED_TOKEN)

    def _handle_messages(
        self, messages: list[dict[str, Any]], batch: bool
    ) -> None:
        session_id = self.headers.get("Mcp-Session-Id")
        wants_init = any(is_initialize(message) for message in messages)
        session: Session | None
        created = False

        if wants_init:
            if session_id:
                MANAGER.drop(session_id)
            session = MANAGER.create()
            created = True
        elif session_id:
            session = MANAGER.get(session_id)
            if session is None:
                self._send(404, b"unknown session")
                return
        elif not MANAGER.has_sessions():
            session = MANAGER.create()
            created = True
        else:
            self._send(400, b"missing Mcp-Session-Id")
            return

        try:
            with session.lock:
                session.touch()
                if not session.alive():
                    MANAGER.drop(session.session_id)
                    self._send(502, b"Peekaboo MCP backend failed")
                    return
                responses: list[dict[str, Any]] = []
                for message in messages:
                    if is_notification(message):
                        session.write_message(message)
                        continue
                    session.write_message(message)
                    responses.append(
                        session.read_response(message.get("id"))
                    )
                session.touch()
        except Exception:
            if created:
                MANAGER.drop(session.session_id)
            raise

        headers = {"Mcp-Session-Id": session.session_id}
        if not responses:
            self._send(202, b"", extra=headers)
            return
        if batch:
            payload = json.dumps(responses).encode("utf-8")
        else:
            payload = json.dumps(responses[0]).encode("utf-8")
        self._send(
            200,
            payload,
            extra=headers,
            content_type="application/json",
        )

    def _send(
        self,
        status: int,
        body: bytes,
        extra: dict[str, str] | None = None,
        content_type: str | None = None,
    ) -> None:
        self.send_response(status)
        if content_type is not None:
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if extra:
            for key, value in extra.items():
                self.send_header(key, value)
        self.end_headers()
        if body:
            self.wfile.write(body)


class BridgeHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


def main() -> None:
    global EXPECTED_TOKEN
    EXPECTED_TOKEN = load_token()
    server = BridgeHTTPServer((LISTEN_HOST, LISTEN_PORT), BridgeHandler)

    def shutdown(_signum: int, _frame: Any) -> None:
        MANAGER.close_all()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)
    log(
        "peekaboo MCP HTTP bridge listening on "
        f"{LISTEN_HOST}:{LISTEN_PORT}"
    )
    try:
        server.serve_forever()
    finally:
        MANAGER.close_all()
        server.server_close()


if __name__ == "__main__":
    main()
