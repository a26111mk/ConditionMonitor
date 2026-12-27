from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path
import sys
import tempfile
import unittest

ROOT_DIR = Path(__file__).resolve().parent.parent
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from display import MockDisplay, NameTagPayloadModel, NameTagRenderer  # noqa: E402
from display.display_interface import resolve_effective_rotation  # noqa: E402
from display.framebuffer_display import rgb_image_to_fb_bytes  # noqa: E402
from display.name_tag_renderer import (  # noqa: E402
    DEFAULT_FONT_CANDIDATES,
    compute_staleness_info,
    format_score_display,
)


class RendererAndDisplayTests(unittest.TestCase):
    def setUp(self) -> None:
        self.now = datetime(2026, 12, 8, 9, 0, tzinfo=timezone(timedelta(hours=9)))

    def test_mock_display_renders_landscape_business_and_casual_with_portrait_rotation(self) -> None:
        renderer = NameTagRenderer(width=320, height=480, rotation=90)
        self.assertEqual((renderer.canvas_width, renderer.canvas_height), (480, 320))
        display = MockDisplay(width=320, height=480, rotation=90)

        business = NameTagPayloadModel(
            mode="business",
            name="田中 健太",
            company="東京建設株式会社",
            department="安全管理部",
            role="現場監督",
            fatigue_score=65,
            fatigue_level="高い",
            sleepiness_score=42,
            sleepiness_level="中程度",
            message=None,
            updated_at=self.now,
        )
        img_business = renderer.render(business, now=self.now)
        self.assertEqual(img_business.size, (480, 320))
        display.show_image(img_business)
        self.assertEqual(display.render_count, 1)
        self.assertIsNotNone(display.last_image)
        assert display.last_image is not None
        self.assertEqual(display.last_image.size, (320, 480))

        casual = NameTagPayloadModel(
            mode="casual",
            name="田中 健太",
            company="東京建設株式会社",
            department="安全管理部",
            role="現場監督",
            fatigue_score=None,
            fatigue_level=None,
            sleepiness_score=None,
            sleepiness_level=None,
            message="本日は通常どおり稼働中です。",
            updated_at=self.now,
        )
        img_casual = renderer.render(casual, now=self.now)
        self.assertEqual(img_casual.size, (480, 320))
        display.show_image(img_casual)
        self.assertEqual(display.render_count, 2)
        self.assertEqual(display.last_image.size, (320, 480))
        self.assertNotEqual(img_business.tobytes(), img_casual.tobytes())

    def test_casual_renderer_ignores_any_score_attributes_and_stays_identical(self) -> None:
        renderer = NameTagRenderer(width=480, height=320, rotation=0)
        casual_clean = NameTagPayloadModel(
            mode="casual",
            name="鈴木 一郎",
            company="サンプル株式会社",
            department="開発部",
            role="エンジニア",
            fatigue_score=None,
            fatigue_level=None,
            sleepiness_score=None,
            sleepiness_level=None,
            message="本日は省エネモードで稼働中です。",
            updated_at=self.now,
        )
        # Even if an internal model instance somehow carried scores, CASUAL rendering must ignore them.
        casual_with_hidden_scores = NameTagPayloadModel(
            mode="casual",
            name="鈴木 一郎",
            company="サンプル株式会社",
            department="開発部",
            role="エンジニア",
            fatigue_score=99,
            fatigue_level="非常に高い",
            sleepiness_score=88,
            sleepiness_level="非常に高い",
            message="本日は省エネモードで稼働中です。",
            updated_at=self.now,
        )
        img_a = renderer.render(casual_clean, now=self.now)
        img_b = renderer.render(casual_with_hidden_scores, now=self.now)
        self.assertEqual(img_a.tobytes(), img_b.tobytes())

    def test_nil_scores_format_as_em_dash_never_zero(self) -> None:
        val, sub = format_score_display(None, None)
        self.assertEqual(val, "—")
        self.assertNotEqual(val, "0")
        self.assertIn("不足", sub)

        renderer = NameTagRenderer(width=480, height=320, rotation=0)
        nil_payload = NameTagPayloadModel(
            mode="business",
            name="未評価 テスト",
            company=None,
            department=None,
            role=None,
            fatigue_score=None,
            fatigue_level=None,
            sleepiness_score=None,
            sleepiness_level=None,
            message=None,
            updated_at=self.now,
        )
        zero_payload = NameTagPayloadModel(
            mode="business",
            name="未評価 テスト",
            company=None,
            department=None,
            role=None,
            fatigue_score=0,
            fatigue_level="低い",
            sleepiness_score=0,
            sleepiness_level="低い",
            message=None,
            updated_at=self.now,
        )
        img_nil = renderer.render(nil_payload, now=self.now)
        img_zero = renderer.render(zero_payload, now=self.now)
        self.assertNotEqual(img_nil.tobytes(), img_zero.tobytes())

    def test_stale_data_and_connection_lost_render_distinct_warning_banner(self) -> None:
        renderer = NameTagRenderer(width=480, height=320, rotation=0, stale_threshold_seconds=3600)
        payload = NameTagPayloadModel(
            mode="business",
            name="佐藤 花子",
            company="サンプル株式会社",
            department="品質管理部",
            role="主任",
            fatigue_score=30,
            fatigue_level="やや低い",
            sleepiness_score=25,
            sleepiness_level="やや低い",
            message=None,
            updated_at=self.now - timedelta(hours=3),
        )
        is_stale, warning = compute_staleness_info(payload.updated_at, now=self.now)
        self.assertTrue(is_stale)
        self.assertIsNotNone(warning)
        assert warning is not None
        self.assertIn("古い情報", warning)

        img_fresh = renderer.render(payload, now=payload.updated_at + timedelta(minutes=5))
        img_stale = renderer.render(payload, now=self.now, connection_lost=True)
        self.assertNotEqual(img_fresh.tobytes(), img_stale.tobytes())

    def test_rotation_90_and_270_and_portrait_fallback_preserve_aspect_ratio(self) -> None:
        self.assertEqual(resolve_effective_rotation((480, 320), 320, 480, 0), 90)
        self.assertEqual(resolve_effective_rotation((480, 320), 320, 480, 90), 90)
        self.assertEqual(resolve_effective_rotation((480, 320), 320, 480, 270), 270)
        self.assertEqual(resolve_effective_rotation((480, 320), 480, 320, 0), 0)

        renderer = NameTagRenderer(width=320, height=480, rotation=270)
        self.assertEqual((renderer.canvas_width, renderer.canvas_height), (480, 320))
        with tempfile.TemporaryDirectory() as tmpdir:
            out_path = Path(tmpdir) / "rotated.png"
            display = MockDisplay(width=320, height=480, rotation=270, output_path=out_path)
            payload = NameTagPayloadModel(
                mode="casual",
                name="回転テスト",
                company=None,
                department=None,
                role=None,
                fatigue_score=None,
                fatigue_level=None,
                sleepiness_score=None,
                sleepiness_level=None,
                message="横向き装着テスト",
                updated_at=self.now,
            )
            img = renderer.render(payload, now=self.now)
            self.assertEqual(img.size, (480, 320))
            display.show_image(img)
            self.assertIsNotNone(display.last_image)
            assert display.last_image is not None
            self.assertEqual(display.last_image.size, (320, 480))
            self.assertTrue(out_path.exists())

    def test_waiting_screen_renders_landscape_480x320_and_font_prefers_japanese(self) -> None:
        droid_idx = DEFAULT_FONT_CANDIDATES.index("/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf")
        dejavu_idx = DEFAULT_FONT_CANDIDATES.index("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")
        self.assertLess(droid_idx, dejavu_idx)

        renderer = NameTagRenderer(width=320, height=480, rotation=90)
        img = renderer.render_waiting(port=5001)
        self.assertEqual(img.size, (480, 320))
        # Ensure non-blank pixels exist across waiting screen
        self.assertGreater(len(set(img.getdata())), 2)
        if renderer.font_path:
            self.assertTrue(renderer._font_supports_japanese(renderer.font_path))

    def test_mixed_ascii_and_japanese_font_fallback_chain(self) -> None:
        from PIL import ImageDraw

        renderer = NameTagRenderer(width=480, height=320, rotation=0)
        if renderer.font_path and renderer.fallback_font_path:
            runs = renderer._split_font_runs("最終更新: 2026/12/09 00:45 — BUSINESS", 14)
            self.assertGreater(len(runs), 1)
            self.assertTrue(any(is_fb for _, _, is_fb in runs))
        canvas = renderer.render_waiting(port=5001)
        draw = ImageDraw.Draw(canvas)
        width = renderer._measure_text(draw, "BUSINESS 65 — 田中", 16)
        self.assertGreater(width, 40.0)

    def test_rgb565_and_bgra32_conversion_byte_lengths(self) -> None:
        renderer = NameTagRenderer(width=320, height=480, rotation=90)
        img = renderer.render_waiting(port=5001)
        rotated = img.rotate(90, expand=True)
        fb16 = rgb_image_to_fb_bytes(rotated, bits_per_pixel=16)
        self.assertEqual(len(fb16), 320 * 480 * 2)
        fb32 = rgb_image_to_fb_bytes(rotated, bits_per_pixel=32)
        self.assertEqual(len(fb32), 320 * 480 * 4)


if __name__ == "__main__":
    unittest.main()
