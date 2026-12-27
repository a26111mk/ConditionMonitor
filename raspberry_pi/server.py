#!/usr/bin/env python3
from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
import hmac
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import logging
from pathlib import Path
import signal
import sys
import threading
import time
from typing import Any, Optional

from display import (
    DisplayInterface,
    DisplayUnavailableError,
    FramebufferDisplay,
    MockDisplay,
    NameTagPayloadModel,
    NameTagRenderer,
)
from display.name_tag_renderer import PayloadValidationError, compute_staleness_info
from touch import EvdevTouchListener, MockTouchInput, TouchAction, TouchEvent, TouchInterface


PLACEHOLDER_TOKEN = "CHANGE_ME_GENERATE_RANDOM_TOKEN"

logger = logging.getLogger("conditionmonitor.nametag")


@dataclass(frozen=True)
class ServerConfig:
    host: str = "0.0.0.0"
    port: int = 5001
    auth_token: str = ""
    allow_lan_only: bool = True
    max_payload_bytes: int = 16384
    stale_threshold_seconds: int = 3600
    display_backend: str = "auto"
    framebuffer_device: str = "/dev/fb0"
    width: int = 320
    height: int = 480
    rotation: int = 90
    mock_output_path: Optional[str] = "/tmp/conditionmonitor_nametag_preview.png"
    font_path: Optional[str] = None
    touch_enabled: bool = True
    touch_device_path: Optional[str] = None
    touch_debounce_seconds: float = 0.5

    @classmethod
    def from_file(cls, path: str | Path) -> "ServerConfig":
        raw = json.loads(Path(path).read_text(encoding="utf-8"))
        display = raw.get("display") or {}
        touch = raw.get("touch") or {}
        return cls(
            host=str(raw.get("host", "0.0.0.0")),
            port=int(raw.get("port", 5001)),
            auth_token=str(raw.get("auth_token", "")),
            allow_lan_only=bool(raw.get("allow_lan_only", True)),
            max_payload_bytes=int(raw.get("max_payload_bytes", 16384)),
            stale_threshold_seconds=int(raw.get("stale_threshold_seconds", 3600)),
            display_backend=str(display.get("backend", "auto")),
            framebuffer_device=str(display.get("framebuffer_device", "/dev/fb0")),
            width=int(display.get("width", 320)),
            height=int(display.get("height", 480)),
            rotation=int(display.get("rotation", 90)),
            mock_output_path=display.get("mock_output_path", "/tmp/conditionmonitor_nametag_preview.png"),
            font_path=display.get("font_path"),
            touch_enabled=bool(touch.get("enabled", True)),
            touch_device_path=touch.get("device_path"),
            touch_debounce_seconds=float(touch.get("debounce_seconds", 0.5)),
        )


def is_lan_ip(ip_str: str) -> bool:
    """Return True only for loopback, RFC1918 private, or link-local LAN addresses."""
    try:
        addr = ipaddress.ip_address(ip_str.split("%")[0])
        if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped is not None:
            addr = addr.ipv4_mapped
        return addr.is_private or addr.is_loopback or addr.is_link_local
    except ValueError:
        return False


