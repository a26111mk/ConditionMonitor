from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from enum import Enum
import glob
import threading
import time
from typing import Callable, Optional


class TouchAction(str, Enum):
    TOGGLE_MODE = "toggle_mode"
    SHOW_STATUS = "show_status"
    REDRAW = "redraw"


@dataclass(frozen=True)
class TouchEvent:
    action: TouchAction
    x: Optional[int] = None
    y: Optional[int] = None
    timestamp: float = 0.0


class TouchInterface(ABC):
    """Abstract touch input interface (XPT2046/evdev on Pi or MockTouchInput in tests)."""

    @property
    @abstractmethod
    def is_available(self) -> bool:
        """True if physical or simulated touch input is ready."""

    @property
    @abstractmethod
    def status_description(self) -> str:
        """Human-readable status (never pretends hardware is active when missing)."""

    @abstractmethod
    def start(self, callback: Callable[[TouchEvent], None]) -> bool:
        """Begin delivering TouchEvent callbacks. Returns True if active."""

    @abstractmethod
    def stop(self) -> None:
        """Stop listening for touch events."""


class MockTouchInput(TouchInterface):
    """Deterministic touch input implementation for unit tests."""

    def __init__(self, available: bool = True) -> None:
        self._available = available
        self._callback: Optional[Callable[[TouchEvent], None]] = None
        self._running = False

    @property
    def is_available(self) -> bool:
        return self._available

    @property
    def status_description(self) -> str:
        return "mock touch ready" if self._available else "mock touch disabled"

    def start(self, callback: Callable[[TouchEvent], None]) -> bool:
        if not self._available:
            return False
        self._callback = callback
        self._running = True
        return True

    def stop(self) -> None:
        self._running = False
        self._callback = None

    def trigger(self, action: TouchAction, x: Optional[int] = None, y: Optional[int] = None) -> None:
        if self._running and self._callback is not None:
            self._callback(TouchEvent(action=action, x=x, y=y, timestamp=time.monotonic()))


class EvdevTouchListener(TouchInterface):
    """
    Linux evdev listener for XPT2046 / ADS7846 touchscreens.

    If `evdev` is not installed or no touchscreen `/dev/input/event*` is detected,
    `start()` cleanly reports unavailable without modifying OS drivers or crashing.
    """

    KEYWORDS = ("xpt2046", "ads7846", "touch", "waveshare", "goodix")

    def __init__(
        self,
        device_path: Optional[str] = None,
        debounce_seconds: float = 0.5,
        screen_height: int = 480,
    ) -> None:
        self.configured_device_path = device_path
        self.debounce_seconds = debounce_seconds
        self.screen_height = screen_height
        self._resolved_device_path: Optional[str] = None
        self._status = "未初期化"
        self._available = False
        self._stop_event = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._last_trigger_ts = 0.0

        self._probe()

    def _probe(self) -> None:
        try:
            import evdev  # type: ignore
        except ImportError:
            self._available = False
            self._status = "未利用（python3-evdev 未インストール）"
            return

        candidates = (
            [self.configured_device_path]
            if self.configured_device_path
            else sorted(glob.glob("/dev/input/event*"))
        )
        for path in candidates:
            if not path:
                continue
            try:
                dev = evdev.InputDevice(path)
                name_lower = (dev.name or "").lower()
                caps = dev.capabilities()
                has_abs = evdev.ecodes.EV_ABS in caps
                has_key = evdev.ecodes.EV_KEY in caps
                if any(kw in name_lower for kw in self.KEYWORDS) or (has_abs and has_key):
                    self._resolved_device_path = path
                    self._available = True
                    self._status = f"認識済み ({dev.name} @ {path})"
                    return
            except OSError:
                continue

        self._available = False
        self._status = "未検出（/dev/input/event* にタッチデバイスなし）"

    @property
    def is_available(self) -> bool:
        return self._available

    @property
    def status_description(self) -> str:
        return self._status

    def start(self, callback: Callable[[TouchEvent], None]) -> bool:
        if not self._available or not self._resolved_device_path:
            return False
        if self._thread and self._thread.is_alive():
            return True

        self._stop_event.clear()
        self._thread = threading.Thread(
            target=self._listen_loop,
            args=(self._resolved_device_path, callback),
            name="xpt2046-touch-listener",
            daemon=True,
        )
        self._thread.start()
        return True

    def stop(self) -> None:
        self._stop_event.set()
        if self._thread and self._thread.is_alive():
            self._thread.join(timeout=1.5)
        self._thread = None

    def _listen_loop(self, device_path: str, callback: Callable[[TouchEvent], None]) -> None:
        try:
            import evdev  # type: ignore

            dev = evdev.InputDevice(device_path)
            last_x: Optional[int] = None
            last_y: Optional[int] = None
            max_y = 4095
            try:
                abs_info = dev.absinfo(evdev.ecodes.ABS_Y)
                if abs_info and abs_info.max > 0:
                    max_y = abs_info.max
            except Exception:
                pass

            for event in dev.read_loop():
                if self._stop_event.is_set():
                    break
                if event.type == evdev.ecodes.EV_ABS:
                    if event.code == evdev.ecodes.ABS_X:
                        last_x = event.value
                    elif event.code == evdev.ecodes.ABS_Y:
                        last_y = event.value
                elif event.type == evdev.ecodes.EV_KEY and event.code == evdev.ecodes.BTN_TOUCH:
                    # Trigger on touch release (value == 0) with debounce.
                    if event.value == 0:
                        now = time.monotonic()
                        if now - self._last_trigger_ts < self.debounce_seconds:
                            continue
                        self._last_trigger_ts = now

                        # Lower 20% shows status overlay; upper 80% toggles local display mode.
                        if last_y is not None and last_y > int(max_y * 0.8):
                            action = TouchAction.SHOW_STATUS
                        else:
                            action = TouchAction.TOGGLE_MODE
                        callback(TouchEvent(action=action, x=last_x, y=last_y, timestamp=now))
        except Exception as exc:
            self._available = False
            self._status = f"停止 ({exc})"
