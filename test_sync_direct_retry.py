"""Offline checks for sync_direct retry, error text, and delta fingerprints.

These tests never open Fujitsu or write to Supabase.
"""

import unittest
from unittest.mock import patch

import httpx
from postgrest.exceptions import APIError

import sync_direct


_HTML_521 = (
    "<html><head><title>supabase.co | 521: Web server is down</title></head>"
    "<body>cloudflare</body></html>"
)


class SyncDirectRetryTests(unittest.TestCase):
    def setUp(self):
        self._sleep = patch("sync_direct.time.sleep", return_value=None)
        self._sleep.start()
        self._reset = patch("sync_direct.reset_supabase_client", return_value=None)
        self.reset_mock = self._reset.start()
        sync_direct._product_fingerprints.clear()
        sync_direct._supplier_fingerprints.clear()
        sync_direct._last_full_sync_at = None

    def tearDown(self):
        self._reset.stop()
        self._sleep.stop()

    def test_stream_reset_recreates_client_and_retries(self):
        calls = {"n": 0}

        def flaky():
            calls["n"] += 1
            if calls["n"] == 1:
                raise httpx.RemoteProtocolError(
                    "<StreamReset stream_id:7, error_code:1, remote_reset:True>"
                )
            return "ok"

        with patch("builtins.print") as printed:
            result = sync_direct.execute_with_retry(flaky, label="دفعة 1", max_retries=5)

        self.assertEqual(result, "ok")
        self.assertEqual(calls["n"], 2)
        self.reset_mock.assert_called()
        text = " ".join(str(call.args[0]) for call in printed.call_args_list)
        self.assertIn("إعادة محاولة دفعة 1 (محاولة 2/5)", text)
        self.assertNotIn("<html", text.lower())

    def test_cloudflare_521_is_one_arabic_line(self):
        exc = APIError(
            {
                "message": "JSON could not be generated",
                "code": 521,
                "hint": "Refer to full message for details",
                "details": _HTML_521,
            }
        )
        line = sync_direct.transient_error_message(exc, retry_in=30)
        self.assertEqual(line.count("\n"), 0)
        self.assertIn("HTTP 521", line)
        self.assertIn("السيرفر غير متاح مؤقتاً", line)
        self.assertNotIn("<html", line.lower())
        self.assertNotIn("Web server is down", line)
        self.assertTrue(sync_direct.is_transient_error(exc))

    def test_main_loop_survives_521_and_continues(self):
        calls = {"n": 0}
        sleeps = []

        def sync_fn(**_kwargs):
            calls["n"] += 1
            if calls["n"] == 1:
                raise APIError(
                    {
                        "message": "JSON could not be generated",
                        "code": 521,
                        "hint": "Refer to full message for details",
                        "details": _HTML_521,
                    }
                )

        def sleep_fn(seconds):
            sleeps.append(seconds)
            if calls["n"] >= 2:
                raise KeyboardInterrupt

        with patch("builtins.print") as printed:
            with self.assertRaises(KeyboardInterrupt):
                sync_direct.run_sync_loop(
                    sync_fn=sync_fn,
                    sleep_fn=sleep_fn,
                )

        self.assertEqual(calls["n"], 2)
        self.assertEqual(sleeps[0], 30)
        text = "\n".join(str(call.args[0]) for call in printed.call_args_list)
        self.assertIn("HTTP 521", text)
        self.assertNotIn("<html", text.lower())
        self.assertNotIn("Web server is down", text)

    def test_fingerprint_cache_updates_only_after_success(self):
        row = {"barcode": "6221", "price": 10, "stock_quantity": 2}
        fingerprint = sync_direct._row_fingerprint(row)
        self.assertNotIn("6221", sync_direct._product_fingerprints)

        def fail():
            raise httpx.ConnectError("offline")

        with self.assertRaises(httpx.ConnectError):
            sync_direct.execute_with_retry(fail, label="دفعة 1", max_retries=2)
        self.assertNotIn("6221", sync_direct._product_fingerprints)

        sync_direct.execute_with_retry(lambda: "saved", label="دفعة 1")
        sync_direct._product_fingerprints[row["barcode"]] = fingerprint
        self.assertEqual(sync_direct._product_fingerprints["6221"], fingerprint)

        changed = dict(row, stock_quantity=3)
        self.assertNotEqual(
            sync_direct._product_fingerprints["6221"],
            sync_direct._row_fingerprint(changed),
        )

    def test_full_sync_on_startup_and_after_interval(self):
        self.assertTrue(sync_direct._needs_full_sync(force_full=False))
        sync_direct._product_fingerprints["6221"] = "abc"
        sync_direct._last_full_sync_at = sync_direct.time.monotonic()
        self.assertFalse(sync_direct._needs_full_sync(force_full=False))
        self.assertTrue(sync_direct._needs_full_sync(force_full=True))
        sync_direct._last_full_sync_at = (
            sync_direct.time.monotonic() - sync_direct._FULL_SYNC_EVERY_SEC - 1
        )
        self.assertTrue(sync_direct._needs_full_sync(force_full=False))


if __name__ == "__main__":
    unittest.main()
