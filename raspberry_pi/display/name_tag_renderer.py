from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional
from PIL import Image, ImageDraw, ImageFont


VALID_MODES = ("business", "casual")

LOGICAL_WIDTH = 480
LOGICAL_HEIGHT = 320

DEFAULT_FONT_CANDIDATES = (
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/truetype/noto/NotoSansJP-Regular.ttf",
    "/usr/share/fonts/truetype/fonts-japanese-gothic.ttf",
    "/usr/share/fonts/opentype/ipafont-gothic/ipag.ttf",
    "/usr/share/fonts/truetype/vlgothic/VL-Gothic-Regular.ttf",
    "/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf",
    "/System/Library/Fonts/ヒラギノ角ゴシック W4.ttc",
    "/System/Library/Fonts/Hiragino Sans GB.ttc",
    "/Library/Fonts/Arial Unicode.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
)

ASCII_FALLBACK_FONT_CANDIDATES = (
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/truetype/piboto/Piboto-Regular.ttf",
    "/usr/share/fonts/truetype/liberation2/LiberationSans-Regular.ttf",
    "/usr/share/fonts/truetype/freefont/FreeSans.ttf",
    "/System/Library/Fonts/Helvetica.ttc",
    "/Library/Fonts/Arial Unicode.ttf",
)


class PayloadValidationError(ValueError):
    """Raised when an incoming NameTag JSON payload fails validation."""


@dataclass(frozen=True)
class NameTagPayloadModel:
    mode: str
    name: str
    company: Optional[str]
    department: Optional[str]
    role: Optional[str]
    fatigue_score: Optional[int]
    fatigue_level: Optional[str]
    sleepiness_score: Optional[int]
    sleepiness_level: Optional[str]
    message: Optional[str]
    updated_at: datetime

    @property
    def affiliation_lines(self) -> list[str]:
        return [item for item in (self.company, self.department, self.role) if item]

    @classmethod
    def from_dict(cls, data: Any) -> "NameTagPayloadModel":
        if not isinstance(data, dict):
            raise PayloadValidationError("JSON root must be an object.")

        mode_raw = data.get("mode")
        if not isinstance(mode_raw, str) or mode_raw not in VALID_MODES:
            raise PayloadValidationError("Invalid or unsupported 'mode'; expected 'business' or 'casual'.")

        name_raw = data.get("name")
        if not isinstance(name_raw, str):
            raise PayloadValidationError("'name' must be a string.")
        name = name_raw.strip()
        if len(name) > 120:
            raise PayloadValidationError("'name' exceeds maximum length.")

        company = _parse_optional_string(data.get("company"), "company", max_len=120)
        department = _parse_optional_string(data.get("department"), "department", max_len=120)
        role = _parse_optional_string(data.get("role"), "role", max_len=120)

        updated_at_raw = data.get("updatedAt")
        if not isinstance(updated_at_raw, str) or not updated_at_raw.strip():
            raise PayloadValidationError("'updatedAt' must be an ISO-8601 timestamp string.")
        updated_at = _parse_iso8601(updated_at_raw)

        if mode_raw == "casual":
            # Enforce privacy contract: CASUAL mode must NEVER include health scores/levels.
            for forbidden_key in ("fatigueScore", "fatigueLevel", "sleepinessScore", "sleepinessLevel"):
                if data.get(forbidden_key) is not None:
                    raise PayloadValidationError(
                        f"Health metric '{forbidden_key}' must not be sent in 'casual' mode."
                    )

            message = _parse_optional_string(data.get("message"), "message", max_len=240)
            if not message:
                raise PayloadValidationError("'message' is required in 'casual' mode.")

            return cls(
                mode="casual",
                name=name,
                company=company,
                department=department,
                role=role,
                fatigue_score=None,
                fatigue_level=None,
                sleepiness_score=None,
                sleepiness_level=None,
                message=message,
                updated_at=updated_at,
            )

        # BUSINESS mode
        fatigue_score = _parse_optional_score(data.get("fatigueScore"), "fatigueScore")
        fatigue_level = _parse_optional_string(data.get("fatigueLevel"), "fatigueLevel", max_len=40)
        sleepiness_score = _parse_optional_score(data.get("sleepinessScore"), "sleepinessScore")
        sleepiness_level = _parse_optional_string(data.get("sleepinessLevel"), "sleepinessLevel", max_len=40)
        message = _parse_optional_string(data.get("message"), "message", max_len=240)

        return cls(
            mode="business",
            name=name,
            company=company,
            department=department,
            role=role,
            fatigue_score=fatigue_score,
            fatigue_level=fatigue_level,
            sleepiness_score=sleepiness_score,
            sleepiness_level=sleepiness_level,
            message=message,
            updated_at=updated_at,
        )

    def with_display_mode(self, display_mode: str) -> "NameTagPayloadModel":
        if display_mode not in VALID_MODES:
            raise PayloadValidationError(f"Unsupported mode: {display_mode}")
        if display_mode == self.mode:
            return self
        if display_mode == "casual":
            # Switching locally to CASUAL strips all health numbers from display model.
            return NameTagPayloadModel(
                mode="casual",
                name=self.name,
                company=self.company,
                department=self.department,
                role=self.role,
                fatigue_score=None,
                fatigue_level=None,
                sleepiness_score=None,
                sleepiness_level=None,
                message=self.message or "現在 CASUAL 表示中（健康数値は非表示）",
                updated_at=self.updated_at,
            )
        # Switching locally from CASUAL to BUSINESS never invents scores; nil remains None ("—").
        return NameTagPayloadModel(
            mode="business",
            name=self.name,
            company=self.company,
            department=self.department,
            role=self.role,
            fatigue_score=self.fatigue_score,
            fatigue_level=self.fatigue_level,
            sleepiness_score=self.sleepiness_score,
            sleepiness_level=self.sleepiness_level,
            message=self.message,
            updated_at=self.updated_at,
        )