class NameTagController:
    """Thread-safe coordinator between HTTP receiver, Touch input, Renderer, and Display."""

    def __init__(
        self,
        config: ServerConfig,
        display: DisplayInterface,
        renderer: NameTagRenderer,
        touch: Optional[TouchInterface] = None,
    ) -> None:
        self.config = config
        self.display = display
        self.renderer = renderer
        self.touch = touch
        self._lock = threading.RLock()
        self.last_payload: Optional[NameTagPayloadModel] = None
        self.last_received_at: Optional[datetime] = None
        self.local_override_mode: Optional[str] = None
        self.touch_event_count: int = 0
        self._last_stale_state: Optional[bool] = None
        self._status_overlay_text: Optional[str] = None

    @property
    def active_display_mode(self) -> Optional[str]:
        with self._lock:
            if self.last_payload is None:
                return None
            return self.local_override_mode or self.last_payload.mode

    def render_initial(self) -> None:
        with self._lock:
            image = self.renderer.render_waiting(
                port=self.config.port,
                connection_status_text="LAN待機中",
            )
            self.display.show_image(image)

    def apply_payload(
        self,
        payload: NameTagPayloadModel,
        received_at: Optional[datetime] = None,
    ) -> dict[str, Any]:
        ts = received_at or datetime.now(timezone.utc)
        with self._lock:
            # Render and flush to display before committing state so a failed display
            # update never corrupts internal state with unrendered payload data.
            image, is_stale = self._render_image_for_state(
                payload=payload,
                local_override_mode=None,
                status_overlay_text=None,
                now=ts,
            )
            self.display.show_image(image)
            self.last_payload = payload
            self.last_received_at = ts
            self.local_override_mode = None
            self._status_overlay_text = None
            self._last_stale_state = is_stale
            return self.get_status_dict(now=ts)

    def handle_touch_event(
        self,
        event: TouchEvent,
        now: Optional[datetime] = None,
    ) -> dict[str, Any]:
        current = now or datetime.now(timezone.utc)
        with self._lock:
            if self.last_payload is None:
                self.render_initial()
                self.touch_event_count += 1
                return self.get_status_dict(now=current)

            next_override = self.local_override_mode
            next_overlay = self._status_overlay_text
            next_touch_count = self.touch_event_count + 1

            if event.action == TouchAction.TOGGLE_MODE:
                current_mode = self.local_override_mode or self.last_payload.mode
                next_mode = "casual" if current_mode == "business" else "business"
                # Temporary local override only; never modifies iPhone saved mode.
                next_override = None if next_mode == self.last_payload.mode else next_mode
                next_overlay = None
            elif event.action == TouchAction.SHOW_STATUS:
                if self._status_overlay_text is not None:
                    next_overlay = None
                else:
                    mode_text = (self.local_override_mode or self.last_payload.mode).upper()
                    iphone_text = self.last_payload.mode.upper()
                    rx_local = (self.last_received_at or current).astimezone().strftime("%H:%M:%S")
                    next_overlay = (
                        f"表示: {mode_text} (iPhone: {iphone_text}) / 受信: {rx_local} / タッチ回数: {next_touch_count}"
                    )
            elif event.action == TouchAction.REDRAW:
                pass

            image, is_stale = self._render_image_for_state(
                payload=self.last_payload,
                local_override_mode=next_override,
                status_overlay_text=next_overlay,
                now=current,
            )
            self.display.show_image(image)
            self.touch_event_count = next_touch_count
            self.local_override_mode = next_override
            self._status_overlay_text = next_overlay
            self._last_stale_state = is_stale
            return self.get_status_dict(now=current)

    def refresh_staleness_if_needed(self, now: Optional[datetime] = None) -> bool:
        current = now or datetime.now(timezone.utc)
        with self._lock:
            if self.last_payload is None:
                return False
            is_stale, _ = compute_staleness_info(
                self.last_payload.updated_at,
                now=current,
                stale_threshold_seconds=self.config.stale_threshold_seconds,
            )
            if is_stale != self._last_stale_state:
                image, rendered_stale = self._render_image_for_state(
                    payload=self.last_payload,
                    local_override_mode=self.local_override_mode,
                    status_overlay_text=self._status_overlay_text,
                    now=current,
                )
                self.display.show_image(image)
                self._last_stale_state = rendered_stale
                return True
            return False

    def _render_image_for_state(
        self,
        *,
        payload: NameTagPayloadModel,
        local_override_mode: Optional[str],
        status_overlay_text: Optional[str],
        now: datetime,
    ) -> tuple[Any, bool]:
        effective_mode = local_override_mode or payload.mode
        effective_payload = payload.with_display_mode(effective_mode)
        is_stale, _ = compute_staleness_info(
            effective_payload.updated_at,
            now=now,
            stale_threshold_seconds=self.config.stale_threshold_seconds,
        )
        conn_text = "更新待ち（古い情報）" if is_stale else "LAN接続中"
        image = self.renderer.render(
            effective_payload,
            now=now,
            connection_status_text=conn_text,
            connection_lost=False,
            local_mode_override=local_override_mode is not None,
            iphone_mode=payload.mode,
            status_overlay_text=status_overlay_text,
        )
        return image, is_stale

    def get_status_dict(self, now: Optional[datetime] = None) -> dict[str, Any]:
        current = now or datetime.now(timezone.utc)
        with self._lock:
            has_payload = self.last_payload is not None
            is_stale = False
            if self.last_payload is not None:
                is_stale, _ = compute_staleness_info(
                    self.last_payload.updated_at,
                    now=current,
                    stale_threshold_seconds=self.config.stale_threshold_seconds,
                )
            return {
                "status": "ok",
                "hasPayload": has_payload,
                "iphoneMode": self.last_payload.mode if self.last_payload else None,
                "activeDisplayMode": self.active_display_mode,
                "localModeOverride": self.local_override_mode is not None,
                "updatedAt": self.last_payload.updated_at.isoformat() if self.last_payload else None,
                "lastReceivedAt": self.last_received_at.isoformat() if self.last_received_at else None,
                "isStale": is_stale,
                "displayBackend": self.display.backend_name,
                "rotation": self.display.rotation,
                "touchAvailable": bool(self.touch and self.touch.is_available),
                "touchStatus": self.touch.status_description if self.touch else "無効",
                "touchEventCount": self.touch_event_count,
            }


class NameTagHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        server_address: tuple[str, int],
        controller: NameTagController,
        config: ServerConfig,
    ) -> None:
        self.controller = controller
        self.config = config
        super().__init__(server_address, NameTagRequestHandler)


class NameTagRequestHandler(BaseHTTPRequestHandler):
    server: NameTagHTTPServer  # type: ignore[assignment]
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: Any) -> None:
        # Suppress BaseHTTPRequestHandler's default stderr logging to guarantee no tokens/PII leak.
        return

    def _send_json(self, status: HTTPStatus, body: dict[str, Any]) -> None:
        encoded = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(int(status))
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(encoded)

    def _check_lan_and_auth(self) -> bool:
        client_ip = self.client_address[0]
        if self.server.config.allow_lan_only and not is_lan_ip(client_ip):
            logger.warning("Rejected non-LAN request status=403")
            self._send_json(HTTPStatus.FORBIDDEN, {"error": "LAN access only"})
            return False

        expected_token = self.server.config.auth_token
        if not expected_token or expected_token == PLACEHOLDER_TOKEN:
            logger.error("Server auth_token is unconfigured; rejecting request status=503")
            self._send_json(
                HTTPStatus.SERVICE_UNAVAILABLE,
                {"error": "Server auth_token is not configured"},
            )
            return False

        provided_token = _extract_auth_token(self.headers)
        if not provided_token or not hmac.compare_digest(provided_token, expected_token):
            logger.info("HTTP %s %s -> 401 Unauthorized", self.command, self.path)
            self._send_json(HTTPStatus.UNAUTHORIZED, {"error": "Unauthorized"})
            return False

        return True

    def do_GET(self) -> None:
        if not self._check_lan_and_auth():
            return

        path = self.path.split("?", 1)[0]
        if path == "/health":
            status_info = self.server.controller.get_status_dict()
            logger.info("HTTP GET /health -> 200")
            self._send_json(
                HTTPStatus.OK,
                {
                    "status": "ok",
                    "service": "conditionmonitor-nametag",
                    "displayBackend": status_info["displayBackend"],
                    "touchAvailable": status_info["touchAvailable"],
                    "activeDisplayMode": status_info["activeDisplayMode"],
                },
            )
            return

        if path == "/api/status":
            logger.info("HTTP GET /api/status -> 200")
            self._send_json(HTTPStatus.OK, self.server.controller.get_status_dict())
            return

        logger.info("HTTP GET %s -> 404", path)
        self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})

    def do_POST(self) -> None:
        if not self._check_lan_and_auth():
            return

        path = self.path.split("?", 1)[0]
        if path != "/api/nametag":
            logger.info("HTTP POST %s -> 404", path)
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "Not found"})
            return

        max_bytes = self.server.config.max_payload_bytes
        content_length_header = self.headers.get("Content-Length")
        if content_length_header is None:
            self._send_json(HTTPStatus.LENGTH_REQUIRED, {"error": "Content-Length header is required"})
            return
        try:
            content_length = int(content_length_header)
        except ValueError:
            self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Invalid Content-Length header"})
            return
        if content_length <= 0:
            self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Empty request body"})
            return
        if content_length > max_bytes:
            logger.warning("HTTP POST /api/nametag -> 413 payload_too_large bytes=%d", content_length)
            self._send_json(
                HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                {"error": f"Payload exceeds limit ({max_bytes} bytes)"},
            )
            return

        content_type = (self.headers.get("Content-Type") or "").split(";", 1)[0].strip().lower()
        if content_type and content_type != "application/json":
            self._send_json(HTTPStatus.UNSUPPORTED_MEDIA_TYPE, {"error": "Expected application/json"})
            return

        raw_body = self.rfile.read(content_length)
        if len(raw_body) > max_bytes:
            self._send_json(
                HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                {"error": f"Payload exceeds limit ({max_bytes} bytes)"},
            )
            return

        try:
            parsed = json.loads(raw_body.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            logger.info("HTTP POST /api/nametag -> 400 invalid_json")
            self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Invalid JSON body"})
            return

        try:
            payload = NameTagPayloadModel.from_dict(parsed)
        except PayloadValidationError as exc:
            logger.info("HTTP POST /api/nametag -> 400 validation_error")
            self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            return

        try:
            status_dict = self.server.controller.apply_payload(payload)
        except Exception:
            logger.exception("Failed to render or display payload")
            self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": "Display update failed"})
            return

        logger.info("HTTP POST /api/nametag -> 200 mode=%s", payload.mode)
        self._send_json(
            HTTPStatus.OK,
            {
                "status": "ok",
                "mode": status_dict["activeDisplayMode"],
                "receivedAt": status_dict["lastReceivedAt"],
                "rendered": True,
            },
        )


def _extract_auth_token(headers: Any) -> Optional[str]:
    auth_header = headers.get("Authorization")
    if auth_header:
        parts = auth_header.split(" ", 1)
        if len(parts) == 2 and parts[0].lower() == "bearer":
            return parts[1].strip()
    x_token = headers.get("X-Auth-Token")
    if x_token:
        return x_token.strip()
    return None


def create_display(config: ServerConfig) -> DisplayInterface:
    backend = config.display_backend.lower()
    if backend == "mock":
        return MockDisplay(
            width=config.width,
            height=config.height,
            rotation=config.rotation,
            output_path=config.mock_output_path,
        )
    if backend == "framebuffer":
        return FramebufferDisplay(
            device_path=config.framebuffer_device,
            width=config.width,
            height=config.height,
            rotation=config.rotation,
        )
    if backend == "auto":
        try:
            return FramebufferDisplay(
                device_path=config.framebuffer_device,
                width=config.width,
                height=config.height,
                rotation=config.rotation,
            )
        except DisplayUnavailableError as exc:
            logger.warning("Framebuffer unavailable (%s); falling back to MockDisplay.", exc)
            return MockDisplay(
                width=config.width,
                height=config.height,
                rotation=config.rotation,
                output_path=config.mock_output_path,
            )
    raise ValueError(f"Unsupported display backend: {config.display_backend}")


def create_touch(config: ServerConfig) -> Optional[TouchInterface]:
    if not config.touch_enabled:
        return None
    listener = EvdevTouchListener(
        device_path=config.touch_device_path,
        debounce_seconds=config.touch_debounce_seconds,
        screen_height=config.height,
    )
    if not listener.is_available:
        logger.info("Touch input not active: %s", listener.status_description)
    return listener


class NameTagServerApp:
    """Lifecycle wrapper owning HTTP server, display, touch listener, and staleness timer."""

    def __init__(
        self,
        config: ServerConfig,
        display: Optional[DisplayInterface] = None,
        touch: Optional[TouchInterface] = None,
    ) -> None:
        self.config = config
        self.display = display or create_display(config)
        self.renderer = NameTagRenderer(
            width=self.display.width,
            height=self.display.height,
            rotation=self.display.rotation,
            font_path=config.font_path,
            stale_threshold_seconds=config.stale_threshold_seconds,
        )
        self.touch = touch if touch is not None else create_touch(config)
        self.controller = NameTagController(
            config=config,
            display=self.display,
            renderer=self.renderer,
            touch=self.touch,
        )
        self.http_server = NameTagHTTPServer(
            (config.host, config.port),
            controller=self.controller,
            config=config,
        )
        self._stop_event = threading.Event()
        self._staleness_thread: Optional[threading.Thread] = None

    @property
    def server_port(self) -> int:
        return int(self.http_server.server_address[1])

    def start(self, render_initial: bool = True) -> None:
        if render_initial:
            self.controller.render_initial()

        if self.touch is not None:
            started = self.touch.start(self.controller.handle_touch_event)
            logger.info("Touch listener started=%s status=%s", started, self.touch.status_description)

        self._stop_event.clear()
        self._staleness_thread = threading.Thread(
            target=self._staleness_loop,
            name="nametag-staleness-watcher",
            daemon=True,
        )
        self._staleness_thread.start()

    def _staleness_loop(self) -> None:
        while not self._stop_event.wait(timeout=30.0):
            try:
                self.controller.refresh_staleness_if_needed()
            except Exception:
                logger.exception("Error while refreshing staleness banner")

    def serve_forever(self) -> None:
        self.start(render_initial=True)
        logger.info(
            "ConditionMonitor NameTag server listening on %s:%d (backend=%s)",
            self.config.host,
            self.server_port,
            self.display.backend_name,
        )
        try:
            self.http_server.serve_forever(poll_interval=0.5)
        finally:
            self.stop()

    def stop(self) -> None:
        self._stop_event.set()
        if self.touch is not None:
            self.touch.stop()
        self.http_server.shutdown()
        self.http_server.server_close()
        self.display.close()


def main(argv: Optional[list[str]] = None) -> int:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )

    parser = argparse.ArgumentParser(description="ConditionMonitor Raspberry Pi NameTag Server")
    parser.add_argument(
        "--config",
        default=str(Path(__file__).with_name("config.json")),
        help="Path to JSON configuration file (default: raspberry_pi/config.json)",
    )
    args = parser.parse_args(argv)

    config_path = Path(args.config)
    if not config_path.exists():
        print(
            f"Config file not found: {config_path}\n"
            "Copy config.example.json to config.json and set a strong random auth_token.",
            file=sys.stderr,
        )
        return 2

    config = ServerConfig.from_file(config_path)
    if not config.auth_token or config.auth_token == PLACEHOLDER_TOKEN:
        print(
            "Refusing to start with empty or placeholder auth_token in config.json.\n"
            "Generate a random token (e.g. `openssl rand -hex 24`) and set auth_token.",
            file=sys.stderr,
        )
        return 2

    app = NameTagServerApp(config=config)

    def _handle_signal(_signum: int, _frame: Any) -> None:
        threading.Thread(target=app.stop, daemon=True).start()

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    app.serve_forever()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
