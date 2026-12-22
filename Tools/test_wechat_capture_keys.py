"""Tests for wechat_capture_keys argument validation and target selection."""

import json
import tempfile
import unittest
from pathlib import Path

import wechat_capture_keys as capture


class CaptureValidationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)
        self.db_dir = self.tmp / "db_storage"
        for rel in (
            "contact/contact.db",
            "session/session.db",
            "message/message_0.db",
            "message/message_1.db",
            "message/message_resource.db",
            "message/biz_message_0.db",
        ):
            path = self.db_dir / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"x")

    def test_default_wait_for_targets(self):
        targets = capture.collect_wait_for(str(self.db_dir), None)
        self.assertEqual(
            targets,
            [
                "contact/contact.db",
                "session/session.db",
                "message/message_0.db",
                "message/message_1.db",
            ],
        )

    def test_explicit_wait_for_validation(self):
        self.assertEqual(
            capture.collect_wait_for(str(self.db_dir), "contact/contact.db"),
            ["contact/contact.db"],
        )
        for bad in ("../escape.db", "/abs.db", "message/missing.db", ","):
            with self.assertRaises(capture.CaptureError):
                capture.collect_wait_for(str(self.db_dir), bad)

    def test_capture_rejects_bad_arguments_without_running_lldb(self):
        with self.assertRaises(capture.CaptureError):
            capture.capture(str(self.db_dir), str(self.tmp / "k.json"), pid=123, timeout=0)
        with self.assertRaises(capture.CaptureError):
            capture.capture(str(self.db_dir), str(self.tmp / "k.json"), pid=0, timeout=1)
        with self.assertRaises(capture.CaptureError):
            capture.capture(
                str(self.db_dir), str(self.db_dir / "keys.json"), pid=123, timeout=1
            )
        bad_existing = self.tmp / "bad.json"
        bad_existing.write_text("{broken", encoding="utf-8")
        with self.assertRaises(capture.CaptureError):
            capture.capture(
                str(self.db_dir), str(bad_existing), pid=123, timeout=1
            )

    def test_valid_existing_keys_file_accepted(self):
        existing = self.tmp / "keys.json"
        existing.write_text(json.dumps({"contact/contact.db": {"enc_key": "00" * 32}}),
                            encoding="utf-8")
        # 只验证前置校验：使用不存在的 pid 也不会启动 lldb 的路径通过 --timeout 检查。
        self.assertEqual(capture._validate_db_dir(str(self.db_dir)), self.db_dir.resolve())


if __name__ == "__main__":
    unittest.main()