def _parse_optional_string(value: Any, field_name: str, max_len: int = 120) -> Optional[str]:
    if value is None:
        return None
    if not isinstance(value, str):
        raise PayloadValidationError(f"'{field_name}' must be a string or null.")
    trimmed = value.strip()
    if not trimmed:
        return None
    if len(trimmed) > max_len:
        raise PayloadValidationError(f"'{field_name}' exceeds maximum length ({max_len}).")
    return trimmed


def _parse_optional_score(value: Any, field_name: str) -> Optional[int]:
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, int):
        raise PayloadValidationError(f"'{field_name}' must be an integer (0-100) or null.")
    if value < 0 or value > 100:
        raise PayloadValidationError(f"'{field_name}' must be within 0..100.")
    return value


def _parse_iso8601(raw: str) -> datetime:
    normalized = raw.strip()
    if normalized.endswith("Z"):
        normalized = normalized[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(normalized)
    except ValueError as exc:
        raise PayloadValidationError(f"Invalid ISO-8601 'updatedAt': {exc}") from exc
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt


def format_score_display(score: Optional[int], level: Optional[str]) -> tuple[str, str]:
    """Never turn None into 0; show '—' for missing scores."""
    if score is None:
        return "—", "評価材料不足・未算出"
    return str(score), (level or "算出済み")


def compute_staleness_info(
    updated_at: datetime,
    now: Optional[datetime] = None,
    stale_threshold_seconds: int = 3600,
    connection_lost: bool = False,
) -> tuple[bool, Optional[str]]:
    current = now or datetime.now(timezone.utc)
    if current.tzinfo is None:
        current = current.replace(tzinfo=timezone.utc)
    target = updated_at if updated_at.tzinfo is not None else updated_at.replace(tzinfo=timezone.utc)
    elapsed_seconds = max(0, int((current - target).total_seconds()))
    is_stale = elapsed_seconds >= stale_threshold_seconds

    if connection_lost and is_stale:
        return True, f"通信断・古い情報（{_format_elapsed(elapsed_seconds)}前更新）"
    if connection_lost:
        return True, "通信断・最終受信時の表示を維持中"
    if is_stale:
        return True, f"古い情報（約{_format_elapsed(elapsed_seconds)}前の更新）"
    return False, None


def _format_elapsed(seconds: int) -> str:
    minutes = max(1, seconds // 60)
    if minutes >= 60:
        hours = minutes // 60
        return f"{hours}時間"
    return f"{minutes}分"


class NameTagRenderer:
    """Renders 480x320 landscape business-card style name tag images via Pillow."""

    def __init__(
        self,
        width: int = LOGICAL_WIDTH,
        height: int = LOGICAL_HEIGHT,
        rotation: int = 90,
        font_path: Optional[str | Path] = None,
        stale_threshold_seconds: int = 3600,
    ) -> None:
        self.physical_width = width
        self.physical_height = height
        self.rotation = rotation
        self.stale_threshold_seconds = stale_threshold_seconds
        self.font_path = self._resolve_font_path(font_path)
        self.fallback_font_path = self._resolve_fallback_font_path(self.font_path)
        self._font_cache: dict[tuple[Optional[str], int], ImageFont.ImageFont] = {}
        self._notdef_cache: dict[str, tuple[tuple[int, int], bytes]] = {}
        self._glyph_cache: dict[tuple[str, str], bool] = {}

        # Always keep logical canvas in 480x320 landscape orientation regardless of
        # whether the underlying physical framebuffer is portrait (320x480) or landscape.
        self.canvas_width = max(width, height) if (width and height) else LOGICAL_WIDTH
        self.canvas_height = min(width, height) if (width and height) else LOGICAL_HEIGHT

        self._font_title = self._load_font(26)
        self._font_heading = self._load_font(21)
        self._font_score = self._load_font(44)
        self._font_level = self._load_font(16)
        self._font_body = self._load_font(14)
        self._font_small = self._load_font(12)
        self._font_badge = self._load_font(11)

    @staticmethod
    def _font_has_true_glyph(font: ImageFont.ImageFont, ch: str, notdef_sig: tuple[tuple[int, int], bytes]) -> bool:
        if ch.isspace():
            return True
        try:
            mask = font.getmask(ch)
            if mask.getbbox() is None:
                return False
            return (mask.size, bytes(mask)) != notdef_sig
        except Exception:
            return False

    @classmethod
    def _font_supports_chars(cls, candidate: str, sample_chars: str) -> bool:
        try:
            font = ImageFont.truetype(candidate, size=16)
            notdef_mask = font.getmask("\U000ffffd")
            notdef_sig = (notdef_mask.size, bytes(notdef_mask))
            return all(cls._font_has_true_glyph(font, ch, notdef_sig) for ch in sample_chars)
        except OSError:
            return False

    @classmethod
    def _font_supports_japanese(cls, candidate: str) -> bool:
        return cls._font_supports_chars(candidate, "あ疲")

    @classmethod
    def _resolve_font_path(cls, explicit_path: Optional[str | Path]) -> Optional[str]:
        if explicit_path:
            p = Path(explicit_path)
            if p.exists():
                return str(p)
        fallback_existing: Optional[str] = None
        for candidate in DEFAULT_FONT_CANDIDATES:
            if Path(candidate).exists():
                if fallback_existing is None:
                    fallback_existing = candidate
                if cls._font_supports_japanese(candidate):
                    return candidate
        return fallback_existing

    @classmethod
    def _resolve_fallback_font_path(cls, primary_path: Optional[str]) -> Optional[str]:
        if not primary_path:
            return None
        # If the primary font already covers ASCII and em-dash (e.g. NotoSansCJK / Hiragino),
        # no secondary font lookup is needed.
        if cls._font_supports_chars(primary_path, "A09—:/!"):
            return None
        for candidate in ASCII_FALLBACK_FONT_CANDIDATES:
            if candidate != primary_path and Path(candidate).exists():
                if cls._font_supports_chars(candidate, "A09—:/!"):
                    return candidate
        return None

    def _load_font(self, size: int, path_override: Optional[str] = None) -> ImageFont.ImageFont:
        target_path = path_override if path_override is not None else self.font_path
        cache_key = (target_path, size)
        cached = self._font_cache.get(cache_key)
        if cached is not None:
            return cached
        font: ImageFont.ImageFont
        if target_path:
            try:
                font = ImageFont.truetype(target_path, size=size)
                self._font_cache[cache_key] = font
                return font
            except OSError:
                pass
        font = ImageFont.load_default()
        self._font_cache[cache_key] = font
        return font

    def _primary_has_glyph(self, ch: str) -> bool:
        if ch.isspace() or not self.font_path:
            return True
        key = (self.font_path, ch)
        cached = self._glyph_cache.get(key)
        if cached is not None:
            return cached
        notdef_sig = self._notdef_cache.get(self.font_path)
        probe_font = self._load_font(16, self.font_path)
        if notdef_sig is None:
            nd_mask = probe_font.getmask("\U000ffffd")
            notdef_sig = (nd_mask.size, bytes(nd_mask))
            self._notdef_cache[self.font_path] = notdef_sig
        ok = self._font_has_true_glyph(probe_font, ch, notdef_sig)
        self._glyph_cache[key] = ok
        return ok

    def _split_font_runs(self, text: str, size: int) -> list[tuple[str, ImageFont.ImageFont, bool]]:
        primary = self._load_font(size, self.font_path)
        if not text or not self.fallback_font_path:
            return [(text, primary, False)]
        fallback = self._load_font(size, self.fallback_font_path)
        runs: list[tuple[str, ImageFont.ImageFont, bool]] = []
        buf: list[str] = []
        cur_is_fallback: Optional[bool] = None
        for ch in text:
            use_fb = not self._primary_has_glyph(ch)
            if cur_is_fallback is None:
                cur_is_fallback = use_fb
                buf.append(ch)
            elif use_fb == cur_is_fallback:
                buf.append(ch)
            else:
                runs.append(("".join(buf), fallback if cur_is_fallback else primary, cur_is_fallback))
                buf = [ch]
                cur_is_fallback = use_fb
        if buf and cur_is_fallback is not None:
            runs.append(("".join(buf), fallback if cur_is_fallback else primary, cur_is_fallback))
        return runs

    def _measure_text(self, draw: ImageDraw.ImageDraw, text: str, size: int) -> float:
        if not text:
            return 0.0
        total = 0.0
        for chunk, font, _ in self._split_font_runs(text, size):
            total += float(draw.textlength(chunk, font=font))
        return total

    def _draw_text(
        self,
        draw: ImageDraw.ImageDraw,
        xy: tuple[int, int],
        text: str,
        *,
        size: int,
        fill: tuple[int, int, int],
    ) -> None:
        if not text:
            return
        x, y = xy
        runs = self._split_font_runs(text, size)
        if len(runs) == 1 and not runs[0][2]:
            draw.text((x, y), text, font=runs[0][1], fill=fill)
            return
        primary = self._load_font(size, self.font_path)
        try:
            primary_ascent, _ = primary.getmetrics()
        except Exception:
            primary_ascent = 0
        cur_x = float(x)
        for chunk, font, is_fb in runs:
            draw_y = y
            if is_fb and primary_ascent > 0:
                try:
                    fb_ascent, _ = font.getmetrics()
                    draw_y = y + (primary_ascent - fb_ascent)
                except Exception:
                    draw_y = y
            draw.text((int(round(cur_x)), draw_y), chunk, font=font, fill=fill)
            cur_x += float(draw.textlength(chunk, font=font))

    def _wrap_text_by_size(
        self,
        draw: ImageDraw.ImageDraw,
        text: str,
        size: int,
        max_width: int,
    ) -> list[str]:
        if not text:
            return []
        no_line_start = set("。、．，・！？）」』】〉》〕］ー")
        lines: list[str] = []
        for paragraph in text.splitlines() or [text]:
            current = ""
            for ch in paragraph:
                candidate = current + ch
                if current and self._measure_text(draw, candidate, size) > max_width:
                    if ch in no_line_start and len(current) >= 2:
                        lines.append(current[:-1])
                        current = current[-1] + ch
                    else:
                        lines.append(current)
                        current = ch
                else:
                    current = candidate
            if current:
                lines.append(current)
        return lines

    def _fit_font_and_lines(
        self,
        draw: ImageDraw.ImageDraw,
        text: str,
        *,
        max_width: int,
        sizes: tuple[int, ...],
        max_lines: int = 1,
    ) -> tuple[int, list[str]]:
        for size in sizes:
            lines = self._wrap_text_by_size(draw, text, size, max_width)
            if len(lines) <= max_lines:
                return size, lines
        last_size = sizes[-1]
        lines = self._wrap_text_by_size(draw, text, last_size, max_width)
        if len(lines) > max_lines:
            clipped = lines[:max_lines]
            last = clipped[-1]
            while len(last) > 1 and self._measure_text(draw, last + "…", last_size) > max_width:
                last = last[:-1]
            clipped[-1] = (last + "…") if last else "…"
            return last_size, clipped
        return last_size, lines

    def _fit_preferred_name(
        self,
        draw: ImageDraw.ImageDraw,
        name: str,
        *,
        max_width: int,
        single_line_sizes: tuple[int, ...] = (36, 32, 28),
        wrapped_sizes: tuple[int, ...] = (24, 21, 18),
        wrapped_max_lines: int = 2,
    ) -> tuple[int, list[str]]:
        for size in single_line_sizes:
            lines = self._wrap_text_by_size(draw, name, size, max_width)
            if len(lines) <= 1:
                return size, lines
        return self._fit_font_and_lines(
            draw,
            name,
            max_width=max_width,
            sizes=wrapped_sizes,
            max_lines=wrapped_max_lines,
        )

    def render_waiting(
        self,
        port: int = 5001,
        connection_status_text: str = "LAN待機中",
        local_override: bool = False,
    ) -> Image.Image:
        img = Image.new("RGB", (self.canvas_width, self.canvas_height), (255, 255, 255))
        draw = ImageDraw.Draw(img)

        self._draw_business_header(
            draw,
            mode_label="WAIT",
            badge_bg=(255, 255, 255),
            badge_fg=(31, 41, 55),
            bar_bg=(31, 41, 55),
            status_text=connection_status_text,
            is_warning=False,
        )

        margin = 8
        card_top = 30
        card_bottom = self.canvas_height - 26
        draw.rounded_rectangle(
            [(margin, card_top), (self.canvas_width - margin, card_bottom)],
            radius=10,
            fill=(248, 250, 252),
            outline=(100, 116, 139),
            width=2,
        )

        text_x = margin + 16
        text_w = self.canvas_width - (text_x * 2)
        y = card_top + 18
        self._draw_text(draw, (text_x, y), "名刺登録待ち", size=32, fill=(17, 24, 39))
        y += 46
        draw.line([(text_x, y), (self.canvas_width - text_x, y)], fill=(203, 213, 225), width=1)
        y += 14

        self._draw_text(draw, (text_x, y), "ConditionMonitor 電子名刺", size=18, fill=(30, 58, 138))
        y += 30

        for line in self._wrap_text_by_size(
            draw,
            "iPhone アプリから Wi-Fi 経由で名札データを送信してください。",
            16,
            text_w,
        )[:2]:
            self._draw_text(draw, (text_x, y), line, size=16, fill=(51, 65, 85))
            y += 24

        y += 10
        port_size, port_lines = self._fit_font_and_lines(
            draw,
            f"待機ポート: {port}（POST /api/nametag・GET /health）",
            max_width=text_w,
            sizes=(14, 13, 12),
            max_lines=1,
        )
        self._draw_text(draw, (text_x, y), port_lines[0], size=port_size, fill=(30, 64, 175))
        y += 24
        self._draw_text(
            draw,
            (text_x, y),
            "受信データはメモリ上のみ保持（再起動時は待機画面へ戻ります）",
            size=12,
            fill=(75, 85, 99),
        )
        if local_override:
            y += 18
            self._draw_text(draw, (text_x, y), "ローカル表示待機中", size=12, fill=(75, 85, 99))

        self._draw_footer(
            draw,
            updated_text="最終更新: 未受信",
            warning_text=None,
        )
        return img

    def render(
        self,
        payload: NameTagPayloadModel,
        *,
        now: Optional[datetime] = None,
        connection_status_text: str = "LAN接続中",
        connection_lost: bool = False,
        local_mode_override: bool = False,
        iphone_mode: Optional[str] = None,
        status_overlay_text: Optional[str] = None,
    ) -> Image.Image:
        img = Image.new("RGB", (self.canvas_width, self.canvas_height), (255, 255, 255))
        draw = ImageDraw.Draw(img)

        is_stale, warning_text = compute_staleness_info(
            payload.updated_at,
            now=now,
            stale_threshold_seconds=self.stale_threshold_seconds,
            connection_lost=connection_lost,
        )

        is_business = payload.mode == "business"
        if is_business:
            self._draw_business_header(
                draw,
                mode_label="BUSINESS",
                badge_bg=(255, 255, 255),
                badge_fg=(17, 24, 39),
                bar_bg=(17, 24, 39),
                status_text=connection_status_text,
                is_warning=connection_lost or is_stale,
            )
        else:
            self._draw_casual_header(
                draw,
                status_text=connection_status_text,
                is_warning=connection_lost or is_stale,
            )

        footer_reserved = 46 if warning_text else 24
        body_bottom = self.canvas_height - footer_reserved
        margin = 8

        if is_business:
            self._draw_business_layout(
                draw,
                payload=payload,
                top=28,
                bottom=body_bottom,
                margin=margin,
                local_mode_override=local_mode_override,
                iphone_mode=iphone_mode,
            )
        else:
            self._draw_casual_layout(
                draw,
                payload=payload,
                top=28,
                bottom=body_bottom,
                margin=margin,
                local_mode_override=local_mode_override,
                iphone_mode=iphone_mode,
            )

        if status_overlay_text:
            self._draw_status_overlay(draw, status_overlay_text)

        local_dt = payload.updated_at.astimezone()
        updated_str = f"最終更新: {local_dt.strftime('%Y/%m/%d %H:%M')}"
        self._draw_footer(draw, updated_text=updated_str, warning_text=warning_text)

        return img

    def _draw_business_header(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        mode_label: str,
        badge_bg: tuple[int, int, int],
        badge_fg: tuple[int, int, int],
        bar_bg: tuple[int, int, int],
        status_text: str,
        is_warning: bool,
    ) -> None:
        draw.rectangle([(0, 0), (self.canvas_width, 24)], fill=bar_bg)
        draw.rounded_rectangle([(8, 3), (96, 21)], radius=4, fill=badge_bg)
        badge_w = self._measure_text(draw, mode_label, 11)
        badge_x = 8 + max(4, (88 - int(badge_w)) // 2)
        self._draw_text(draw, (badge_x, 5), mode_label, size=11, fill=badge_fg)

        status_color = (252, 211, 77) if is_warning else (209, 250, 229)
        status_w = self._measure_text(draw, status_text, 11)
        self._draw_text(
            draw,
            (max(104, self.canvas_width - int(status_w) - 8), 5),
            status_text,
            size=11,
            fill=status_color,
        )

    def _draw_casual_header(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        status_text: str,
        is_warning: bool,
    ) -> None:
        accent = (15, 118, 110)
        draw.rectangle([(0, 0), (self.canvas_width, 24)], fill=(255, 255, 255))
        draw.line([(0, 24), (self.canvas_width, 24)], fill=accent, width=2)
        draw.rounded_rectangle([(8, 3), (96, 21)], radius=9, fill=(255, 255, 255), outline=accent, width=2)
        label = "CASUAL"
        badge_w = self._measure_text(draw, label, 11)
        badge_x = 8 + max(4, (88 - int(badge_w)) // 2)
        self._draw_text(draw, (badge_x, 5), label, size=11, fill=accent)

        status_color = (146, 64, 14) if is_warning else (55, 65, 81)
        status_w = self._measure_text(draw, status_text, 11)
        self._draw_text(
            draw,
            (max(104, self.canvas_width - int(status_w) - 8), 5),
            status_text,
            size=11,
            fill=status_color,
        )

    def _draw_business_layout(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        payload: NameTagPayloadModel,
        top: int,
        bottom: int,
        margin: int,
        local_mode_override: bool,
        iphone_mode: Optional[str],
    ) -> None:
        display_name = payload.name if payload.name else "氏名未登録"
        affiliations = payload.affiliation_lines[:3]

        avail_h = bottom - top
        inner_left = margin + 12
        inner_right = self.canvas_width - margin - 12
        inner_w = max(120, inner_right - inner_left)

        name_size, name_lines = self._fit_preferred_name(
            draw,
            display_name,
            max_width=inner_w,
            single_line_sizes=(36, 32, 28),
            wrapped_sizes=(24, 20, 18),
        )
        name_line_h = int(name_size * 1.18)
        name_block_h = len(name_lines) * name_line_h

        if affiliations:
            aff_count = len(affiliations)
            aff_sizes = (18, 16, 14) if aff_count <= 2 else (16, 14, 13)
            aff_step = 22 if aff_count <= 2 else 19
            override_h = 15 if local_mode_override else 0
            profile_h = min(
                max(88, 12 + name_block_h + 8 + (aff_count * aff_step) + 6 + override_h),
                max(94, int(avail_h * 0.49)),
            )
        else:
            override_h = 15 if local_mode_override else 0
            profile_h = min(84 + override_h, max(76, int(avail_h * 0.36)))
            aff_sizes = (16, 14)
            aff_step = 20

        profile_bottom = top + profile_h
        draw.rounded_rectangle(
            [(margin, top), (self.canvas_width - margin, profile_bottom)],
            radius=8,
            fill=(248, 250, 252),
            outline=(100, 116, 139),
            width=2,
        )
        draw.rectangle([(margin + 2, top + 6), (margin + 7, profile_bottom - 6)], fill=(17, 24, 39))

        name_x = inner_left + 4
        name_max_w = inner_w - 4
        name_y = top + (6 if affiliations else max(10, (profile_h - override_h - name_block_h) // 2))
        for line in name_lines:
            self._draw_text(draw, (name_x, name_y), line, size=name_size, fill=(17, 24, 39))
            name_y += name_line_h

        if affiliations:
            divider_y = min(name_y + 2, profile_bottom - (len(affiliations) * aff_step) - override_h - 8)
            draw.line([(name_x, divider_y), (inner_right, divider_y)], fill=(203, 213, 225), width=1)
            aff_y = divider_y + 4
            for aff_line in affiliations:
                aff_size, wrapped = self._fit_font_and_lines(
                    draw,
                    aff_line,
                    max_width=name_max_w,
                    sizes=aff_sizes,
                    max_lines=1,
                )
                self._draw_text(draw, (name_x, aff_y), wrapped[0], size=aff_size, fill=(31, 41, 55))
                aff_y += aff_step

        if local_mode_override:
            override_note = f"端末一時切替中（iPhone: {(iphone_mode or payload.mode).upper()}）"
            self._draw_text(draw, (name_x, profile_bottom - 16), override_note, size=11, fill=(180, 83, 9))

        cards_top = profile_bottom + 6
        self._draw_business_body(
            draw,
            payload=payload,
            top=cards_top,
            bottom=bottom,
            margin=margin,
        )

    def _draw_business_body(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        payload: NameTagPayloadModel,
        top: int,
        bottom: int,
        margin: int,
    ) -> None:
        fatigue_val, fatigue_sub = format_score_display(payload.fatigue_score, payload.fatigue_level)
        sleep_val, sleep_sub = format_score_display(payload.sleepiness_score, payload.sleepiness_level)

        if payload.fatigue_score is None and payload.sleepiness_score is None and payload.message:
            fatigue_sub = "CASUAL送信のため未受信"
            sleep_sub = "CASUAL送信のため未受信"

        gap = 8
        card_w = (self.canvas_width - (margin * 2) - gap) // 2
        self._draw_metric_card(
            draw,
            rect=(margin, top, margin + card_w, bottom),
            title="潜在的疲労度",
            value_text=fatigue_val,
            subtitle=fatigue_sub,
            score=payload.fatigue_score,
        )
        self._draw_metric_card(
            draw,
            rect=(margin + card_w + gap, top, self.canvas_width - margin, bottom),
            title="眠気リスク",
            value_text=sleep_val,
            subtitle=sleep_sub,
            score=payload.sleepiness_score,
        )

    def _draw_metric_card(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        rect: tuple[int, int, int, int],
        title: str,
        value_text: str,
        subtitle: str,
        score: Optional[int],
    ) -> None:
        x0, y0, x1, y1 = rect
        card_h = max(90, y1 - y0)
        draw.rounded_rectangle(
            [(x0, y0), (x1, y1)],
            radius=8,
            fill=(255, 255, 255),
            outline=(100, 116, 139),
            width=2,
        )
        accent = _score_accent_color(score)
        draw.rectangle([(x0 + 2, y0 + 6), (x0 + 8, y1 - 6)], fill=accent)

        title_size = 18 if card_h >= 134 else 16
        self._draw_text(draw, (x0 + 16, y0 + 7), title, size=title_size, fill=(55, 65, 81))

        value_size = 54 if card_h >= 142 else (48 if card_h >= 126 else 42)
        title_bottom = y0 + 8 + int(title_size * 1.2)
        sub_area_top = y1 - 30
        score_h = int(value_size * 1.05)
        score_y = max(title_bottom + 2, title_bottom + ((sub_area_top - title_bottom - score_h) // 2))
        self._draw_text(draw, (x0 + 16, score_y), value_text, size=value_size, fill=(17, 24, 39))

        sub_max_w = max(80, (x1 - x0) - 24)
        sub_size, sub_lines = self._fit_font_and_lines(
            draw,
            subtitle,
            max_width=sub_max_w,
            sizes=(21, 19, 17, 15, 13),
            max_lines=1,
        )
        self._draw_text(draw, (x0 + 16, y1 - 28), sub_lines[0], size=sub_size, fill=accent)

    def _draw_casual_layout(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        payload: NameTagPayloadModel,
        top: int,
        bottom: int,
        margin: int,
        local_mode_override: bool,
        iphone_mode: Optional[str],
    ) -> None:
        display_name = payload.name if payload.name else "氏名未登録"
        affiliations = payload.affiliation_lines[:3]

        text_x = margin + 6
        text_w = self.canvas_width - (margin * 2) - 12
        name_size, name_lines = self._fit_preferred_name(
            draw,
            display_name,
            max_width=text_w,
            single_line_sizes=(36, 32, 28),
            wrapped_sizes=(24, 21, 18),
        )
        name_line_h = int(name_size * 1.18)
        cur_y = top + 2
        for line in name_lines:
            self._draw_text(draw, (text_x, cur_y), line, size=name_size, fill=(17, 24, 39))
            cur_y += name_line_h

        if affiliations:
            cur_y += 2
            aff_joined = " / ".join(affiliations)
            aff_size, aff_lines = self._fit_font_and_lines(
                draw,
                aff_joined,
                max_width=text_w,
                sizes=(18, 16, 14),
                max_lines=2,
            )
            aff_step = int(aff_size * 1.24)
            for aff_line in aff_lines:
                self._draw_text(draw, (text_x, cur_y), aff_line, size=aff_size, fill=(31, 41, 55))
                cur_y += aff_step

        if local_mode_override:
            override_note = f"端末一時切替中（iPhone: {(iphone_mode or payload.mode).upper()}）"
            self._draw_text(draw, (text_x, cur_y + 1), override_note, size=11, fill=(180, 83, 9))
            cur_y += 15

        msg_top = max(cur_y + 6, top + 50)
        msg_top = min(msg_top, bottom - 104)
        self._draw_casual_body(
            draw,
            message_text=payload.message or "",
            top=msg_top,
            bottom=bottom,
            margin=margin,
        )

    def _draw_casual_body(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        message_text: str,
        top: int,
        bottom: int,
        margin: int,
    ) -> None:
        # Deliberately accepts only message_text so health numbers are never referenced in CASUAL rendering.
        accent = (15, 118, 110)
        draw.rounded_rectangle(
            [(margin, top), (self.canvas_width - margin, bottom)],
            radius=12,
            fill=(248, 250, 252),
            outline=accent,
            width=2,
        )
        self._draw_text(draw, (margin + 12, top + 6), "コンディションメッセージ", size=12, fill=accent)

        content_top = top + 24
        content_bottom = bottom - 22
        avail_msg_h = max(56, content_bottom - content_top)
        max_w = self.canvas_width - (margin * 2) - 24
        msg_size, wrapped_lines = self._fit_preferred_name(
            draw,
            message_text,
            max_width=max_w,
            single_line_sizes=(32, 30, 28),
            wrapped_sizes=(28, 24, 20, 17),
            wrapped_max_lines=3,
        )
        if len(wrapped_lines) == 2 and len(wrapped_lines[-1]) <= 2:
            alt_size, alt_lines = self._fit_font_and_lines(
                draw,
                message_text,
                max_width=max_w,
                sizes=(26, 24, 20, 17),
                max_lines=3,
            )
            if len(alt_lines) <= 2 and (len(alt_lines) == 1 or len(alt_lines[-1]) > 2):
                msg_size, wrapped_lines = alt_size, alt_lines
        line_step = int(msg_size * 1.28)
        total_text_h = len(wrapped_lines) * line_step
        if total_text_h > avail_msg_h or (len(wrapped_lines) == 2 and msg_size == 17):
            msg_size, wrapped_lines = self._fit_font_and_lines(
                draw,
                message_text,
                max_width=max_w,
                sizes=(26, 22, 18, 15),
                max_lines=4 if avail_msg_h >= 110 else 3,
            )
            line_step = int(msg_size * 1.24)
            total_text_h = len(wrapped_lines) * line_step

        msg_y = content_top + max(0, (avail_msg_h - total_text_h) // 2)
        for line in wrapped_lines:
            self._draw_text(draw, (margin + 12, msg_y), line, size=msg_size, fill=(17, 24, 39))
            msg_y += line_step

        self._draw_text(
            draw,
            (margin + 12, bottom - 18),
            "CASUAL表示（健康情報は非表示）",
            size=11,
            fill=(75, 85, 99),
        )

    def _draw_status_overlay(self, draw: ImageDraw.ImageDraw, overlay_text: str) -> None:
        box_top = self.canvas_height // 2 - 36
        box_bottom = box_top + 72
        draw.rounded_rectangle(
            [(24, box_top), (self.canvas_width - 24, box_bottom)],
            radius=8,
            fill=(17, 24, 39),
            outline=(255, 255, 255),
            width=2,
        )
        lines = self._wrap_text_by_size(draw, overlay_text, 12, self.canvas_width - 72)
        y = box_top + 14
        for line in lines[:3]:
            self._draw_text(draw, (36, y), line, size=12, fill=(255, 255, 255))
            y += 18

    def _draw_footer(
        self,
        draw: ImageDraw.ImageDraw,
        *,
        updated_text: str,
        warning_text: Optional[str],
    ) -> None:
        if warning_text:
            warn_top = self.canvas_height - 42
            draw.rectangle([(0, warn_top), (self.canvas_width, self.canvas_height - 22)], fill=(254, 243, 199))
            draw.line([(0, warn_top), (self.canvas_width, warn_top)], fill=(146, 64, 14), width=1)
            warn_size, warn_lines = self._fit_font_and_lines(
                draw,
                f"! {warning_text}",
                max_width=self.canvas_width - 16,
                sizes=(11, 10),
                max_lines=1,
            )
            self._draw_text(draw, (8, warn_top + 4), warn_lines[0], size=warn_size, fill=(146, 64, 14))

        footer_top = self.canvas_height - 22
        draw.rectangle([(0, footer_top), (self.canvas_width, self.canvas_height)], fill=(241, 245, 249))
        draw.line([(0, footer_top), (self.canvas_width, footer_top)], fill=(203, 213, 225), width=1)
        self._draw_text(draw, (8, footer_top + 4), updated_text, size=11, fill=(51, 65, 85))

    @staticmethod
    def _wrap_text(
        draw: ImageDraw.ImageDraw,
        text: str,
        font: ImageFont.ImageFont,
        max_width: int,
    ) -> list[str]:
        if not text:
            return []
        lines: list[str] = []
        for paragraph in text.splitlines() or [text]:
            current = ""
            for ch in paragraph:
                candidate = current + ch
                if current and draw.textlength(candidate, font=font) > max_width:
                    lines.append(current)
                    current = ch
                else:
                    current = candidate
            if current:
                lines.append(current)
        return lines


def _score_accent_color(score: Optional[int]) -> tuple[int, int, int]:
    if score is None:
        return (107, 114, 128)
    if score < 40:
        return (21, 128, 61)
    if score < 60:
        return (180, 83, 9)
    return (185, 28, 28)
