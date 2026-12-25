"""The console must never use UI automation to control WeChat."""
from pathlib import Path
import unittest
import wechat_native as native


class NativeTests(unittest.TestCase):
    def test_unavailable_operations_explain_the_limit(self):
        self.assertIn("未删除", native.UNAVAILABLE["deletechat"])
        self.assertIn("未更改", native.UNAVAILABLE["read"])

    def test_no_ui_automation_fallback(self):
        for name in ("wechat_native.py", "wechat_console.py"):
            source = Path(__file__).with_name(name).read_text()
            for marker in ("--element-index", "osascript", "CGEventPost", "AXUIElementPerformAction",
                           "--mouse-button", "press-key", "restore-window"):
                self.assertNotIn(marker, source)
