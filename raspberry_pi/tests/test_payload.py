from __future__ import annotations

from datetime import datetime, timedelta, timezone
import http.client
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest

ROOT_DIR = Path(__file__).resolve().parent.parent
if str(ROOT_DIR) not in sys.path:
    sys.path.insert(0, str(ROOT_DIR))

from display import DisplayUnavailableError, MockDisplay  # noqa: E402
from display.name_tag_renderer import NameTagPayloadModel, PayloadValidationError  # noqa: E402
from server import NameTagServerApp, ServerConfig, is_lan_ip  # noqa: E402
from touch import MockTouchInput, TouchAction  # noqa: E402


TEST_TOKEN = "unit_test_secret_token_123456"


class FailingMockDisplay(MockDisplay):
    def __init__(self, *args, **kwargs) -> None:
        super().__init__(*args, **kwargs)
        self.fail_next_show = False

    def show_image(self, image) -> None:
        if self.fail_next_show:
            self.fail_next_show = False
            raise DisplayUnavailableError("Simulated framebuffer write failure")
        super().show_image(image)


class PayloadAndServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory()
        self.output_png = Path(self._tmpdir.name) / "preview.png"
        self.display = FailingMockDisplay(width=320, height=480, rotation=90, output_path=self.output_png)
        self.touch = MockTouchInput(available=True)
        self.config = ServerConfig(
            host="127.0.0.1",
            port=0,
            auth_token=TEST_TOKEN,
            allow_lan_only=True,
            max_payload_bytes=4096,
            stale_threshold_seconds=3600,
            display_backend="mock",
            rotation=90,
            touch_enabled=True,
        )
        self.app = NameTagServerApp(config=self.config, display=self.display, touch=self.touch)
        self.app.start(render_initial=True)
        self.thread = threading.Thread(
            target=self.app.http_server.serve_forever,
            kwargs={"poll_interval": 0.05},
            daemon=True,
        )
        self.thread.start()

    def tearDown(self) -> None:
        self.app.stop()
        self.thread.join(timeout=2.0)
        self._tmpdir.cleanup()

    def _request(
        self,
        method: str,
        path: str,
        body: object = None,
        token: str | None = TEST_TOKEN,
        extra_headers: dict[str, str] | None = None,
    ) -> tuple[int, dict]:
        conn = http.client.HTTPConnection("127.0.0.1", self.app.server_port, timeout=5)
        headers: dict[str, str] = {}
        if token is not None:
            headers["Authorization"] = f"Bearer {token}"
        if extra_headers:
            headers.update(extra_headers)
        encoded = None
        if body is not None:
            headers.setdefault("Content-Type", "application/json")
            if isinstance(body, (bytes, bytearray)):
                encoded = bytes(body)
            elif isinstance(body, str):
                encoded = body.encode("utf-8")
            else:
                encoded = json.dumps(body).encode("utf-8")
        conn.request(method, path, body=encoded, headers=headers)
        resp = conn.getresponse()
        raw = resp.read().decode("utf-8")
        conn.close()
        return resp.status, json.loads(raw)

    def test_health_requires_valid_auth_and_succeeds_with_token(self) -> None:
        status_no_auth, _ = self._request("GET", "/health", token=None)
        self.assertEqual(status_no_auth, 401)

        status_bad_auth, _ = self._request("GET", "/health", token="wrong_token")
        self.assertEqual(status_bad_auth, 401)

        status_ok, body = self._request("GET", "/health")
        self.assertEqual(status_ok, 200)
        self.assertEqual(body["status"], "ok")
        self.assertEqual(body["displayBackend"], "mock")
        self.assertTrue(body["touchAvailable"])

    def test_business_payload_accepted_and_rendered(self) -> None:
        now_iso = datetime.now(timezone(timedelta(hours=9))).isoformat(timespec="seconds")
        payload = {
            "mode": "business",
            "name": "田中 健太",
            "company": "東京建設株式会社",
            "department": "安全管理部",
            "role": "現場監督",
            "fatigueScore": 65,
            "fatigueLevel": "高い",
            "sleepinessScore": 42,
            "sleepinessLevel": "中程度",
            "updatedAt": now_iso,
        }
        status, resp = self._request("POST", "/api/nametag", body=payload)
        self.assertEqual(status, 200)
        self.assertEqual(resp["mode"], "business")
        self.assertTrue(resp["rendered"])
        self.assertIsNotNone(self.display.last_image)
        self.assertTrue(self.output_png.exists())

        status_get, status_body = self._request("GET", "/api/status")
        self.assertEqual(status_get, 200)
        self.assertTrue(status_body["hasPayload"])
        self.assertEqual(status_body["iphoneMode"], "business")
        self.assertEqual(status_body["activeDisplayMode"], "business")
        self.assertFalse(status_body["isStale"])

    def test_business_nil_scores_remain_none_not_zero(self) -> None:
        now_iso = datetime.now(timezone.utc).isoformat(timespec="seconds")
        payload = {
            "mode": "business",
            "name": "佐藤 花子",
            "company": None,
            "department": "設計部",
            "role": None,
            "fatigueScore": None,
            "fatigueLevel": None,
            "sleepinessScore": None,
            "sleepinessLevel": None,
            "updatedAt": now_iso,
        }
        status, _ = self._request("POST", "/api/nametag", body=payload)
        self.assertEqual(status, 200)
        stored = self.app.controller.last_payload
        self.assertIsNotNone(stored)
        assert stored is not None
        self.assertIsNone(stored.fatigue_score)
        self.assertIsNone(stored.sleepiness_score)
        self.assertEqual(stored.affiliation_lines, ["設計部"])

    def test_casual_payload_accepted_and_rejects_health_scores(self) -> None:
        now_iso = datetime.now(timezone.utc).isoformat(timespec="seconds")
        casual_ok = {
            "mode": "casual",
            "name": "鈴木 一郎",
            "company": None,
            "department": None,
            "role": None,
            "message": "今日は少しゆっくり。",
            "updatedAt": now_iso,
        }
        status, resp = self._request("POST", "/api/nametag", body=casual_ok)
        self.assertEqual(status, 200)
        self.assertEqual(resp["mode"], "casual")

        # Touch toggle CASUAL -> BUSINESS must keep scores as None (never invent numbers)
        self.touch.trigger(TouchAction.TOGGLE_MODE)
        _, status_toggled = self._request("GET", "/api/status")
        self.assertEqual(status_toggled["iphoneMode"], "casual")
        self.assertEqual(status_toggled["activeDisplayMode"], "business")
        stored = self.app.controller.last_payload
        assert stored is not None
        self.assertIsNone(stored.fatigue_score)
        self.assertIsNone(stored.sleepiness_score)

        # CASUAL payload illegally carrying health score must be rejected (400)
        casual_bad = dict(casual_ok)
        casual_bad["fatigueScore"] = 55
        status_bad, err_body = self._request("POST", "/api/nametag", body=casual_bad)
        self.assertEqual(status_bad, 400)
        self.assertIn("error", err_body)

    def test_rejects_invalid_json_invalid_mode_and_oversized_payload(self) -> None:
        status_json, _ = self._request("POST", "/api/nametag", body="{not-valid-json")
        self.assertEqual(status_json, 400)

        status_mode, _ = self._request(
            "POST",
            "/api/nametag",
            body={
                "mode": "admin",
                "name": "A",
                "updatedAt": "2026-12-08T09:00:00+09:00",
            },
        )
        self.assertEqual(status_mode, 400)

        oversized = json.dumps(
            {
                "mode": "casual",
                "name": "A",
                "message": "x" * 5000,
                "updatedAt": "2026-12-08T09:00:00+09:00",
            }
        )
        status_big, _ = self._request("POST", "/api/nametag", body=oversized)
        self.assertEqual(status_big, 413)

    def test_touch_toggles_display_without_losing_iphone_mode_and_resyncs_on_send(self) -> None:
        now_iso = datetime.now(timezone.utc).isoformat(timespec="seconds")
        self._request(
            "POST",
            "/api/nametag",
            body={
                "mode": "business",
                "name": "山田 太郎",
                "fatigueScore": 40,
                "fatigueLevel": "中程度",
                "sleepinessScore": 25,
                "sleepinessLevel": "やや低い",
                "updatedAt": now_iso,
            },
        )
        renders_before = self.display.render_count

        self.touch.trigger(TouchAction.TOGGLE_MODE)
        self.assertEqual(self.display.render_count, renders_before + 1)
        _, status_after_toggle = self._request("GET", "/api/status")
        self.assertEqual(status_after_toggle["iphoneMode"], "business")
        self.assertEqual(status_after_toggle["activeDisplayMode"], "casual")
        self.assertTrue(status_after_toggle["localModeOverride"])

        self.touch.trigger(TouchAction.SHOW_STATUS)
        _, status_after_info = self._request("GET", "/api/status")
        self.assertEqual(status_after_info["touchEventCount"], 2)

        # New iPhone transmission clears local override back to iPhone mode
        self._request(
            "POST",
            "/api/nametag",
            body={
                "mode": "business",
                "name": "山田 太郎",
                "fatigueScore": 35,
                "fatigueLevel": "やや低い",
                "sleepinessScore": 20,
                "sleepinessLevel": "やや低い",
                "updatedAt": now_iso,
            },
        )
        _, status_resynced = self._request("GET", "/api/status")
        self.assertEqual(status_resynced["activeDisplayMode"], "business")
        self.assertFalse(status_resynced["localModeOverride"])

    def test_staleness_refresh_rerenders_when_threshold_crossed(self) -> None:
        t0 = datetime(2026, 12, 8, 9, 0, tzinfo=timezone(timedelta(hours=9)))
        self._request(
            "POST",
            "/api/nametag",
            body={
                "mode": "business",
                "name": "鮮度 テスト",
                "fatigueScore": 50,
                "fatigueLevel": "中程度",
                "sleepinessScore": 40,
                "sleepinessLevel": "中程度",
                "updatedAt": t0.isoformat(),
            },
        )
        # Re-render at t0 + 10m -> not stale
        self.app.controller.refresh_staleness_if_needed(now=t0 + timedelta(minutes=10))
        renders_before = self.display.render_count
        changed = self.app.controller.refresh_staleness_if_needed(now=t0 + timedelta(hours=2))
        self.assertTrue(changed)
        self.assertEqual(self.display.render_count, renders_before + 1)

    def test_lan_ip_classifier_blocks_public_ips(self) -> None:
        self.assertTrue(is_lan_ip("127.0.0.1"))
        self.assertTrue(is_lan_ip("192.168.50.5"))
        self.assertTrue(is_lan_ip("10.0.0.12"))
        self.assertTrue(is_lan_ip("172.16.5.2"))
        self.assertTrue(is_lan_ip("::ffff:192.168.1.20"))
        self.assertFalse(is_lan_ip("8.8.8.8"))
        self.assertFalse(is_lan_ip("1.1.1.1"))
        self.assertFalse(is_lan_ip("not-an-ip"))

    def test_model_validation_rejects_out_of_range_scores(self) -> None:
        with self.assertRaises(PayloadValidationError):
            NameTagPayloadModel.from_dict(
                {
                    "mode": "business",
                    "name": "Test",
                    "fatigueScore": 150,
                    "updatedAt": "2026-12-08T09:00:00+09:00",
                }
            )

    def test_display_failure_and_auth_or_validation_errors_preserve_last_good_state(self) -> None:
        now_iso = datetime.now(timezone(timedelta(hours=9))).isoformat(timespec="seconds")
        good_payload = {
            "mode": "business",
            "name": "山田 太郎",
            "company": "正常株式会社",
            "department": "開発部",
            "role": "主任",
            "fatigueScore": 25,
            "fatigueLevel": "やや低い",
            "sleepinessScore": 15,
            "sleepinessLevel": "低い",
            "updatedAt": now_iso,
        }
        status_ok, _ = self._request("POST", "/api/nametag", body=good_payload)
        self.assertEqual(status_ok, 200)
        assert self.display.last_image is not None
        good_image_bytes = self.display.last_image.tobytes()
        good_render_count = self.display.render_count

        # 1. Auth error must keep last good image & state
        status_auth, _ = self._request("POST", "/api/nametag", body={"mode": "casual", "name": "Bad", "message": "x", "updatedAt": now_iso}, token="invalid")
        self.assertEqual(status_auth, 401)
        self.assertEqual(self.display.render_count, good_render_count)
        self.assertEqual(self.display.last_image.tobytes(), good_image_bytes)

        # 2. Validation error must keep last good image & state
        status_bad, _ = self._request("POST", "/api/nametag", body="{broken-json")
        self.assertEqual(status_bad, 400)
        self.assertEqual(self.display.render_count, good_render_count)
        self.assertEqual(self.display.last_image.tobytes(), good_image_bytes)

        # 3. Display write failure must return 500 AND preserve both previous image AND internal controller state
        self.display.fail_next_show = True
        new_payload = {
            "mode": "casual",
            "name": "別人の 名前",
            "message": "表示されないはず",
            "updatedAt": now_iso,
        }
        status_fail, err_body = self._request("POST", "/api/nametag", body=new_payload)
        self.assertEqual(status_fail, 500)
        self.assertIn("error", err_body)
        self.assertEqual(self.display.last_image.tobytes(), good_image_bytes)

        _, status_after = self._request("GET", "/api/status")
        self.assertEqual(status_after["iphoneMode"], "business")
        self.assertEqual(status_after["activeDisplayMode"], "business")
        stored = self.app.controller.last_payload
        self.assertIsNotNone(stored)
        assert stored is not None
        self.assertEqual(stored.name, "山田 太郎")
        self.assertEqual(stored.fatigue_score, 25)

    def test_restart_starts_with_waiting_screen_and_no_persisted_payload(self) -> None:
        now_iso = datetime.now(timezone.utc).isoformat(timespec="seconds")
        self._request(
            "POST",
            "/api/nametag",
            body={
                "mode": "casual",
                "name": "一時 保持",
                "message": "メモリのみ保持",
                "updatedAt": now_iso,
            },
        )
        # Simulate process restart with a fresh NameTagServerApp instance
        fresh_display = MockDisplay(width=320, height=480, rotation=90)
        fresh_app = NameTagServerApp(config=self.config, display=fresh_display, touch=None)
        fresh_app.start(render_initial=True)
        try:
            status_dict = fresh_app.controller.get_status_dict()
            self.assertFalse(status_dict["hasPayload"])
            self.assertIsNone(status_dict["activeDisplayMode"])
            self.assertEqual(fresh_display.render_count, 1)
            self.assertIsNotNone(fresh_display.last_image)
        finally:
            fresh_app.http_server.server_close()
            fresh_app._stop_event.set()


if __name__ == "__main__":
    unittest.main()
